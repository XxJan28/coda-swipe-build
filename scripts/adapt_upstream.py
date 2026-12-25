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
