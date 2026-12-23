import Foundation

/// Tier helpers shared by the platforms' playback sources
/// (`NeteaseAudioSource`, `QQAudioSource`, `KugouAudioSource`,
/// `QishuiAudioSource`, in each platform's folder under `Core/API`).
enum AudioSourceTiers {
    /// Basic tiers every platform understands; the NetEase-only effects map to Hi-Res.
    static func basic(_ quality: AudioQuality) -> AudioQuality {
        switch quality {
        case .standard, .higher, .exhigh, .lossless, .hires: return quality
        case .jyeffect, .sky, .jymaster: return .hires
        }
    }

    static func provider(_ quality: AudioQuality) -> ProviderAudioQuality {
        ProviderAudioQuality(rawValue: basic(quality).rawValue) ?? .hires
    }

    /// Asks a source for each tier and keeps the distinct tiers it actually serves.
    static func probe(_ source: any AudioSource, _ query: AudioSourceQuery,
                      _ tiers: [AudioQuality]) async throws -> [AudioQualityOption] {
        var options: [AudioQualityOption] = []
        var refusal: String?
        for tier in tiers {
            let stream: AudioSourceStream?
            do {
                stream = try await source.resolve(query, quality: tier)
            } catch AudioSourceMiss.noStream(let reason) {
                refusal = refusal ?? reason
                continue
            } catch {
                continue
            }
            guard let stream, let served = stream.quality,
                  !options.contains(where: { $0.quality == served }) else { continue }
            // A tier named by the server is checked against its bitrate as well.
            options.append(AudioQualityOption(quality: served, title: stream.title ?? AudioQualityOption.unifiedTitle(quality: served))
                .checked(bitrate: stream.bitrate.map(Double.init)))
        }
        // Nothing plays and the platform said why: no permission, not "not found".
        if options.isEmpty, let refusal { throw PlaybackRestriction(reason: refusal) }
        return options
    }
}

private func candidates(_ songs: [ProviderSong]) -> [AudioSourceCandidate<ProviderSong>] {
    songs.map {
        // A server duration can be NaN, infinite or absurd; clamp to a day
        // (far past any track) so the millisecond conversion cannot trap.
        let seconds = $0.duration.isFinite ? min(max($0.duration, 0), 86_400) : 0
        return AudioSourceCandidate(title: $0.name, artist: $0.artists, album: $0.album,
                                    durationMS: Int(seconds * 1000), payload: $0)
    }
}

/// The matched song per source, so playback, tier switches and the quality
/// menu search each platform once.
actor AudioSourceMatchCache {
    static let shared = AudioSourceMatchCache()
    private static let lifetime: TimeInterval = 10 * 60

    private struct Key: Hashable {
        let source: AudioSourceID
        let query: AudioSourceQuery
    }

    /// The search itself is what is kept, as in `CustomSourceSongSearch`:
    /// every script entry for a platform asks for the same match at once,
    /// and without this each one searched the platform again.
    private var entries: [Key: (expiry: Date, task: Task<ProviderSong?, Error>)] = [:]

    func song(_ source: AudioSourceID, _ query: AudioSourceQuery,
              search: @escaping @Sendable () async throws -> [ProviderSong]) async throws -> ProviderSong? {
        let key = Key(source: source, query: query)
        let now = Date()
        if entries.count > 300 { entries = entries.filter { $0.value.expiry > now } }
        let task: Task<ProviderSong?, Error>
        if let entry = entries[key], entry.expiry > now {
            task = entry.task
        } else {
            task = Task { AudioSourceTrackMatcher.best(query, in: candidates(try await search())) }
            entries[key] = (now.addingTimeInterval(Self.lifetime), task)
        }
        do {
            return try await task.value
        } catch {
            // Errors are transient; only a definite answer is remembered.
            if entries[key]?.task == task { entries[key] = nil }
            throw error
        }
    }
}
