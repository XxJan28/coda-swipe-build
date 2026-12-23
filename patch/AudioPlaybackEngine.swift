// SPDX-License-Identifier: GPL-3.0-only
// Adapted from MeloX 8dc11423 (GPL-3.0-only). See ThirdPartyNotices/MeloX.md.
@preconcurrency import AVFoundation

/// An address a deck can open, as AutoMix hands it around.
struct PlaybackSource: Equatable, Sendable {
    let url: URL
    /// File extension or container name, for the analyzer's staged copy.
    let format: String?
    var bufferDuration: TimeInterval = 8
}

/// MeloX's playback engine on both platforms: two `AudioPlaybackDeck`s behind
/// an `AutoMixDeckTransitionController`. Everything the player does to "the
/// deck" goes to whichever deck is active; AutoMix loads the other one and
/// hands playback over to it.
///
/// The active deck's callbacks and sinks are the player's. The standby deck
/// reports only to the transition controller, so a song being prepared can
/// neither end nor fail the song that is playing.
@MainActor
final class AudioPlaybackEngine {
    // MARK: Active-deck callbacks (the player's)

    var onStateChanged: (() -> Void)?
    var onSeekCompleted: (() -> Void)?
    var onEnded: (() -> Void)?
    var onFailure: ((Error) -> Void)?

    // MARK: AutoMix callbacks

    var onAutoMixTransitionBegan: ((Int, AutoMixTransitionPlan) -> Void)?
    var onAutoMixTransitionProgress: ((Double) -> Void)?
    /// The incoming deck now carries playback (transition midpoint).
    var onAutoMixPlaybackHandoff: ((Int) -> Void)?
    var onAutoMixTransitionCompleted: ((Int) -> Void)?
    var onAutoMixPreparationFailed: ((Int, Error) -> Void)?

    private let controller = AutoMixDeckTransitionController()
    private var wantsPlayback = false
    /// The running hand-over, mirrored from the controller's callbacks so a
    /// deck failure mid-transition can be ended explicitly (below) instead
    /// of leaving the envelope polling a dead deck forever.
    private var transitionIdentifier: Int?
    private var transitionHasHandedOff = false
    private var clockTask: Task<Void, Never>?
    private var outputVolume: Float = 1

    private var decks: [AudioPlaybackDeck] { controller.decks }
    private var activeDeck: AudioPlaybackDeck { controller.activeDeck }

    init() {
        bindDecks()
        bindController()
    }

    deinit { clockTask?.cancel() }

    // MARK: Active deck

    var state: AudioPlaybackState { activeDeck.state }
    var itemID: UUID? { activeDeck.itemID }
    var itemIdentifier: Int? { activeDeck.itemIdentifier }
    var error: Error? { activeDeck.error }
    var hasCurrentItem: Bool { activeDeck.hasCurrentItem }
    var isReady: Bool { activeDeck.isReady }
    var sourceURL: URL? { activeDeck.sourceURL }
    var channelCount: AVAudioChannelCount { activeDeck.channelCount }
    var currentPlaybackTime: TimeInterval? { activeDeck.currentPlaybackTime }
    var expectsPlaybackToContinue: Bool { wantsPlayback }

    func playbackDuration(referenceDuration: TimeInterval) -> TimeInterval? {
        activeDeck.playbackDuration(referenceDuration: referenceDuration)
    }

    /// Sinks for the next `load` on the active deck.
    var httpDataSink: ((HTTPAudioDataChunk) -> Void)? {
        get { activeDeck.httpDataSink }
        set { activeDeck.httpDataSink = newValue }
    }
    var sampleSink: ((AVAudioPCMBuffer) -> Void)? {
        get { activeDeck.sampleSink }
        set { activeDeck.sampleSink = newValue }
    }

    var rate: Float {
        get { activeDeck.rate }
        set {
            if newValue == 0 { pause() } else { wantsPlayback = true; activeDeck.rate = newValue }
        }
    }

    var volume: Float {
        get { outputVolume }
        set {
            outputVolume = newValue
            controller.setVolume(Double(newValue))
        }
    }

    func load(_ source: URL, identifier: Int? = nil,
              startAt: TimeInterval = 0, autoplay: Bool = false, bufferDuration: TimeInterval = 8,
              startTimeout: TimeInterval? = nil) async -> Bool {
        transitionIdentifier = nil
        transitionHasHandedOff = false
        controller.cancel(wantsPlayback: false)
        wantsPlayback = autoplay
        startClock()
        return await activeDeck.load(source, identifier: identifier, startAt: startAt, autoplay: autoplay,
                                     bufferDuration: bufferDuration, startTimeout: startTimeout)
    }

    func play() {
        wantsPlayback = true
        activeDeck.play()
        controller.resumeIncomingIfNeeded()
        startClock()
    }

    func pause() {
        wantsPlayback = false
        controller.pauseAll()
        // The 10 Hz hand-over clock has nothing to poll while paused;
        // play()/load() restart it.
        clockTask?.cancel()
        clockTask = nil
    }

    func seek(to seconds: TimeInterval) {
        cancelAutoMix()
        activeDeck.seek(to: seconds)
    }

    /// Drops both decks; the next load starts on a clean engine.
    func clear() {
        wantsPlayback = false
        transitionIdentifier = nil
        transitionHasHandedOff = false
        controller.reset()
        clockTask?.cancel()
        clockTask = nil
    }

    // MARK: AutoMix

    var hasPreparedAutoMix: Bool { controller.hasPreparedTransition }

    func prepareAutoMix(_ source: PlaybackSource, identifier: Int, plan: AutoMixTransitionPlan,
                        httpDataSink: ((HTTPAudioDataChunk) -> Void)?,
                        sampleSink: ((AVAudioPCMBuffer) -> Void)?) async {
        await controller.prepare(source, identifier: identifier, plan: plan,
                                 httpDataSink: httpDataSink, sampleSink: sampleSink)
        controller.startIfNeeded(wantsPlayback: wantsPlayback)
    }

    func cancelAutoMix() {
        transitionIdentifier = nil
        transitionHasHandedOff = false
        controller.cancel(wantsPlayback: wantsPlayback)
    }

    /// Ends a running hand-over after either deck fails or ends early.
    /// The surviving deck keeps playing alone at full gain/rate where it
    /// can: pre-handoff an incoming failure falls back to the outgoing
    /// song, post-handoff an outgoing failure simply completes into the
    /// incoming song. When the deck that owns playback is the one that
    /// died, the transition is torn down cleanly first and the failure is
    /// then reported to the player as usual, so it can retry/advance
    /// instead of waiting on a transition that can never progress.
    /// Returns false when no hand-over is running.
    private func endTransitionAfterDeckFailure(failedDeckIsActive: Bool, error: Error, ended: Bool = false) -> Bool {
        guard let identifier = transitionIdentifier else { return false }
        let handedOff = transitionHasHandedOff
        transitionIdentifier = nil
        transitionHasHandedOff = false
        if handedOff {
            if failedDeckIsActive {
                // Incoming (now the song) died: clean end, then report.
                wantsPlayback = false
                controller.cancel(wantsPlayback: false)
                onAutoMixTransitionCompleted?(identifier)
                onStateChanged?()
                if ended { onEnded?() } else { onFailure?(error) }
            } else {
                // Outgoing died during its fade-out: incoming plays on.
                controller.cancel(wantsPlayback: wantsPlayback)
                onAutoMixTransitionCompleted?(identifier)
                onStateChanged?()
            }
        } else if failedDeckIsActive {
            // Outgoing died before handoff: clean end, then report; the
            // coordinator discards the incoming source on preparation
            // failure, so nothing is left engaged.
            wantsPlayback = false
            controller.cancel(wantsPlayback: false)
            onAutoMixPreparationFailed?(identifier, error)
            onFailure?(error)
        } else {
            // Incoming died before handoff: outgoing plays on alone.
            controller.cancel(wantsPlayback: wantsPlayback)
            onAutoMixPreparationFailed?(identifier, error)
        }
        return true
    }

    // MARK: Wiring

    /// Polls the hand-over start the way MeloX's engine clock does: the
    /// transition begins on the first tick past the plan's start time.
    private func startClock() {
        guard clockTask == nil else { return }
        clockTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                do { try await Task.sleep(nanoseconds: 100_000_000) } catch { return }
                guard let self else { return }
                guard self.activeDeck.state == .playing else { continue }
                self.controller.startIfNeeded(wantsPlayback: self.wantsPlayback)
            }
        }
    }

    private func isActive(_ deck: AudioPlaybackDeck) -> Bool { deck === activeDeck }

    private func bindDecks() {
        for (index, deck) in decks.enumerated() {
            deck.onStateChanged = { [weak self, weak deck] in
                guard let self, let deck, self.isActive(deck) else { return }
                self.onStateChanged?()
            }
            deck.onSeekCompleted = { [weak self, weak deck] in
                guard let self, let deck, self.isActive(deck) else { return }
                self.onSeekCompleted?()
            }
            deck.onEnded = { [weak self, weak deck] in
                guard let self, let deck else { return }
                if self.controller.finishIfOutgoingEnded(at: index, wantsPlayback: self.wantsPlayback) { return }
                if self.transitionIdentifier != nil {
                    // The incoming deck ended mid-hand-over (the outgoing
                    // case finished above): end the transition explicitly
                    // rather than polling a deck that will never advance.
                    // Post-handoff it is the active deck, so this also
                    // reports the song's end to the player.
                    if self.endTransitionAfterDeckFailure(
                        failedDeckIsActive: self.isActive(deck),
                        error: AutoMixPreparationError.itemFailed(deck.error),
                        ended: true) {
                        return
                    }
                }
                guard self.isActive(deck) else {
                    // A prepared standby deck that ends before the hand-over
                    // starts is dead weight: fail the preparation so the
                    // coordinator releases it instead of staying engaged.
                    self.controller.failPrepared(on: index, error: deck.error)
                    return
                }
                self.wantsPlayback = false
                self.onEnded?()
            }
            deck.onFailure = { [weak self, weak deck] error in
                guard let self, let deck else { return }
                if self.endTransitionAfterDeckFailure(failedDeckIsActive: self.isActive(deck), error: error) {
                    return
                }
                if self.isActive(deck) {
                    self.wantsPlayback = false
                    self.controller.pauseAll()
                    self.onFailure?(error)
                } else {
                    self.controller.failPrepared(on: index, error: error)
                }
            }
        }
    }

    private func bindController() {
        controller.onTransitionBegan = { [weak self] identifier, plan in
            guard let self else { return }
            self.transitionIdentifier = identifier
            self.transitionHasHandedOff = false
            self.onAutoMixTransitionBegan?(identifier, plan)
        }
        controller.onTransitionProgress = { [weak self] in self?.onAutoMixTransitionProgress?($0) }
        controller.onPlaybackHandoff = { [weak self] identifier in
            guard let self else { return }
            if self.transitionIdentifier == identifier { self.transitionHasHandedOff = true }
            self.onAutoMixPlaybackHandoff?(identifier)
            self.onStateChanged?()
        }
        controller.onTransitionCompleted = { [weak self] identifier in
            guard let self else { return }
            if self.transitionIdentifier == identifier {
                self.transitionIdentifier = nil
                self.transitionHasHandedOff = false
            }
            self.onAutoMixTransitionCompleted?(identifier)
            self.onStateChanged?()
        }
        controller.onPreparationFailed = { [weak self] identifier, error in
            guard let self else { return }
            if self.transitionIdentifier == identifier {
                self.transitionIdentifier = nil
                self.transitionHasHandedOff = false
            }
            self.onAutoMixPreparationFailed?(identifier, error)
        }
    }
}
