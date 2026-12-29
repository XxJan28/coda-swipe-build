#!/usr/bin/env python3
"""Adapt upstream Coda (1e8deb6) sources to the final iOS 27 tab model.

Run from the repository root after cloning upstream into ./coda.
Fails loudly if upstream text drifts.
"""
import pathlib


def adapt(path: str, pairs: list[tuple[str, str]]) -> None:
    p = pathlib.Path(path)
    s = p.read_text()
    for old, new in pairs:
        if old not in s:
            # Hard failure: a patch that does not apply must fail the
            # build, never silently skip (assert can be stripped by -O).
            raise SystemExit(f"adapt failed, {path}: not found: {old}")
        s = s.replace(old, new, 1)
    p.write_text(s)
    print(f"adapted {path}")


# MainWindow (compact macOS/iPad chrome): new searchPage case, barOrder,
# system segmented CompactSystemTabBar instead of the removed custom
# GlassTabBar, and its sidebar search page is the independent search page.
adapt(
    "coda/Sources/Coda/Features/MainWindow.swift",
    [
        (
            "        case .library: return $libraryPath\n        }",
            "        case .library: return $libraryPath\n        case .searchPage: return $searchPath\n        }",
        ),
        (
            "        case .library: libraryPath = []\n        }",
            "        case .library: libraryPath = []\n        case .searchPage: searchPath = []\n        }",
        ),
        (
            "        case .library: .account\n        }",
            "        case .library: .account\n        case .searchPage: .search\n        }",
        ),
        (
            "IOSTab.barItems.firstIndex { $0.tab == tab } ?? 0",
            "IOSTab.barOrder.firstIndex(of: tab) ?? 0",
        ),
        (
            "GlassTabBar(items: IOSTab.barItems, selection: compactTabSelection, onReselect: popToRoot)",
            "CompactSystemTabBar(selection: compactTabSelection, onReselect: popToRoot)",
        ),
        (
            'SearchView(query: "", focusRequested: searchFocusRequested)',
            'SearchView(query: "", focusRequested: searchFocusRequested, showsExploreShelves: false)',
        ),
    ],
)

# Pushed search destination is the independent search page, not explore.
adapt(
    "coda/Sources/Coda/Features/Navigation.swift",
    [
        (
            "SearchView(query: query)",
            "SearchView(query: query, showsExploreShelves: false)",
        ),
    ],
)

# Explore shelves (upstream 1e8deb6): the settled-empty state shows a bare
# 暂无歌单 with no retry, and error text gets truncated at 2 lines.
adapt(
    "coda/Sources/Coda/Features/Explore/ExploreShelves.swift",
    [
        (
            '                    Text(error).foregroundStyle(.secondary).lineLimit(2)',
            '                    Text(error).foregroundStyle(.secondary).lineLimit(4)',
        ),
        (
            '''            } else if model.items.isEmpty, !model.isLoading, model.isSettled {
                Text("暂无歌单")
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, minHeight: 120)''',
            '''            } else if model.items.isEmpty, !model.isLoading, model.isSettled {
                HStack(spacing: Theme.Spacing.control) {
                    Text("暂无歌单").foregroundStyle(.secondary)
                    Button("重试") { Task { await model.refresh(category, force: true) } }
                        .frame(minWidth: 44, minHeight: 44)
                        .contentShape(Rectangle())
                }
                .font(Theme.Typography.secondary)
                .frame(maxWidth: .infinity, minHeight: 120)''',
        ),
    ],
)

# Explore shelf requests: background run log only (feed, counts, error;
# no account data), and an empty result is not cached as success, so the
# next visit or the retry button re-requests instead of waiting out the
# 900-second freshness gate.
adapt(
    "coda/Sources/Coda/Features/Explore/AggregateExplore.swift",
    [
        (
            "            gate.finish(ticket, success: failed.isEmpty)",
            "            gate.finish(ticket, success: failed.isEmpty && !items.isEmpty)",
        ),
        (
            '                for key in targets {\n                    let cursor = states[key]?.next ?? .init()\n                    let fetch = fetch\n                    group.addTask { @MainActor in\n                        do { return (key, .success(try await fetch(key.source, cursor))) }\n                        catch { return (key, .failure(error)) }\n                    }\n                }',
            '                for key in targets {\n                    let cursor = states[key]?.next ?? .init()\n                    let logFeed = "\\(key.source.provider.rawValue)|\\(key.source.feed.id)"\n                    let fetch = fetch\n                    group.addTask { @MainActor in\n                        do {\n                            let page = try await PerfSignpost.measure("探索", "货架fetch \(logFeed)") { try await fetch(key.source, cursor) }\n                            RunLog.info(.plugin, "探索歌单 feed=\\(logFeed) offset=\\(cursor.offset) 返回=\\(page.rawCount.map(String.init) ?? "?") 解析后=\\(page.playlists.count)")\n                            return (key, .success(page))\n                        } catch {\n                            RunLog.error(.plugin, "探索歌单失败 feed=\\(logFeed) offset=\\(cursor.offset) \\(error.localizedDescription)")\n                            return (key, .failure(error))\n                        }\n                    }\n                }',
        ),
    ],
)

# Plugin-returned item count before parsing, for the run log above.
adapt(
    "coda/Sources/Coda/Core/API/Shared/Platform/Models/ExploreModels.swift",
    [
        (
            'struct ExplorePage {\n    var playlists: [PlaylistSummary]\n    /// Nil after the last page.\n    var next: ExploreCursor?\n}',
            'struct ExplorePage {\n    var playlists: [PlaylistSummary]\n    /// Nil after the last page.\n    var next: ExploreCursor?\n    /// Items the plugin returned before parsing, for the run log.\n    var rawCount: Int? = nil\n}',
        ),
    ],
)

# Perf: shelf timing from mount to first non-empty data (begin/end pair,
# logged once per mount; already-loaded shelves end immediately).
adapt(
    "coda/Sources/Coda/Features/Explore/ExploreShelves.swift",
    [
        (
            '        .task(id: ExploreCategoryModel.refreshKey(of: category)) { await model.refresh(category) }',
            '        .onAppear {\n            PerfSignpost.begin("shelf-\\(category.title)")\n            if !model.items.isEmpty { PerfSignpost.end("探索", "货架挂载 \\(category.title)", key: "shelf-\\(category.title)") }\n        }\n        .onChange(of: model.items.isEmpty) { isEmpty in\n            if !isEmpty { PerfSignpost.end("探索", "货架挂载 \\(category.title)", key: "shelf-\\(category.title)") }\n        }\n        .task(id: ExploreCategoryModel.refreshKey(of: category)) { await model.refresh(category) }',
        ),
    ],
)

# Perf P1-6: avoid deep-comparing the whole track list on every body
# update; publish on a cheap revision key instead.
adapt(
    "coda/Sources/Coda/Features/Shared/PhoneCoverFlow.swift",
    [
        (
            "            .onChange(of: songs, perform: publish)",
            "            .onChange(of: songs.revisionKey) { _ in publish(songs) }",
        ),
        (
            "    let context: PlayContext?\n}",
            "    let context: PlayContext?\n\n    /// Cheap change key: avoids Equatable deep-compare of all tracks.\n    var revisionKey: String {\n        \"\\(title)|\\(tracks.count)|\\(tracks.first?.id ?? 0)|\\(tracks.last?.id ?? 0)|\\(isLoading)|\\(cover ?? \"\")\"\n    }\n}",
        ),
    ],
)

# Perf P1-7: chunked registration of plugin playlist songs. The store
# exposes unregistered content; PlaylistContent registers ~100 at a time,
# publishing progressively, and finishes synchronously on demand so
# play-all / search / sort / shuffle / download always see the full list.
adapt(
    "coda/Sources/Coda/Core/API/Shared/PlatformCatalogStore.swift",
    [
        (
            "    func playlistDetail(id: Int) async throws -> PlaylistDetailPage {",
            '''    /// Unregistered songs + summary for chunked registration (P1-7).
    func playlistContent(id: Int) async throws
        -> (summary: PlaylistSummary, content: PlatformPlaylistContent) {
        let ticket = MusicProviderContext.shared.ticket
        await prepareCatalog()
        try MusicProviderContext.shared.check(ticket)
        let item = try catalogPlaylist(id)
        let content = try await MusicLibrary.capability((any PlatformPlaylistReading).self).loadPlaylist(item, id: id)
        try MusicProviderContext.shared.check(ticket)
        let summary = try playlist(content.playlist, owned: content.isOwned,
                                   liked: content.isLiked, chart: content.isChart)
        return (summary, content)
    }

    func playlistDetail(id: Int) async throws -> PlaylistDetailPage {''',
        ),
    ],
)

adapt(
    "coda/Sources/Coda/Core/Storage/PlaylistContent.swift",
    [
        (
            """    @Published var sortOrder: PlaylistTrackSort = .addedNewestFirst {
        didSet { orderedTracks = sortOrder.sorted(tracks) }
    }""",
            """    @Published var sortOrder: PlaylistTrackSort = .addedNewestFirst {
        didSet {
            // Sorting always uses the complete list, never a partial chunk.
            _ = completeTracks()
            orderedTracks = sortOrder.sorted(tracks)
        }
    }
    /// Chunked registration state (P1-7): a slice leaves pending only
    /// after registering successfully, so failures never silently drop songs.
    private var chunkState: ChunkedRegistration<ProviderSong, Track>?
    /// Injected-loader path: tracks arrive registered, chunking only
    /// publishes them progressively (privileges merge once, on return).
    private var injectedChunkState: ChunkedRegistration<Track, Track>?
    private var allChunkSongs: [ProviderSong] = []
    private var chunkGeneration = 0
    private var pendingGeneration = -1
    /// Non-nil when registration failed after retry + whole-batch fallback.
    @Published var chunkError: String?
    var chunkIncomplete: Bool {
        (chunkState.map { !$0.isComplete } ?? false)
            || (injectedChunkState.map { !$0.isComplete } ?? false)
    }
    var chunkLoadedCount: Int { injectedChunkState?.loadedCount ?? chunkState?.loadedCount ?? tracks.count }
    var chunkTotalCount: Int { injectedChunkState?.totalCount ?? chunkState?.totalCount ?? tracks.count }

    /// The complete list, finishing registration synchronously if chunked
    /// loading is still in flight: retry once per slice, then whole-batch
    /// fallback. Still failing keeps the loaded prefix, sets `chunkError`
    /// (retryable from the UI) and never drops the remaining songs.
    @discardableResult
    func completeTracks() -> [Track] {
        if var injected = injectedChunkState, !injected.isComplete,
           pendingGeneration == loadGeneration {
            chunkGeneration += 1
            try? injected.registerAll { $0 }
            injectedChunkState = injected
            tracks = injected.registered
            isLoadingMore = false
            return tracks
        }
        guard var state = chunkState, !state.isComplete,
              pendingGeneration == loadGeneration else { return tracks }
        chunkGeneration += 1
        do {
            try state.registerAll { try PlatformCatalogStore.shared.tracks($0) }
        } catch {
            do {
                try state.registerWholeBatch(allSongs: allChunkSongs) {
                    try PlatformCatalogStore.shared.tracks($0)
                }
            } catch {
                chunkState = state
                tracks = state.registered
                isLoadingMore = false
                chunkError = String(localized: "歌单加载不完整，已加载 \(state.loadedCount)/\(state.totalCount) 首")
                RunLog.error(.plugin, "歌单分片注册失败 已加载=\(state.loadedCount)/\(state.totalCount) \(error.localizedDescription)")
                return tracks
            }
        }
        chunkState = state
        tracks = state.registered
        isLoadingMore = false
        chunkError = nil
        return tracks
    }

    /// UI retry for a failed chunked load.
    func retryCompleteTracks() { _ = completeTracks() }
""",
        ),
        (
            # nil = real app path (unregistered chunked registration);
            # non-nil = injected loader (tests/other providers), whose
            # response and privileges must be honoured, never bypassed.
            "    private let detailLoader: (Int) async throws -> PlaylistDetailPage",
            "    private let detailLoader: ((Int) async throws -> PlaylistDetailPage)?",
        ),
        (
            "         detailLoader: @escaping (Int) async throws -> PlaylistDetailPage = { try await MusicLibrary.playlistDetail(id: $0) },",
            "         detailLoader: ((Int) async throws -> PlaylistDetailPage)? = nil,",
        ),
        (
            """    var filteredTracks: [Track] {
        let query = filter.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return orderedTracks }""",
            """    var filteredTracks: [Track] {
        let query = filter.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return orderedTracks }""",
        ),
        (
            "            let response = try await detailLoader(playlistID)",
            """            let response = try await loadDetailChunked(generation: generation, scope: scope)""",
        ),
        (
            "    private func loadRemainingTracks(generation: Int, scope: String?, token: UUID?, background: Bool) async throws {",
            '''    /// Fetches unregistered songs and registers ~100 at a time, yielding
    /// to the main thread between chunks and publishing progressively.
    /// Order and total are unchanged; a newer load (generation/scope)
    /// discards this one's chunks. Returns the complete page.
    private func loadDetailChunked(generation: Int, scope: String?) async throws -> PlaylistDetailPage {
        if let detailLoader {
            // Injected loader: return its page untouched. The caller owns
            // validation (truncated membership), recommendation/removal
            // filtering, privileges merge and remaining-pages loading;
            // publishing detail/tracks here first corrupted all three
            // (PlaylistLoadingTests truncated/interrupted/refresh).
            // Tracks arrive registered, so no chunk registration needed.
            let response = try await detailLoader(playlistID)
            guard valid(generation, scope: scope) else { throw CancellationError() }
            chunkState = nil
            injectedChunkState = nil
            chunkError = nil
            return response
        }
        let (summary, content) = try await MusicLibrary.playlistContent(id: playlistID)
        guard valid(generation, scope: scope) else {
            throw CancellationError()
        }
        var detail = PlaylistDetail(summary: summary)
        detail.qishuiFeed = content.qishuiFeed
        if let description = content.description, !description.isEmpty { detail.description = description }
        detail.trackCount = content.songs.count
        self.detail = detail
        chunkGeneration += 1
        let chunk = chunkGeneration
        allChunkSongs = content.songs
        injectedChunkState = nil
        chunkState = ChunkedRegistration(songs: content.songs)
        pendingGeneration = generation
        chunkError = nil
        isLoading = false
        isLoadingMore = content.songs.count > 100
        while let state = chunkState, !state.isComplete {
            guard valid(generation, scope: scope), chunk == chunkGeneration else {
                // Superseded, or completeTracks() already finished the list.
                break
            }
            var next = state
            do {
                try next.registerNext { try PlatformCatalogStore.shared.tracks($0) }
            } catch {
                try? await Task.sleep(for: .milliseconds(300))
                do {
                    try next.registerNext { try PlatformCatalogStore.shared.tracks($0) }
                } catch {
                    // Whole-batch fallback; still failing keeps the prefix,
                    // surfaces a retryable error and stops (no silent drop).
                    do {
                        try next.registerWholeBatch(allSongs: allChunkSongs) {
                            try PlatformCatalogStore.shared.tracks($0)
                        }
                    } catch {
                        chunkState = next
                        tracks = next.registered
                        chunkError = String(localized: "歌单加载不完整，已加载 \(next.loadedCount)/\(next.totalCount) 首")
                        RunLog.error(.plugin, "歌单分片注册失败 已加载=\(next.loadedCount)/\(next.totalCount) \(error.localizedDescription)")
                        break
                    }
                }
            }
            guard chunk == chunkGeneration else { break }
            chunkState = next
            tracks = next.registered
            if !next.isComplete {
                try? await Task.sleep(for: .milliseconds(16))
            }
        }
        if chunk == chunkGeneration {
            isLoadingMore = false
        }
        let registeredTracks = chunkState?.registered ?? tracks
        var loaded = detail
        loaded.tracks = registeredTracks
        loaded.trackIds = registeredTracks.map { TrackIDRef(id: $0.id) }
        loaded.trackCount = content.songs.count
        if PlatformCatalogStore.shared.isFavoritesPlaylist(content.playlist), !content.isChart {
            PlatformCatalogStore.shared.rememberLikedCover(id: playlistID, firstTrack: registeredTracks.first)
        }
        return .init(playlist: loaded, privileges: nil)
    }

    private func loadRemainingTracks(generation: Int, scope: String?, token: UUID?, background: Bool) async throws {''',
        ),
    ],
)

# Play-all (and shuffle, which walks that queue) uses the complete list.
adapt(
    "coda/Sources/Coda/Features/Detail/PlaylistDetailView.swift",
    [
        (
            """            onPlayAll: {
                player.play(tracks: playable, source: detail.playSource,""",
            """            onPlayAll: {
                let list = model.completeTracks()
                if model.chunkIncomplete {
                    ToastCenter.shared.show(String(localized: "歌单未加载完，只播放已加载的 \(model.chunkLoadedCount)/\(model.chunkTotalCount) 首"))
                }
                player.play(tracks: list, source: detail.playSource,""",
        ),
    ],
)

# In-list search completes registration before filtering (complete list).
adapt(
    "coda/Sources/Coda/Features/Detail/PlaylistDetailView.swift",
    [
        (
            """                .panelRefresh(key: "playlist:\\(playlistID):\\(account.libraryRevision):\\(downloads.network.isKnown):\\(downloads.network.connected)") {
                    await loadPlaylist(force: $0)
                }""",
            """                .panelRefresh(key: "playlist:\\(playlistID):\\(account.libraryRevision):\\(downloads.network.isKnown):\\(downloads.network.connected)") {
                    await loadPlaylist(force: $0)
                }
                .onChange(of: model.filter) { query in
                    if !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        _ = model.completeTracks()
                    }
                }""",
        ),
    ],
)

# P1-7 failure/partial banner with retry; download stays enabled for the
# loaded prefix instead of being disabled forever after a chunk failure.
adapt(
    "coda/Sources/Coda/Features/Detail/PlaylistDetailView.swift",
    [
        (
            """        } else if model.tracks.count < detail.trackCount {
            Text("已载入 \\(model.tracks.count)/\\(detail.trackCount) 首")
                .font(Theme.Typography.caption)
                .foregroundStyle(.secondary)
                .padding(.horizontal, Theme.Layout.contentInset)
        }""",
            """        } else if model.tracks.count < detail.trackCount {
            HStack(spacing: Theme.Spacing.control) {
                Text(model.chunkError ?? String(localized: "已载入 \\(model.tracks.count)/\\(detail.trackCount) 首，未加载完时播放/下载只包含已加载部分"))
                    .font(Theme.Typography.caption)
                    .foregroundStyle(.secondary)
                if model.chunkError != nil {
                    Button("重试") { model.retryCompleteTracks() }
                        .frame(minWidth: 44, minHeight: 44)
                        .contentShape(Rectangle())
                }
            }
            .padding(.horizontal, Theme.Layout.contentInset)
        }""",
        ),
        (
            "                                     enabled: model.canDownloadAll, menuPresentation: true)",
            "                                     enabled: !model.tracks.isEmpty, menuPresentation: true)",
        ),
    ],
)

# LX watchdog: surface a poisoned (timed-out) script in the source list
# and tell the user; it stays disabled for the rest of this app run.
adapt(
    "coda/Sources/Coda/Core/Player/AudioSources/CustomSource/CustomSourceStore.swift",
    [
        (
            """        runtime.onUpdateNotice = { [weak self] notice in
            Task { @MainActor in self?.updateNotices[id] = notice }
        }""",
            """        runtime.onUpdateNotice = { [weak self] notice in
            Task { @MainActor in self?.updateNotices[id] = notice }
        }
        runtime.onPoisoned = { [weak self] in
            Task { @MainActor in
                self?.statuses[id] = .failed(String(localized: "运行超时，已停用（重启 App 后恢复）"))
                self?.runtimes[id] = nil
                ToastCenter.shared.show(String(localized: "音源 \\(source.name) 运行超时，已停用"))
            }
        }""",
        ),
    ],
)

# Duplicate-key guards: untrusted/persisted data must never trap.
# Download jobs: keep last; catalog jobs themselves untouched.
# Explore/picker states and desktop lyric rows: first wins; lyric lines
# themselves are never dropped from the list.
adapt("coda/Sources/Coda/Core/Storage/DownloadManager.swift", [(
    """        let completedAtStart = Dictionary(uniqueKeysWithValues: catalog.jobs.filter {
            $0.status == .complete
        }.map { ($0.id, (assetID: $0.assetID, attempt: $0.attempt)) })""",
    """        let completedAtStart = Dictionary(catalog.jobs.filter {
            $0.status == .complete
        }.map { ($0.id, (assetID: $0.assetID, attempt: $0.attempt)) },
            uniquingKeysWith: { _, last in last })""",
)])
adapt("coda/Sources/Coda/Features/Explore/AggregateExplore.swift", [(
    "            states = Dictionary(uniqueKeysWithValues: keys.map { ($0, State()) })",
    "            states = Dictionary(keys.map { ($0, State()) }, uniquingKeysWith: { first, _ in first })",
)])
adapt("coda/Sources/Coda/Features/Player/PlaybackSourcePicker.swift", [(
    "        platforms = Dictionary(uniqueKeysWithValues: ids.map { ($0, PlatformState.loading) })",
    "        platforms = Dictionary(ids.map { ($0, PlatformState.loading) }, uniquingKeysWith: { first, _ in first })",
)])
adapt("coda/Sources/Coda/Features/Player/DesktopLyricScrollTransition.swift", [
    ("        let initialY = Dictionary(uniqueKeysWithValues: positions)",
     "        let initialY = Dictionary(positions, uniquingKeysWith: { first, _ in first })"),
    ("""        rows = Dictionary(uniqueKeysWithValues: plan.map { index, offset, delay in
            (index, Row(initialOffset: offset, delay: delay * scale, spring: spring,
                        settlingDuration: settling * scale, timeScale: 1 / scale, startedAt: date))
        })""",
     """        rows = Dictionary(plan.map { index, offset, delay in
            (index, Row(initialOffset: offset, delay: delay * scale, spring: spring,
                        settlingDuration: settling * scale, timeScale: 1 / scale, startedAt: date))
        }, uniquingKeysWith: { first, _ in first })"""),
])

# Cellular prefetch is intended (user decision): sync upstream assertion.
# Expensive access allowed; constrained (low data mode) still forbidden.
adapt("coda/Tests/CodaCoreTests/NeteaseCDNHostTests.swift", [(
    "#expect(requests.allSatisfy { !$0.allowsExpensiveNetworkAccess && !$0.allowsConstrainedNetworkAccess })",
    "#expect(requests.allSatisfy { $0.allowsExpensiveNetworkAccess && !$0.allowsConstrainedNetworkAccess })",
)])

# Remaining assembled-tree uniqueKeysWithValues with data-driven keys:
# a script declaring both a token and its alias, persisted lyric checks
# whose raw values collide, or repeated timed indices must not trap.
# First wins in each case.
adapt("coda/Sources/Coda/Core/Player/AudioSources/CustomSource/LXQualityToken.swift", [(
    "        Dictionary(uniqueKeysWithValues: effective(declared).map { (named($0)!.canonical, $0) })",
    "        Dictionary(effective(declared).map { (named($0)!.canonical, $0) }, uniquingKeysWith: { first, _ in first })",
)])
adapt("coda/Sources/Coda/Core/Storage/OfflineMetadataStore.swift", [(
    "        self.checks = Dictionary(uniqueKeysWithValues: checks.map { ($0.key.rawValue, $0.value) })",
    "        self.checks = Dictionary(checks.map { ($0.key.rawValue, $0.value) }, uniquingKeysWith: { first, _ in first })",
)])
adapt("coda/Sources/Coda/Core/Player/Lyrics/TimedLyricTextBuilder.swift", [(
    """            let characterPositions = Dictionary(
                uniqueKeysWithValues: timedIndices.enumerated().map {
                    ($0.element, $0.offset)
                }
            )""",
    """            let characterPositions = Dictionary(
                timedIndices.enumerated().map {
                    ($0.element, $0.offset)
                }, uniquingKeysWith: { first, _ in first }
            )""",
)])

# stringTablesFollowTheLanguage: on an English CI machine withoutRegion
# is "en", so the dictionary literal [withoutRegion: "near", "en": "en"]
# has duplicate keys and traps. Merge instead, near table wins.
adapt("coda/Tests/CodaCoreTests/PluginRuntimeTests.swift", [(
    'locales: [withoutRegion: "near", "en": "en"]',
    'locales: Dictionary([(withoutRegion, "near"), ("en", "en")], uniquingKeysWith: { first, _ in first })',
)])

# signInOffersWhatThePluginImplements opens https://localhost/ as its web
# login page. The web-session host gate (declared hosts only) rejects it
# because the test manifest declares only example.com, the JS call throws,
# and the test polls `verification` forever. Declare localhost in the
# test manifest; assertions unchanged.
adapt("coda/Tests/CodaCoreTests/PluginWebPageTests.swift", [(
    'PluginRuntimeTests.manifest(id: "login-methods", requires: ["auth@1"], permissions: ["ui.web"])',
    'PluginRuntimeTests.manifest(id: "login-methods", requires: ["auth@1"], permissions: ["ui.web"], hosts: ["example.com", "localhost"])',
)])
