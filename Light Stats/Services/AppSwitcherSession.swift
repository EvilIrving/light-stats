//
//  AppSwitcherSession.swift
//  Light Stats
//

import CoreGraphics
import Foundation

/// Selection state for the full-window grid switcher.
///
/// Pure and time-free: initial selection, horizontal stepping (wrapping for keyboard `⌘Tab`,
/// bounded for trackpad swipes), visual-column-aligned vertical row jumping across centered rows,
/// pointer selection, commit, and cancel are all decided here and covered by unit tests.
nonisolated struct AppSwitcherSession {

    /// Every candidate window in cross-application recency order.
    private(set) var windows: [WindowPreviewItem]
    /// Index of the highlighted window in `windows`.
    private(set) var selectedIndex: Int = 0

    var isShowing: Bool { !windows.isEmpty }

    init(
        windows: [WindowPreviewItem],
        backwards: Bool = false,
        startsAtCurrentWindow: Bool = false
    ) {
        self.windows = windows
        selectInitialWindow(backwards: backwards, startsAtCurrentWindow: startsAtCurrentWindow)
    }

    init(
        groups: [ApplicationWindowGroup],
        recency: [pid_t] = [],
        windowRecency: [CGWindowID] = [],
        backwards: Bool = false,
        startsAtCurrentWindow: Bool = false
    ) {
        self.init(
            windows: ApplicationOrdering.orderedWindows(
                groups: groups,
                recency: recency,
                windowRecency: windowRecency
            ),
            backwards: backwards,
            startsAtCurrentWindow: startsAtCurrentWindow
        )
    }

    mutating func selectInitialWindow(backwards: Bool, startsAtCurrentWindow: Bool = false) {
        guard !windows.isEmpty else {
            selectedIndex = 0
            return
        }
        if startsAtCurrentWindow {
            selectedIndex = 0
            return
        }
        selectedIndex = backwards
            ? windows.count - 1
            : min(1, windows.count - 1)
    }

    var selectedWindow: WindowPreviewItem? {
        windows.indices.contains(selectedIndex) ? windows[selectedIndex] : nil
    }

    /// Steps left or right through the window list.
    ///
    /// - Parameters:
    ///   - offset: Positive moves right/forward; negative moves left/backward.
    ///   - wraps: Keyboard `⌘Tab` wraps at the ends; continuous trackpad swipes stop cleanly at the
    ///     first and last window so a fast swipe cannot overshoot back to the beginning.
    /// - Returns: `true` if `selectedIndex` changed.
    @discardableResult
    mutating func advance(by offset: Int, wraps: Bool = true) -> Bool {
        guard windows.count > 1, offset != 0 else { return false }
        let previous = selectedIndex
        if wraps {
            selectedIndex = wrapped(selectedIndex + offset, count: windows.count)
        } else {
            selectedIndex = min(max(selectedIndex + offset, 0), windows.count - 1)
        }
        return selectedIndex != previous
    }

    /// Moves up or down across rows in a centered `columns`-wide grid, landing on the tile visually
    /// aligned with the current tile's horizontal center.
    ///
    /// - Parameters:
    ///   - rowOffset: `-1` moves up a row; `+1` moves down a row.
    ///   - columns: Column count of the rendered grid.
    ///   - wraps: Whether moving past the top or bottom row wraps around.
    /// - Returns: `true` if `selectedIndex` changed.
    @discardableResult
    mutating func moveRow(by rowOffset: Int, columns: Int, wraps: Bool = false) -> Bool {
        let cols = max(columns, 1)
        let total = windows.count
        guard total > cols, rowOffset != 0 else { return false }

        let rowCount = (total + cols - 1) / cols
        let currentRow = selectedIndex / cols
        let currentCol = selectedIndex % cols
        let currentRowWidth = itemsInRow(currentRow, total: total, columns: cols)
        let currentCenterX = CGFloat(currentCol) + CGFloat(cols - currentRowWidth) * 0.5

        let targetRow: Int
        if wraps {
            targetRow = wrapped(currentRow + rowOffset, count: rowCount)
        } else {
            targetRow = min(max(currentRow + rowOffset, 0), rowCount - 1)
        }
        guard targetRow != currentRow else { return false }

        let targetRowStart = targetRow * cols
        let targetRowWidth = itemsInRow(targetRow, total: total, columns: cols)
        var bestCol = 0
        var bestDistance = CGFloat.greatestFiniteMagnitude
        for candidateCol in 0..<targetRowWidth {
            let candidateCenterX = CGFloat(candidateCol) + CGFloat(cols - targetRowWidth) * 0.5
            let distance = abs(candidateCenterX - currentCenterX)
            if distance < bestDistance - 0.001 {
                bestDistance = distance
                bestCol = candidateCol
            }
        }

        let nextIndex = min(targetRowStart + bestCol, total - 1)
        guard nextIndex != selectedIndex else { return false }
        selectedIndex = nextIndex
        return true
    }

    @discardableResult
    mutating func selectWindow(at index: Int) -> Bool {
        guard windows.indices.contains(index), index != selectedIndex else { return false }
        selectedIndex = index
        return true
    }

    /// Commits the highlighted window and ends the session.
    mutating func commit() -> WindowPreviewItem? {
        let window = selectedWindow
        windows = []
        selectedIndex = 0
        return window
    }

    /// Abandons the session without switching windows.
    mutating func cancel() {
        windows = []
        selectedIndex = 0
    }

    private func itemsInRow(_ row: Int, total: Int, columns: Int) -> Int {
        let start = row * columns
        guard start < total else { return 0 }
        return min(columns, total - start)
    }

    private func wrapped(_ value: Int, count: Int) -> Int {
        guard count > 0 else { return 0 }
        return ((value % count) + count) % count
    }
}
