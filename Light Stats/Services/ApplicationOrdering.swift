//
//  ApplicationOrdering.swift
//  Light Stats
//

import CoreGraphics
import Foundation

/// Ordering for the window switcher's applications and cross-application window list.
nonisolated enum ApplicationOrdering {

    /// Most-recently-used first, with anything the tracker has never seen appended in the order
    /// `NSWorkspace` returns so a never-activated application cannot be silently dropped.
    static func mostRecentlyUsed(
        groups: [ApplicationWindowGroup],
        recency: [pid_t]
    ) -> [ApplicationWindowGroup] {
        let rank = Dictionary(uniqueKeysWithValues: recency.enumerated().map { ($0.element, $0.offset) })
        return groups.enumerated().sorted { lhs, rhs in
            switch (rank[lhs.element.processID], rank[rhs.element.processID]) {
            case let (.some(leftRank), .some(rightRank)):
                return leftRank < rightRank
            case (.some, .none):
                return true
            case (.none, .some):
                return false
            case (.none, .none):
                return lhs.offset < rhs.offset
            }
        }.map(\.element)
    }

    /// Flattens application groups into a single human-centered task-window recency order:
    ///
    /// 1. **Index 0 (Active window):** The frontmost application's currently focused visible window
    ///    (selected by topmost `zOrderRank` / `windowRecency` rather than screen X/Y coordinates, so
    ///    two side-by-side windows of the same app always put the focused one at index 0).
    /// 2. **Active & Cross-Space Open Windows (`!isMinimized`):** Ordered first by measured per-window
    ///    focus history (`windowRecency`, covering intra-app `⌘~`, clicks, and cross-Space switches),
    ///    then by true on-screen front-to-back `zOrderRank`, then inactive-Space windows by app MRU.
    /// 3. **Minimized Windows (`isMinimized`):** Kept reachable at the tail of the grid without ever
    ///    stealing prime top-row slots from active workspace windows.
    static func orderedWindows(
        groups: [ApplicationWindowGroup],
        recency: [pid_t] = [],
        windowRecency: [CGWindowID] = []
    ) -> [WindowPreviewItem] {
        let orderedGroups = mostRecentlyUsed(
            groups: groups.filter { !$0.windows.isEmpty },
            recency: recency
        )
        guard !orderedGroups.isEmpty else { return [] }

        let focusRankByWindowID = Dictionary(
            uniqueKeysWithValues: windowRecency.enumerated().map { ($0.element, $0.offset) }
        )
        let hasLiveSignals = !focusRankByWindowID.isEmpty || orderedGroups.contains { group in
            group.windows.contains { $0.zOrderRank != nil || $0.isMinimized }
        }
        guard hasLiveSignals else {
            return orderedGroups.flatMap(\.windows)
        }

        var all: [IndexedWindow] = []
        for (appRank, group) in orderedGroups.enumerated() {
            for (windowOffset, window) in group.windows.enumerated() {
                let focusRank = window.windowID.flatMap { focusRankByWindowID[$0] }
                all.append(
                    IndexedWindow(
                        item: window,
                        appRank: appRank,
                        windowOffset: windowOffset,
                        focusRank: focusRank
                    )
                )
            }
        }

        let frontCandidateIndex = pickFrontWindowIndex(in: all)
        var result: [WindowPreviewItem] = []
        if let frontCandidateIndex {
            result.append(all.remove(at: frontCandidateIndex).item)
        }

        let sortedRemaining = all.sorted { lhs, rhs in
            if lhs.item.isMinimized != rhs.item.isMinimized {
                return !lhs.item.isMinimized
            }
            if !lhs.item.isMinimized {
                switch (lhs.focusRank, rhs.focusRank) {
                case let (.some(leftFocus), .some(rightFocus)) where leftFocus != rightFocus:
                    return leftFocus < rightFocus
                case (.some, .none):
                    return true
                case (.none, .some):
                    return false
                default:
                    break
                }
                switch (lhs.item.zOrderRank, rhs.item.zOrderRank) {
                case let (.some(leftZ), .some(rightZ)) where leftZ != rightZ:
                    return leftZ < rightZ
                case (.some, .none):
                    return true
                case (.none, .some):
                    return false
                default:
                    break
                }
            } else {
                if let leftFocus = lhs.focusRank, let rightFocus = rhs.focusRank, leftFocus != rightFocus {
                    return leftFocus < rightFocus
                }
            }
            if lhs.appRank != rhs.appRank { return lhs.appRank < rhs.appRank }
            return lhs.windowOffset < rhs.windowOffset
        }

        result.append(contentsOf: sortedRemaining.map(\.item))
        return result
    }

    private struct IndexedWindow {
        var item: WindowPreviewItem
        var appRank: Int
        var windowOffset: Int
        var focusRank: Int?
    }

    private static func pickFrontWindowIndex(in all: [IndexedWindow]) -> Int? {
        let frontAppVisible = all.enumerated().filter {
            $0.element.appRank == 0 && !$0.element.item.isMinimized && $0.element.item.isOnScreen
        }
        if let best = frontAppVisible.min(by: { lhs, rhs in
            let leftZ = lhs.element.item.zOrderRank ?? .max
            let rightZ = rhs.element.item.zOrderRank ?? .max
            if leftZ != rightZ { return leftZ < rightZ }
            let leftFocus = lhs.element.focusRank ?? .max
            let rightFocus = rhs.element.focusRank ?? .max
            if leftFocus != rightFocus { return leftFocus < rightFocus }
            return lhs.element.windowOffset < rhs.element.windowOffset
        }) {
            return best.offset
        }
        return all.enumerated()
            .filter { !$0.element.item.isMinimized && ($0.element.item.zOrderRank != nil || $0.element.focusRank != nil) }
            .min { lhs, rhs in
                let leftZ = lhs.element.item.zOrderRank ?? .max
                let rightZ = rhs.element.item.zOrderRank ?? .max
                if leftZ != rightZ { return leftZ < rightZ }
                return (lhs.element.focusRank ?? .max) < (rhs.element.focusRank ?? .max)
            }?
            .offset
    }
}
