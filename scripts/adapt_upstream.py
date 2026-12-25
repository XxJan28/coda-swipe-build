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
        assert old in s, f"{path}: not found: {old}"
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
# 暂无歌单 with no retry, and diagnostic errors get truncated at 2 lines.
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

# Temporary empty-shelf diagnostics (display only; no behaviour change).
adapt(
    "coda/Sources/Coda/Features/Explore/AggregateExplore.swift",
    [
        (
            '    @Published private(set) var isSettled = false',
            '    @Published private(set) var isSettled = false\n    /// Temporary on-device diagnostics for empty shelves; display only.\n    @Published private(set) var diagRefresh = "未进入"\n    @Published private(set) var diagGate = "未调用"\n    @Published private(set) var diagRequests: [String: String] = [:]',
        ),
        (
            '    var errorMessage: String? { !isLoading && eligible.isEmpty ? failed.first.flatMap { states[$0]?.error } : nil }',
            '    var errorMessage: String? { !isLoading && eligible.isEmpty ? failed.first.flatMap { states[$0]?.error } : nil }\n    /// Every state\'s error, shown regardless of errorMessage\'s conditions.\n    var diagText: String {\n        var lines = ["refresh: \\(diagRefresh)", "gate.begin: \\(diagGate)",\n                     "source数: \\(keys.count) items: \\(items.count) loading: \\(isLoading) settled: \\(isSettled)",\n                     "errorMessage: \\(errorMessage ?? "nil")"]\n        for key in keys {\n            let id = "\\(key.source.provider.rawValue)|\\(key.source.feed.id)"\n            lines.append("\\(id) \\(diagRequests[id] ?? "未请求") nextOffset: \\(states[key]?.next.map { String($0.offset) } ?? "nil") state错误: \\(states[key]?.error ?? "无")")\n        }\n        return lines.joined(separator: "\\n")\n    }',
        ),
        (
            '    func refresh(_ category: ExploreCategory, force: Bool = false) async {\n        await Task {\n            let key = Self.refreshKey(of: category)\n            guard let ticket = gate.begin(key: key, lifetime: 900, force: force) else { return }',
            '    func refresh(_ category: ExploreCategory, force: Bool = false) async {\n        diagRefresh = "进入 force=\\(force)"\n        await Task {\n            let key = Self.refreshKey(of: category)\n            let ticket = gate.begin(key: key, lifetime: 900, force: force)\n            diagGate = ticket == nil ? "nil" : "ticket"\n            guard let ticket else { return }',
        ),
        (
            '                for key in targets {\n                    let cursor = states[key]?.next ?? .init()\n                    let fetch = fetch',
            '                for key in targets {\n                    let cursor = states[key]?.next ?? .init()\n                    diagRequests["\\(key.source.provider.rawValue)|\\(key.source.feed.id)"] = "offset=\\(cursor.offset) 请求中"\n                    let fetch = fetch',
        ),
        (
            '                    case .success(let page):\n                        rounds[round][key] = page.playlists\n                        states[key]?.next = page.next\n                        mix()\n                    case .failure(let error):\n                        states[key]?.error = error.localizedDescription',
            '                    case .success(let page):\n                        rounds[round][key] = page.playlists\n                        states[key]?.next = page.next\n                        let id = "\\(key.source.provider.rawValue)|\\(key.source.feed.id)"\n                        diagRequests[id] = "\\(diagRequests[id] ?? "") 插件返回: \\(page.rawCount.map(String.init) ?? "?") 解析后: \\(page.playlists.count)"\n                        mix()\n                    case .failure(let error):\n                        states[key]?.error = error.localizedDescription\n                        let id = "\\(key.source.provider.rawValue)|\\(key.source.feed.id)"\n                        diagRequests[id] = "\\(diagRequests[id] ?? "") 请求失败"',
        ),
    ],
)

# Temporary diagnostic raw item count on ExplorePage.
adapt(
    "coda/Sources/Coda/Core/API/Shared/Platform/Models/ExploreModels.swift",
    [
        (
            'struct ExplorePage {\n    var playlists: [PlaylistSummary]\n    /// Nil after the last page.\n    var next: ExploreCursor?\n}',
            'struct ExplorePage {\n    var playlists: [PlaylistSummary]\n    /// Nil after the last page.\n    var next: ExploreCursor?\n    /// Temporary diagnostic: items the plugin returned before parsing.\n    var rawCount: Int? = nil\n}',
        ),
    ],
)

# Temporary diagnostic block under empty/error shelves.
adapt(
    "coda/Sources/Coda/Features/Explore/ExploreShelves.swift",
    [
        (
            '            if model.items.isEmpty, let error = model.errorMessage {\n                HStack(spacing: Theme.Spacing.control) {\n                    Text(error).foregroundStyle(.secondary).lineLimit(4)\n                    Button("重试") { Task { await model.refresh(category, force: true) } }\n                }\n                .font(Theme.Typography.secondary)\n                .frame(maxWidth: .infinity, minHeight: 64)\n                .padding(.horizontal, phoneLayout.contentInset)',
            '            if model.items.isEmpty, let error = model.errorMessage {\n                VStack(alignment: .leading, spacing: 4) {\n                    HStack(spacing: Theme.Spacing.control) {\n                        Text(error).foregroundStyle(.secondary).lineLimit(4)\n                        Button("重试") { Task { await model.refresh(category, force: true) } }\n                    }\n                    .font(Theme.Typography.secondary)\n                    .frame(maxWidth: .infinity, minHeight: 64)\n                    .padding(.horizontal, phoneLayout.contentInset)\n                    diagView\n                }',
        ),
        (
            '                .font(Theme.Typography.secondary)\n                .frame(maxWidth: .infinity, minHeight: 120)',
            '                .font(Theme.Typography.secondary)\n                .frame(maxWidth: .infinity, minHeight: 120)\n                diagView',
        ),
        (
            '    private var pageLoading: HorizontalPageLoading {',
            '    /// Temporary on-device diagnostics under an empty shelf; no account data.\n    private var diagView: some View {\n        VStack(alignment: .leading, spacing: 2) {\n            Text("诊断 提交: \\(AppAboutInfo().commit ?? "无")")\n            Text("插件: \\(plugins.plugins.map { "\\($0.manifest.name.localized) \\($0.manifest.version)" }.joined(separator: ", "))")\n            Text(model.diagText)\n        }\n        .font(.caption2.monospaced())\n        .foregroundStyle(.secondary)\n        .frame(maxWidth: .infinity, alignment: .leading)\n        .padding(.horizontal, phoneLayout.contentInset)\n        .textSelection(.enabled)\n    }\n\n    private var pageLoading: HorizontalPageLoading {',
        ),
        (
            '    @ObservedObject private var model: ExploreCategoryModel\n\n    init(category: ExploreCategory) {',
            '    @ObservedObject private var model: ExploreCategoryModel\n    @ObservedObject private var plugins = PluginManager.shared\n\n    init(category: ExploreCategory) {',
        ),
    ],
)
