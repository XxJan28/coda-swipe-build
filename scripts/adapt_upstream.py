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
    /// Songs not yet registered while chunked loading (P1-7) is in flight.
    private var pendingSongs: [ProviderSong] = []
    private var registeredTracks: [Track] = []
    private var chunkGeneration = 0
    private var pendingGeneration = -1

    /// The complete list, finishing registration synchronously if chunked
    /// loading is still in flight. Play-all, search, sort, shuffle and
    /// download must use this, never the progressively published prefix.
    @discardableResult
    func completeTracks() -> [Track] {
        guard !pendingSongs.isEmpty, pendingGeneration == loadGeneration else { return tracks }
        chunkGeneration += 1
        let rest = (try? PlatformCatalogStore.shared.tracks(pendingSongs)) ?? []
        pendingSongs = []
        registeredTracks += rest
        tracks = registeredTracks
        isLoadingMore = false
        return tracks
    }""",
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
        pendingSongs = content.songs
        pendingGeneration = generation
        registeredTracks = []
        isLoading = false
        isLoadingMore = content.songs.count > 100
        while !pendingSongs.isEmpty {
            guard valid(generation, scope: scope), chunk == chunkGeneration else {
                // Superseded, or completeTracks() already finished the list.
                break
            }
            let slice = Array(pendingSongs.prefix(100))
            pendingSongs.removeFirst(slice.count)
            registeredTracks += try PlatformCatalogStore.shared.tracks(slice)
            tracks = registeredTracks
            if !pendingSongs.isEmpty {
                try? await Task.sleep(for: .milliseconds(16))
            }
        }
        if chunk == chunkGeneration {
            pendingSongs = []
            isLoadingMore = false
        }
        var loaded = detail
        loaded.tracks = registeredTracks
        loaded.trackIds = registeredTracks.map { TrackIDRef(id: $0.id) }
        loaded.trackCount = registeredTracks.count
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
                player.play(tracks: model.completeTracks(), source: detail.playSource,""",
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
