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
