import Foundation
import SwiftUI

/// Apple Music artwork (artist photos and album covers) matched from public
/// Apple endpoints: the iTunes Search API for identity and the public artist
/// web page for the artist photo. No account, token or payment is involved,
/// and only picture URLs come back — playback, lyrics and source resolution
/// never see this. A match must be strict (same normalized title/artist,
/// plus album or duration agreement for covers); anything doubtful returns
/// nil and the caller keeps the plugin's original picture.
actor AppleArtworkResolver {
    static let shared = AppleArtworkResolver()

    static let settingKey = "settings.appleArtwork"
    /// On unless the user turned it off in Settings.
    nonisolated static var isEnabled: Bool {
        UserDefaults.standard.object(forKey: settingKey) as? Bool ?? true
    }

    static let motionSettingKey = "settings.artistMotion"
    /// Dynamic artist header video; on unless turned off (the user
    /// asked for it to be called automatically when Apple has one).
    nonisolated static var isMotionEnabled: Bool {
        UserDefaults.standard.object(forKey: motionSettingKey) as? Bool ?? true
    }

    private struct Entry: Codable {
        var url: String?
        var checkedAt: Date
    }

    /// v3: artist photos are requested at native resolution (up to
    /// 2400px); v2's 1200px URLs looked soft in the full-screen hero
    /// (390pt wide, ~468pt tall, 3x Retina, 1.15x pull zoom needs
    /// ~1600px after the square crop), so they must not survive.
    static let indexFileName = "apple-artwork-index-v3.json"
    private static let positiveLifetime: TimeInterval = 30 * 86_400
    private static let negativeLifetime: TimeInterval = 7 * 86_400
    private static let failureLifetime: TimeInterval = 5 * 60

    private let session: URLSession
    private let indexURL: URL
    private var entries: [String: Entry]
    private var failures: [String: Date] = [:]
    private var inflight: [String: Task<String?, Never>] = [:]

    init(session: URLSession = AppleArtworkResolver.defaultSession,
         directory: URL = CodaPaths.networkCache) {
        self.session = session
        indexURL = directory.appendingPathComponent(Self.indexFileName)
        entries = (try? JSONDecoder().decode([String: Entry].self,
                                             from: Data(contentsOf: indexURL))) ?? [:]
    }

    static let defaultSession: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 12
        configuration.timeoutIntervalForResource = 30
        // Low Data Mode: no lookups at all, original pictures show.
        configuration.allowsConstrainedNetworkAccess = false
        configuration.httpAdditionalHeaders = [
            "User-Agent": "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.0 Safari/605.1.15"
        ]
        return URLSession(configuration: configuration)
    }()

    // MARK: Public lookups

    /// The Apple Music artist photo for this exact artist name (aliases are
    /// accepted spellings), or nil to keep the original.
    func artistArtwork(name: String, aliases: [String] = []) async -> URL? {
        let key = "artist|\(RecordingMatcher.normalized(name))"
        guard !RecordingMatcher.normalized(name).isEmpty else { return nil }
        return await resolve(key) { [session] in
            try await Self.fetchArtistArtwork(name: name, aliases: aliases, session: session)
        }
    }

    /// The Apple motion-video playlist for this artist, when the
    /// artist page carries one. `matched` separates "this artist has
    /// no motion video" (remember for a week) from "not found in the
    /// catalog" (retry sooner). Throws on network failure so the
    /// caller never caches an outage as "no video". The playlist
    /// lives in the same public page data as the artist photo —
    /// no web-player token or account is involved (verified live:
    /// EXO carries motionArtistSquare1x1, 方大同 carries null).
    struct ArtistMotion: Equatable, Sendable {
        var playlist: URL?
        var matched: Bool
    }

    func artistMotion(name: String, aliases: [String] = []) async throws -> ArtistMotion {
        guard !RecordingMatcher.normalized(name).isEmpty else {
            return ArtistMotion(playlist: nil, matched: false)
        }
        guard let page = try await Self.fetchArtistPage(name: name, aliases: aliases,
                                                        session: session) else {
            return ArtistMotion(playlist: nil, matched: false)
        }
        var video = Self.artistMotionVideoURL(inPage: page.html, artistID: page.id)
        if video == nil {
            // The page a device in one region receives can carry
            // null videoArtwork for an artist another storefront
            // serves a motion header for (BIGBANG read as "no
            // video" on device while tw/hk/us/kr all carry
            // motionArtistSquare1x1). Ask the other storefronts
            // for the same catalog ID before believing "none";
            // identity was already strictly matched above.
            for storefront in ["hk", "us", "kr"] {
                guard let html = try? await Self.fetchArtistPageHTML(
                    id: page.id, storefront: storefront, session: session) else { continue }
                video = Self.artistMotionVideoURL(inPage: html, artistID: page.id)
                if video != nil {
                    RunLog.info(.playback, "Apple 动态头图在 \(storefront) 区命中（歌手 \(page.id)）")
                    break
                }
            }
        }
        return ArtistMotion(playlist: video.flatMap(URL.init(string:)), matched: true)
    }

    /// The Apple high-resolution cover for this song, or nil to keep the
    /// original. `duration` is in seconds, 0 when unknown.
    func cover(title: String, artist: String, album: String, duration: TimeInterval = 0) async -> URL? {
        let key = "cover|\(RecordingMatcher.normalized(artist))|\(RecordingMatcher.normalized(album))|\(RecordingMatcher.normalized(title))"
        guard !RecordingMatcher.normalized(title).isEmpty,
              !RecordingMatcher.normalized(artist).isEmpty else { return nil }
        return await resolve(key) { [session] in
            try await Self.fetchCover(title: title, artist: artist, album: album,
                                      duration: duration, session: session)
        }
    }

    private func resolve(_ key: String,
                         fetch: @escaping @Sendable () async throws -> String?) async -> URL? {
        guard Self.isEnabled else { return nil }
        if let entry = entries[key] {
            let age = Date().timeIntervalSince(entry.checkedAt)
            if entry.url != nil, age < Self.positiveLifetime { return entry.url.flatMap(URL.init(string:)) }
            if entry.url == nil, age < Self.negativeLifetime { return nil }
        }
        if let failed = failures[key], Date().timeIntervalSince(failed) < Self.failureLifetime {
            return nil
        }
        if let running = inflight[key] { return await running.value.flatMap(URL.init(string:)) }
        let task = Task<String?, Never> {
            do {
                let found = try await fetch()
                await self.store(found, for: key)
                return found
            } catch {
                await self.noteFailure(key)
                return nil
            }
        }
        inflight[key] = task
        let result = await task.value
        if inflight[key] == task { inflight[key] = nil }
        return result.flatMap(URL.init(string:))
    }

    private func store(_ url: String?, for key: String) {
        entries[key] = Entry(url: url, checkedAt: Date())
        failures[key] = nil
        entries = entries.filter {
            Date().timeIntervalSince($0.value.checkedAt)
                < ($0.value.url != nil ? Self.positiveLifetime : Self.negativeLifetime)
        }
        try? FileManager.default.createDirectory(at: indexURL.deletingLastPathComponent(),
                                                 withIntermediateDirectories: true)
        try? JSONEncoder().encode(entries).write(to: indexURL, options: .atomic)
    }

    private func noteFailure(_ key: String) { failures[key] = Date() }

    // MARK: Fetching

    struct SearchResponse: Decodable {
        struct Result: Decodable {
            var wrapperType: String?
            var artistId: Int?
            var artistName: String?
            var trackName: String?
            var collectionName: String?
            var trackTimeMillis: Int?
            var artworkUrl100: String?
        }
        var results: [Result]
    }

    /// The Taiwan storefront carries the full Chinese catalog; the mainland
    /// one returns no songs at all. Names come back in Traditional script,
    /// which `RecordingMatcher.normalized` folds to Simplified.
    private static func search(term: String, entity: String, session: URLSession) async throws -> [SearchResponse.Result] {
        var components = URLComponents(string: "https://itunes.apple.com/search")!
        components.queryItems = [
            URLQueryItem(name: "term", value: term),
            URLQueryItem(name: "entity", value: entity),
            URLQueryItem(name: "country", value: "TW"),
            URLQueryItem(name: "limit", value: "10"),
        ]
        let (data, response) = try await session.data(from: components.url!)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else {
            throw URLError(.badServerResponse)
        }
        return try JSONDecoder().decode(SearchResponse.self, from: data).results
    }

    private static func fetchArtistArtwork(name: String, aliases: [String],
                                           session: URLSession) async throws -> String? {
        guard let page = try await fetchArtistPage(name: name, aliases: aliases,
                                                   session: session) else { return nil }
        return artistArtworkURL(inPage: page.html, artistID: page.id)
    }

    /// Strict identity match, then the public artist page. Nil when
    /// no catalog artist matches the name exactly.
    private static func fetchArtistPage(name: String, aliases: [String],
                                        session: URLSession) async throws -> (html: String, id: Int)? {
        let wanted = Set(([name] + aliases).map(RecordingMatcher.normalized).filter { !$0.isEmpty })
        // Search the name first, then each alias: the catalog may file
        // the artist under an alias spelling the name search misses.
        var artist: SearchResponse.Result?
        for term in [name] + aliases where !term.isEmpty {
            let hits = try await search(term: term, entity: "musicArtist", session: session)
            artist = hits.first(where: {
                $0.artistId != nil && $0.artistName.map { wanted.contains(RecordingMatcher.normalized($0)) } == true
            })
            if artist != nil { break }
        }
        guard let artist, let id = artist.artistId else {
            RunLog.info(.playback, "Apple 歌手匹配失败：\(name)")
            return nil
        }
        RunLog.info(.playback, "Apple 歌手匹配成功：\(name) → \(artist.artistName ?? "") (\(id))")

        return (try await fetchArtistPageHTML(id: id, storefront: "tw", session: session), id)
    }

    private static func fetchArtistPageHTML(id: Int, storefront: String,
                                            session: URLSession) async throws -> String {
        let page = URL(string: "https://music.apple.com/\(storefront)/artist/\(id)")!
        let (data, response) = try await session.data(from: page)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else {
            throw URLError(.badServerResponse)
        }
        return String(decoding: data, as: UTF8.self)
    }

    /// The header item for this artist in the page's embedded data.
    private static func artistHeaderItem(inPage html: String, artistID: Int) -> [String: Any]? {
        guard let marker = html.range(of: "id=\"serialized-server-data\""),
              let open = html.range(of: ">", range: marker.upperBound..<html.endIndex),
              let close = html.range(of: "</script>", range: open.upperBound..<html.endIndex),
              let root = try? JSONSerialization.jsonObject(
                with: Data(html[open.upperBound..<close.lowerBound].utf8)) else { return nil }
        typealias Object = [String: Any]
        let pages = root as? [Object] ?? (root as? Object)?["data"] as? [Object]
        let sections = (pages?.first?["data"] as? Object)?["sections"] as? [Object] ?? []
        for item in sections.flatMap({ $0["items"] as? [Object] ?? [] }) {
            guard let descriptor = item["contentDescriptor"] as? Object,
                  descriptor["kind"] as? String == "artist",
                  Self.storeAdamID(descriptor) == String(artistID)
            else { continue }
            return item
        }
        return nil
    }

    /// storeAdamID arrives as a string today; accept a number too so
    /// a type flip in Apple's payload cannot silently kill parsing.
    private static func storeAdamID(_ descriptor: [String: Any]) -> String? {
        let raw = (descriptor["identifiers"] as? [String: Any])?["storeAdamID"]
        if let string = raw as? String { return string }
        if let number = raw as? NSNumber { return number.stringValue }
        return nil
    }

    /// The motion header playlist: square first (cropped to the
    /// portrait hero, like the square photo), wide only as fallback.
    static func artistMotionVideoURL(inPage html: String, artistID: Int) -> String? {
        guard let item = artistHeaderItem(inPage: html, artistID: artistID) else {
            // Header item not where it used to be: deep-search the
            // whole page instead of reading it as "no video", but
            // only when this artist's ID is on the page at all.
            return deepMotionVideoURL(inPage: html, artistID: artistID)
        }
        typealias Object = [String: Any]
        let fields: [(String, [String])] = [
            ("videoArtwork", ["motionArtistSquare1x1"]),
            ("wideVideoArtwork", ["motionArtistFullscreen16x9", "motionArtistWide16x9"]),
        ]
        for (field, crops) in fields {
            let dictionary = (item[field] as? Object)?["dictionary"] as? Object
            RunLog.info(.playback, "Apple 动态头图字段 \(field)：\(dictionary?.keys.sorted().joined(separator: ",") ?? "无")")
            // Known crop names first, then any other crop Apple adds:
            // a renamed crop must not read as "no video".
            let ordered = crops + (dictionary?.keys.sorted().filter { !crops.contains($0) } ?? [])
            for crop in ordered {
                if let video = (dictionary?[crop] as? Object)?["video"] as? String,
                   video.hasPrefix("https://") {
                    RunLog.info(.playback, "Apple 动态头图命中 \(field).\(crop)")
                    return video
                }
            }
        }
        // Fixed fields empty/null on this page variant: the video
        // may sit elsewhere in the embedded data. Deep-search
        // before declaring "no video" (that verdict is cached).
        if let deep = deepMotionVideoURL(inPage: html, artistID: artistID) { return deep }
        RunLog.info(.playback, "Apple 动态头图无视频（歌手 \(artistID)）")
        return nil
    }

    /// Whole-page search for a motionArtist* video, square first.
    /// `motionArtist…` keys only exist on artist headers, so any
    /// hit on this artist's own page is theirs; the ID check keeps
    /// a wrong page from lending its video.
    static func deepMotionVideoURL(inPage html: String, artistID: Int) -> String? {
        guard html.contains("\"storeAdamID\":\"\(artistID)\"")
                || html.contains("\"storeAdamID\":\(artistID)") else { return nil }
        // Raw scan: survives any restructuring of the embedded
        // JSON, escaped slashes included.
        for crop in ["motionArtistSquare1x1", "motionArtistFullscreen16x9",
                     "motionArtistWide16x9"] {
            guard let cropRange = html.range(of: crop) else { continue }
            let tail = html[cropRange.upperBound...]
            guard let videoRange = tail.range(of: "\"video\":\""),
                  tail.distance(from: tail.startIndex, to: videoRange.lowerBound) < 4_000,
                  let end = tail[videoRange.upperBound...].firstIndex(of: "\"")
            else { continue }
            let url = String(tail[videoRange.upperBound..<end])
                .replacingOccurrences(of: "\\/", with: "/")
            if url.hasPrefix("https://"), url.contains(".m3u8") {
                RunLog.info(.playback, "Apple 动态头图深搜命中 \(crop)（歌手 \(artistID)）")
                return url
            }
        }
        return nil
    }

    /// The artist header's artwork template from the page's embedded data.
    /// `artwork` first: it is the square identity photo Apple Music
    /// itself crops for the artist page; `wideArtwork`, when present,
    /// is a landscape banner that leaves a blur strip in the hero.
    static func artistArtworkURL(inPage html: String, artistID: Int) -> String? {
        guard let item = artistHeaderItem(inPage: html, artistID: artistID) else { return nil }
        typealias Object = [String: Any]
        for field in ["artwork", "wideArtwork", "circleArtwork"] {
            let dictionary = (item[field] as? Object)?["dictionary"] as? Object
            // Log each field's real size so a landscape-first
            // regression is visible in the console, not guessed.
            print("[AppleArtwork] artist \(artistID) \(field): "
                  + "\(dictionary?["width"] ?? "nil")x\(dictionary?["height"] ?? "nil")")
            if let template = dictionary?["url"] as? String,
               let url = filledTemplate(template,
                                        nativeWidth: dictionary?["width"] as? Int,
                                        nativeHeight: dictionary?["height"] as? Int) {
                return url
            }
        }
        return nil
    }

    /// Request the photo at its native size, capped at 2400px: the
    /// mzstatic CDN serves the original when asked for more than it
    /// has (verified: 2000px and 1123px originals come back native,
    /// a 3000px original serves a true 2400px), so this never
    /// upscales, it just stops throwing resolution away.
    static func filledTemplate(_ template: String, nativeWidth: Int? = nil,
                               nativeHeight: Int? = nil) -> String? {
        guard template.hasPrefix("https://") else { return nil }
        let native = max(nativeWidth ?? 0, nativeHeight ?? 0)
        let size = native > 0 ? min(native, 2400) : 2400
        return template.replacingOccurrences(of: "{w}x{h}{c}.{f}",
                                             with: "\(size)x\(size)bb.jpg")
    }

    private static func fetchCover(title: String, artist: String, album: String,
                                   duration: TimeInterval, session: URLSession) async throws -> String? {
        let target = RecordingTarget(title: title, artists: [artist], album: album, duration: duration)
        let songs = try await search(term: "\(title) \(artist)", entity: "song", session: session)
        if let found = pickCover(from: songs, target: target) { return found }
        // The song may be filed under a compilation; the album itself is
        // still a strict identity for its cover.
        guard !album.isEmpty else { return nil }
        let albums = try await search(term: "\(album) \(artist)", entity: "album", session: session)
        return pickAlbumCover(from: albums, target: target)
    }

    /// Strict cover identity: same base title, main artist credited, and
    /// either the same album or a near-identical length. Among those, the
    /// same-album hit wins; a wrong cover is worse than the original.
    static func pickCover(from results: [SearchResponse.Result], target: RecordingTarget) -> String? {
        var best: (score: Double, url: String)?
        for result in results {
            guard let track = result.trackName, let artist = result.artistName,
                  let artwork = result.artworkUrl100,
                  let match = RecordingMatcher.titleMatch(track, target: target), match.sameBase,
                  RecordingMatcher.creditsMainArtist([artist], target: target) else { continue }
            let sameAlbum = !target.album.isEmpty
                && RecordingTitle(result.collectionName ?? "").base == target.album
            let seconds = Double(result.trackTimeMillis ?? 0) / 1000
            let sameLength = target.duration > 0 && seconds > 0 && abs(seconds - target.duration) <= 3
            guard sameAlbum || sameLength else { continue }
            let score = (sameAlbum ? 20.0 : 0) + (sameLength ? 10.0 : 0) + (match.exact ? 4 : 0)
            if best == nil || score > best!.score {
                best = (score, upgradedArtworkURL(artwork))
            }
        }
        return best?.url
    }

    static func pickAlbumCover(from results: [SearchResponse.Result], target: RecordingTarget) -> String? {
        for result in results {
            guard let collection = result.collectionName, let artist = result.artistName,
                  let artwork = result.artworkUrl100,
                  RecordingTitle(collection).base == target.album, !target.album.isEmpty,
                  RecordingMatcher.creditsMainArtist([artist], target: target) else { continue }
            return upgradedArtworkURL(artwork)
        }
        return nil
    }

    /// `…/100x100bb.jpg` serves any square size from the same path.
    static func upgradedArtworkURL(_ url: String) -> String {
        url.replacingOccurrences(of: "100x100bb", with: "1200x1200bb")
    }
}

/// A track cover that swaps in the Apple high-resolution artwork once a
/// strict match lands, and otherwise keeps the original picture.
struct AppleCoverImage: View {
    let original: URL?
    let title: String
    let artist: String
    var album: String = ""
    var duration: TimeInterval = 0
    var animated: Bool = true

    @State private var appleURL: URL?
    @State private var resolvedKey: String?

    private var key: String { "\(artist)|\(album)|\(title)" }

    var body: some View {
        CachedAsyncImage(url: resolvedKey == key ? (appleURL ?? original) : original,
                         animated: animated)
            .task(id: key) {
                guard AppleArtworkResolver.isEnabled else { return }
                let found = await AppleArtworkResolver.shared.cover(
                    title: title, artist: artist, album: album, duration: duration)
                guard !Task.isCancelled else { return }
                appleURL = found
                resolvedKey = key
            }
    }
}
