// SPDX-License-Identifier: GPL-3.0-only
// Adapted from MeloX 8dc11423 (GPL-3.0-only). See ThirdPartyNotices/MeloX.md.
import AVFoundation
import Foundation

/// The next song, resolved for a hand-over, with everything the player takes
/// over when it adopts it. Built and released by `PlayerService`.
@MainActor
final class AutoMixIncomingSource {
    let source: PlaybackSource
    /// A downloaded or cached file rather than a stream.
    let isLocal: Bool
    let servedQuality: String?
    let durationMS: Int?
    let externalSourceID: AudioSourceID?
    let externalSourceName: String?
    let externalQualityTitle: String?
    let externalBitrate: Int?
    var cacheLease: UUID?
    var offlineLease: OfflinePlaybackLease?
    var streamCache: StreamingAudioCacheWriter?
    var spectrumChannel: AudioSpectrum.Channel?

    init(source: PlaybackSource, isLocal: Bool, servedQuality: String?, durationMS: Int?,
         externalSourceID: AudioSourceID? = nil, externalSourceName: String? = nil,
         externalQualityTitle: String? = nil, externalBitrate: Int? = nil,
         cacheLease: UUID? = nil, offlineLease: OfflinePlaybackLease? = nil,
         streamCache: StreamingAudioCacheWriter? = nil) {
        self.source = source
        self.isLocal = isLocal
        self.servedQuality = servedQuality
        self.durationMS = durationMS
        self.externalSourceID = externalSourceID
        self.externalSourceName = externalSourceName
        self.externalQualityTitle = externalQualityTitle
        self.externalBitrate = externalBitrate
        self.cacheLease = cacheLease
        self.offlineLease = offlineLease
        self.streamCache = streamCache
    }
}

struct PreparedAutoMixContext {
    let outgoingTrackID: Int
    let incoming: Track
    let source: AutoMixIncomingSource
}

/// MeloX's AutoMix preparation: when the current song nears its end, resolve
/// the next one, analyze both (smart mode), plan the seam and load the next
/// song on the standby deck. The engine then runs the hand-over on its own.
@MainActor
final class AutoMixPlaybackCoordinator {
    var onTransitionBegan: ((PreparedAutoMixContext, AutoMixTransitionPlan) -> Void)?
    var onTransitionProgress: ((Double) -> Void)?
    var onPlaybackHandoff: ((PreparedAutoMixContext) -> Void)?
    var onTransitionCompleted: ((PreparedAutoMixContext) -> Void)?
    /// Preparation gave up; carries the human-readable reason so the player
    /// can surface/log it instead of a silent degrade to a plain cut.
    var onPreparationFailed: ((String) -> Void)?

    private struct Attempt: Equatable {
        let outgoingTrackID: Int
        let incomingTrackID: Int
    }

    private struct PlannedTransition {
        let attempt: Attempt
        let context: PreparedAutoMixContext
        let plan: AutoMixTransitionPlan
        let outgoingDuration: TimeInterval
    }

    private let engine: AudioPlaybackEngine
    private let analyzer: AutoMixAudioAnalyzer
    private let resolve: @MainActor (Track) async throws -> AutoMixIncomingSource
    private let discard: @MainActor (AutoMixIncomingSource) -> Void

    private var planningTask: Task<Void, Never>?
    private var deckPreparationTask: Task<Void, Never>?
    private var preparationGeneration = 0
    private var attempt: Attempt?
    private var plannedTransition: PlannedTransition?
    private var preparedContext: PreparedAutoMixContext?
    private var transitionHasBegun = false
    private var hasHandedOff = false
    private var latestRemainingTime = TimeInterval.infinity
    private var latestPreloadLeadTime: TimeInterval = 0

    init(engine: AudioPlaybackEngine, analyzer: AutoMixAudioAnalyzer,
         resolve: @escaping @MainActor (Track) async throws -> AutoMixIncomingSource,
         discard: @escaping @MainActor (AutoMixIncomingSource) -> Void) {
        self.engine = engine
        self.analyzer = analyzer
        self.resolve = resolve
        self.discard = discard
        bindEngine()
    }

    /// A hand-over is under way or ready; the player must not advance alone.
    var isEngaged: Bool { transitionHasBegun || preparedContext != nil }

    func prepareIfNeeded(
        isEnabled: Bool,
        isPlaying: Bool,
        repeatsCurrentSong: Bool,
        outgoing: Track?,
        outgoingSource: PlaybackSource?,
        outgoingSourceIsLocal: Bool,
        outgoingDuration: TimeInterval,
        outgoingProgress: TimeInterval,
        incoming: Track?,
        configuration: AutoMixConfiguration
    ) {
        // Paused: a not-yet-started preparation is pure waste (resolve +
        // analysis + standby decode); drop it, resume re-prepares.
        if !isPlaying { cancelPreparation(); return }
        guard isEnabled, !repeatsCurrentSong, !transitionHasBegun,
              let outgoing, let outgoingSource, let incoming, incoming.id != outgoing.id else {
            return
        }
        let nextAttempt = Attempt(outgoingTrackID: outgoing.id, incomingTrackID: incoming.id)
        let outgoingDuration = max(outgoingDuration, outgoing.duration)
        let remaining = max(outgoingDuration - outgoingProgress, 0)

        if let attempt, attempt != nextAttempt { cancel() }
        latestRemainingTime = remaining
        latestPreloadLeadTime = configuration.preloadLeadTime

        if plannedTransition?.attempt == nextAttempt {
            prepareDeckIfNeeded()
            return
        }

        guard planningTask == nil, deckPreparationTask == nil, preparedContext == nil,
              !engine.hasPreparedAutoMix, attempt != nextAttempt else { return }

        let leadTime = configuration.mode == .smart
            ? max(configuration.preloadLeadTime, 60)
            : configuration.preloadLeadTime
        if remaining > leadTime { return }

        attempt = nextAttempt
        preparationGeneration += 1
        let generation = preparationGeneration
        planningTask = Task(priority: .utility) { @MainActor [weak self] in
            guard let self else { return }
            defer { if generation == self.preparationGeneration { self.planningTask = nil } }
            var resolved: AutoMixIncomingSource?
            do {
                let incomingSource: AutoMixIncomingSource
                do {
                    incomingSource = try await self.resolve(incoming)
                } catch {
                    // One delayed retry for a transient network error while
                    // there is still ample song left; anything else (or a
                    // second failure) degrades as before.
                    guard !(error is CancellationError),
                          ConnectivityFailure.matches(error),
                          self.latestRemainingTime > 45,
                          generation == self.preparationGeneration else { throw error }
                    PlaybackDiagnostics.note("automix prepare \(incoming.id) transient failure, retrying once: "
                        + PlaybackFailure.describe(error))
                    try await Task.sleep(nanoseconds: 3_000_000_000)
                    try Task.checkCancellation()
                    guard generation == self.preparationGeneration else { throw CancellationError() }
                    incomingSource = try await self.resolve(incoming)
                }
                resolved = incomingSource
                try Task.checkCancellation()
                guard generation == self.preparationGeneration else {
                    self.discard(incomingSource)
                    return
                }

                let analysis = await self.analysis(
                    configuration: configuration,
                    outgoing: outgoing, outgoingSource: outgoingSource,
                    outgoingSourceIsLocal: outgoingSourceIsLocal, outgoingDuration: outgoingDuration,
                    incoming: incoming, incomingSource: incomingSource)
                try Task.checkCancellation()

                guard generation == self.preparationGeneration,
                      let plan = AutoMixTransitionPlanner.makePlan(
                          configuration: configuration,
                          outgoingDuration: outgoingDuration,
                          incomingDuration: Self.duration(of: incoming, source: incomingSource),
                          analysis: analysis) else {
                    self.discard(incomingSource)
                    return
                }
                PlaybackDiagnostics.note("automix plan \(outgoing.id)->\(incoming.id) \(plan.kind.rawValue) "
                    + "out=\(Int(plan.outgoingStartTime)) in=\(Int(plan.incomingStartTime)) "
                    + "len=\(String(format: "%.1f", plan.duration))")
                self.plannedTransition = PlannedTransition(
                    attempt: nextAttempt,
                    context: PreparedAutoMixContext(outgoingTrackID: outgoing.id, incoming: incoming,
                                                    source: incomingSource),
                    plan: plan,
                    outgoingDuration: outgoingDuration)
                self.prepareDeckIfNeeded()
            } catch {
                if let resolved { self.discard(resolved) }
                if !(error is CancellationError), generation == self.preparationGeneration {
                    let reason = PlaybackFailure.describe(error)
                    PlaybackDiagnostics.note("automix prepare \(incoming.id) failed: \(reason)")
                    self.onPreparationFailed?(reason)
                    // Leave `attempt` set: the same pair is not retried every tick.
                }
            }
        }
    }

    private func prepareDeckIfNeeded() {
        guard deckPreparationTask == nil, preparedContext == nil, !engine.hasPreparedAutoMix,
              !transitionHasBegun, let plannedTransition, plannedTransition.attempt == attempt else { return }
        let transitionLeadTime = max(
            plannedTransition.outgoingDuration - plannedTransition.plan.outgoingStartTime + 12,
            latestPreloadLeadTime)
        guard latestRemainingTime <= transitionLeadTime else { return }

        self.plannedTransition = nil
        preparedContext = plannedTransition.context
        let generation = preparationGeneration
        let incoming = plannedTransition.context.source
        deckPreparationTask = Task { @MainActor [weak self] in
            guard let self else { return }
            defer { if generation == self.preparationGeneration { self.deckPreparationTask = nil } }
            let writer = incoming.streamCache
            await self.engine.prepareAutoMix(
                incoming.source,
                identifier: plannedTransition.context.incoming.id,
                plan: plannedTransition.plan,
                httpDataSink: writer.map { writer in { chunk in writer.receive(chunk) } },
                sampleSink: incoming.spectrumChannel?.sink)
            if Task.isCancelled { return }
            guard generation == self.preparationGeneration else { return }
            if !self.engine.hasPreparedAutoMix, !self.transitionHasBegun {
                self.preparedContext = nil
                self.discard(incoming)
            }
        }
    }

    /// Drops a preparation that has not started its hand-over.
    func cancelPreparation() {
        guard !transitionHasBegun, attempt != nil || preparedContext != nil || plannedTransition != nil else { return }
        cancel()
    }

    /// Drops any preparation. A hand-over that already gave playback to the
    /// incoming song keeps it (the engine retains that deck); the player has
    /// adopted the song's resources by then, so nothing is released here.
    func cancel() {
        preparationGeneration += 1
        planningTask?.cancel()
        planningTask = nil
        deckPreparationTask?.cancel()
        deckPreparationTask = nil
        if let context = preparedContext ?? plannedTransition?.context, !hasHandedOff {
            discard(context.source)
        }
        attempt = nil
        plannedTransition = nil
        preparedContext = nil
        transitionHasBegun = false
        hasHandedOff = false
        latestRemainingTime = .infinity
        latestPreloadLeadTime = 0
        engine.cancelAutoMix()
    }

    private func analysis(configuration: AutoMixConfiguration, outgoing: Track, outgoingSource: PlaybackSource,
                          outgoingSourceIsLocal: Bool, outgoingDuration: TimeInterval,
                          incoming: Track, incomingSource: AutoMixIncomingSource) async -> AutoMixPairAnalysis? {
        guard configuration.mode == .smart,
              configuration.analyzesStreamingTracks || (outgoingSourceIsLocal && incomingSource.isLocal) else {
            return nil
        }
        do {
            return try await analyzer.analyzePair(
                outgoing: AutoMixAnalysisRequest(songID: outgoing.id, source: outgoingSource,
                                                 duration: outgoingDuration, isDownloaded: outgoingSourceIsLocal),
                incoming: AutoMixAnalysisRequest(songID: incoming.id, source: incomingSource.source,
                                                 duration: Self.duration(of: incoming, source: incomingSource),
                                                 isDownloaded: incomingSource.isLocal))
        } catch {
            if !(error is CancellationError) {
                PlaybackDiagnostics.note("automix analysis failed: \(PlaybackFailure.describe(error))")
            }
            return nil
        }
    }

    private func bindEngine() {
        engine.onAutoMixTransitionBegan = { [weak self] identifier, plan in
            guard let self, let context = self.preparedContext, context.incoming.id == identifier else { return }
            self.transitionHasBegun = true
            self.onTransitionBegan?(context, plan)
        }
        engine.onAutoMixTransitionProgress = { [weak self] progress in
            guard let self, self.transitionHasBegun else { return }
            self.onTransitionProgress?(min(max(progress, 0), 1))
        }
        engine.onAutoMixPlaybackHandoff = { [weak self] identifier in
            guard let self, let context = self.preparedContext, self.transitionHasBegun,
                  context.incoming.id == identifier else { return }
            // The player adopts the song and its resources here; preparation
            // stays blocked until the outgoing fade has finished.
            self.hasHandedOff = true
            self.onPlaybackHandoff?(context)
        }
        engine.onAutoMixTransitionCompleted = { [weak self] identifier in
            guard let self, let context = self.preparedContext, context.incoming.id == identifier else { return }
            self.planningTask = nil
            self.deckPreparationTask = nil
            self.attempt = nil
            self.plannedTransition = nil
            self.preparedContext = nil
            self.transitionHasBegun = false
            self.hasHandedOff = false
            self.latestRemainingTime = .infinity
            self.latestPreloadLeadTime = 0
            self.onTransitionCompleted?(context)
        }
        engine.onAutoMixPreparationFailed = { [weak self] identifier, error in
            guard let self, let context = self.preparedContext, context.incoming.id == identifier else { return }
            let reason = PlaybackFailure.describe(error)
            PlaybackDiagnostics.note("automix preload \(identifier) failed: \(reason)")
            // A failure after the hand-over began (either deck) ends the
            // transition here: reset every engaged flag so the player is
            // not blocked waiting for a completion that will never come.
            let hadHandedOff = self.hasHandedOff
            let transitionWasRunning = self.transitionHasBegun && !hadHandedOff
            self.preparedContext = nil
            self.transitionHasBegun = false
            self.hasHandedOff = false
            self.onPreparationFailed?(reason)
            // Post-handoff the player owns the incoming resources; only
            // discard a source it never adopted.
            if !hadHandedOff {
                self.discard(context.source)
            }
            // The player's transition status only ends on completion, so a
            // hand-over that began and then failed must still close it out.
            if transitionWasRunning {
                self.onTransitionCompleted?(context)
            }
            // `attempt` stays: the song plays normally when this one ends.
        }
    }

    private static func duration(of track: Track, source: AutoMixIncomingSource) -> TimeInterval {
        if let ms = source.durationMS, ms > 0 { return TimeInterval(ms) / 1000 }
        return track.duration
    }
}
