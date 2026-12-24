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
        /// The HLS playlist, kept so playback can stream at once on
        /// the next visit while the file download is still pending
        /// or failed; the local file replaces it once saved.
        var playlist: String?
        var matched: Bool
        var checkedAt: Date
    }

    nonisolated static let maximumBytes: Int64 = 150 * 1024 * 1024
    private static let noVideoLifetime: TimeInterval = 86_400
    private static let unmatchedLifetime: TimeInterval = 6 * 3_600
    private static let failureLifetime: TimeInterval = 5 * 60

    private let directory: URL
    private let fetcher: MotionCoverFetcher
    private let now: () -> Date
    private var entries: [String: Entry]
    /// Network failures are only held for a while, and never saved.
    private var failures: [String: Date] = [:]
    private var inflight: [String: Task<URL?, Error>] = [:]
    private var downloading: Set<String> = []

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
        // v4: v3 still collected wrong "no video" verdicts on
        // device (BIGBANG negative-cached while Apple carries
        // its video) because the fixed header path missed the
        // field on the page variant the device received. The
        // deep search + other storefronts now decide, so old
        // verdicts must not suppress the header; start clean.
        // v3: v2 could still hold wrong "no video" verdicts from
        // builds where playback never actually started (every
        // artist looked static on device, BIGBANG/EXO included,
        // though Apple carries their videos). Those verdicts must
        // not suppress the header; start clean.
        directory.appendingPathComponent("index-v4.json")
    }

    static func key(name: String) -> String? {
        let key = RecordingMatcher.normalized(name)
        return key.isEmpty ? nil : "artist|\(key)"
    }

    /// The saved video, without waiting: the local file when it
    /// exists, otherwise the known playlist to stream right away.
    func cached(name: String) -> URL? {
        guard let key = Self.key(name: name), let entry = entries[key] else { return nil }
        if let file = entry.file {
            let url = directory.appendingPathComponent(file)
            if FileManager.default.fileExists(atPath: url.path) { return url }
        }
        return entry.playlist.flatMap(URL.init(string:))
    }

    /// The motion header video for this artist, matched and
    /// downloaded when needed. The lookup is not tied to the caller:
    /// leaving the page quickly must not throw away work the next
    /// visit would start again; the caller checks cancellation
    /// before showing anything, so a late result never lands on the
    /// wrong artist.
    func video(name: String, aliases: [String] = [], force: Bool = false) async -> URL? {
        guard AppleArtworkResolver.isMotionEnabled, let key = Self.key(name: name) else {
            RunLog.info(.playback, "动态歌手头图跳过：开关关或歌手名为空（\(name)）")
            return nil
        }
        if let url = cached(name: name) {
            if url.isFileURL {
                try? FileManager.default.setAttributes([.modificationDate: now()],
                                                       ofItemAtPath: url.path)
            }
            RunLog.info(.playback, "动态歌手头图缓存命中（\(name)，\(url.isFileURL ? "本地文件" : "流式播放")）")
            if !url.isFileURL { cacheInBackground(name: name, key: key, playlist: url) }
            return url
        }
        // Pull-to-refresh (force) re-asks Apple even when a recent
        // "no video" verdict or failure is on file; a cached video
        // above still returns at once, so viewed artists never
        // re-lookup just to play.
        if !force, isCurrent(entries[key]) {
            RunLog.info(.playback, "动态歌手头图负缓存命中（\(name)）")
            return nil
        }
        RunLog.info(.playback, "动态歌手头图查找开始（\(name)\(force ? "，强制重查" : "")）")
        if !force, let failed = failures[key], now().timeIntervalSince(failed) < Self.failureLifetime {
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
            // A video already on file is never deleted by a later
            // lookup coming back empty (refresh / background
            // update): only switching artists changes the video.
            if let existing = entries[key], existing.file != nil || existing.playlist != nil {
                RunLog.info(.playback, "动态歌手头图重查无结果，保留已有视频（\(name)）")
                return cached(name: name)
            }
            entries[key] = Entry(file: nil, playlist: nil, matched: motion.matched, checkedAt: now())
            save()
            RunLog.info(.playback, "动态歌手头图无视频（\(name)，matched=\(motion.matched)）")
            return nil
        }
        // Stream the playlist NOW; the whole file (EXO's square cut
        // is ~13 MB) downloads in the background for next time.
        // Gating first playback on that download is why the header
        // looked like it never auto-played.
        entries[key] = Entry(file: entries[key]?.file,
                             playlist: playlist.absoluteString,
                             matched: true, checkedAt: now())
        save()
        RunLog.info(.playback, "已匹配动态歌手头图，开始流式播放（\(name)）")
        cacheInBackground(name: name, key: key, playlist: playlist)
        return playlist
    }

    private func cacheInBackground(name: String, key: String, playlist: URL) {
        // One file per artist identity; the playlist's own name
        // would collide across artists, so key it by the lookup key.
        let file = key.replacingOccurrences(of: "|", with: "-") + ".mp4"
        let url = directory.appendingPathComponent(file)
        guard !FileManager.default.fileExists(atPath: url.path),
              !downloading.contains(key) else { return }
        downloading.insert(key)
        let fetcher = self.fetcher
        Task { [weak self] in
            do {
                try await fetcher.download(playlist, to: url)
                await self?.noteCached(name: name, key: key, file: file, playlist: playlist)
            } catch {
                RunLog.warning(.playback, "动态歌手头图缓存下载失败（\(name)）：\(RunLog.describe(error))，继续流式播放")
            }
            await self?.noteDownloadFinished(key: key)
        }
    }

    private func noteDownloadFinished(key: String) { downloading.remove(key) }

    private func noteCached(name: String, key: String, file: String, playlist: URL) {
        entries[key] = Entry(file: file, playlist: playlist.absoluteString,
                             matched: true, checkedAt: now())
        trim(keeping: file)
        save()
        RunLog.info(.playback, "动态歌手头图已缓存本地文件（\(name)）")
    }

    private func isCurrent(_ entry: Entry?) -> Bool {
        guard let entry, entry.file == nil, entry.playlist == nil else { return false }
        return now().timeIntervalSince(entry.checkedAt)
            < (entry.matched ? Self.noVideoLifetime : Self.unmatchedLifetime)
    }

    private func save() {
        entries = entries.filter { $0.value.file != nil || $0.value.playlist != nil || isCurrent($0.value) }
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
