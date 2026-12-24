import Foundation

/// Apple motion header videos for artist pages, on disk. Same shape
/// as `MotionCoverStore` (whole-file download through
/// `MotionCoverFetcher`, negative caching, LRU trim) but keyed by
/// artist: only some artists have one (EXO yes, 方大同 no), and
/// "no video" must not be re-asked on every visit. Until a lookup
/// succeeds the still photo shows; any failure falls back silently.
@MainActor
final class ArtistMotionStore {
    static let shared = ArtistMotionStore()

    struct Entry: Codable, Equatable {
        /// File name of the video; nil when the artist has no motion
        /// video or was not found (`matched` tells which).
        var file: String?
        var matched: Bool
        var checkedAt: Date
    }

    nonisolated static let maximumBytes: Int64 = 150 * 1024 * 1024
    private static let noVideoLifetime: TimeInterval = 7 * 86_400
    private static let unmatchedLifetime: TimeInterval = 86_400
    private static let failureLifetime: TimeInterval = 5 * 60

    private let directory: URL
    private let fetcher: MotionCoverFetcher
    private let now: () -> Date
    private var entries: [String: Entry]
    /// Network failures are only held for a while, and never saved.
    private var failures: [String: Date] = [:]
    private var inflight: [String: Task<URL?, Error>] = [:]

    init(directory: URL = CodaPaths.networkCache.appendingPathComponent("artist-motion", isDirectory: true),
         fetcher: MotionCoverFetcher = .init(),
         now: @escaping () -> Date = Date.init) {
        self.directory = directory
        self.fetcher = fetcher
        self.now = now
        entries = (try? JSONDecoder().decode([String: Entry].self,
                                             from: Data(contentsOf: Self.index(in: directory)))) ?? [:]
    }

    private static func index(in directory: URL) -> URL {
        directory.appendingPathComponent("index.json")
    }

    static func key(name: String) -> String? {
        let key = RecordingMatcher.normalized(name)
        return key.isEmpty ? nil : "artist|\(key)"
    }

    /// The saved video, without waiting.
    func cached(name: String) -> URL? {
        guard let key = Self.key(name: name), let file = entries[key]?.file else { return nil }
        let url = directory.appendingPathComponent(file)
        return FileManager.default.fileExists(atPath: url.path) ? url : nil
    }

    /// The motion header video for this artist, matched and
    /// downloaded when needed. The lookup is not tied to the caller:
    /// leaving the page quickly must not throw away work the next
    /// visit would start again; the caller checks cancellation
    /// before showing anything, so a late result never lands on the
    /// wrong artist.
    func video(name: String, aliases: [String] = []) async -> URL? {
        guard AppleArtworkResolver.isMotionEnabled, let key = Self.key(name: name) else { return nil }
        if let url = cached(name: name) {
            try? FileManager.default.setAttributes([.modificationDate: now()],
                                                   ofItemAtPath: url.path)
            return url
        }
        if isCurrent(entries[key]) { return nil }
        if let failed = failures[key], now().timeIntervalSince(failed) < Self.failureLifetime {
            return nil
        }
        let task = inflight[key] ?? Task { try await self.load(name: name, aliases: aliases, key: key) }
        inflight[key] = task
        defer { if inflight[key] == task { inflight[key] = nil } }
        do {
            return try await task.value
        } catch {
            failures[key] = now()
            RunLog.warning(.playback, "动态歌手头图查找失败：\(RunLog.describe(error))")
            return nil
        }
    }

    private func load(name: String, aliases: [String], key: String) async throws -> URL? {
        let motion = try await AppleArtworkResolver.shared.artistMotion(name: name, aliases: aliases)
        guard let playlist = motion.playlist else {
            entries[key] = Entry(file: nil, matched: motion.matched, checkedAt: now())
            save()
            return nil
        }
        // One file per artist identity; the playlist's own name
        // would collide across artists, so key it by the lookup key.
        let file = key.replacingOccurrences(of: "|", with: "-") + ".mp4"
        let url = directory.appendingPathComponent(file)
        if !FileManager.default.fileExists(atPath: url.path) {
            try await fetcher.download(playlist, to: url)
        }
        entries[key] = Entry(file: file, matched: true, checkedAt: now())
        trim(keeping: file)
        save()
        RunLog.info(.playback, "已匹配动态歌手头图（\(name)）")
        return url
    }

    private func isCurrent(_ entry: Entry?) -> Bool {
        guard let entry, entry.file == nil else { return false }
        return now().timeIntervalSince(entry.checkedAt)
            < (entry.matched ? Self.noVideoLifetime : Self.unmatchedLifetime)
    }

    private func save() {
        entries = entries.filter { $0.value.file != nil || isCurrent($0.value) }
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try? JSONEncoder().encode(entries).write(to: Self.index(in: directory), options: .atomic)
    }

    /// Drops the videos unused for longest once the folder outgrows
    /// its limit (same LRU rule as motion covers, half the budget:
    /// far fewer artists than albums get one).
    private func trim(keeping current: String) {
        let keys: Set<URLResourceKey> = [.fileSizeKey, .contentModificationDateKey]
        let files = ((try? FileManager.default.contentsOfDirectory(
            at: directory, includingPropertiesForKeys: Array(keys))) ?? [])
            .filter { $0.pathExtension == "mp4" }
            .compactMap { url in (try? url.resourceValues(forKeys: keys)).map {
                (url: url, size: Int64($0.fileSize ?? 0),
                 used: $0.contentModificationDate ?? .distantPast)
            } }
        var total = files.reduce(0) { $0 + $1.size }
        for file in files.sorted(by: { $0.used < $1.used })
        where total > Self.maximumBytes && file.url.lastPathComponent != current {
            try? FileManager.default.removeItem(at: file.url)
            entries = entries.filter { $0.value.file != file.url.lastPathComponent }
            total -= file.size
        }
    }
}
