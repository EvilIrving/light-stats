//
//  AppSwitcherGridLayout.swift
//  Light Stats
//

import CoreGraphics

/// Sizing and centered-row geometry for the full-window grid switcher.
nonisolated enum AppSwitcherGridLayout {

    static let spacing: CGFloat = 14
    static let padding: CGFloat = 18
    static let headerHeight: CGFloat = 28
    static let thumbnailInset: CGFloat = 6
    static let maximumColumns = 5
    static let preferredColumns = 4
    static let preferredTileWidth: CGFloat = 256
    /// Floor below which window titles and thumbnails lose legibility; past this the grid scrolls.
    static let minimumTileWidth: CGFloat = 136
    static let tileAspect: CGFloat = 0.60
    static let screenMargin: CGFloat = 32
    private static let maximumScreenFraction: CGFloat = 0.9

    struct Metrics: Hashable {
        var columns: Int
        var tileSize: CGSize
        var panelSize: CGSize
        /// Uncapped grid height before clamping to `maximumScreenFraction`.
        var contentHeight: CGFloat

        var contentWidth: CGFloat {
            max(panelSize.width - AppSwitcherGridLayout.padding * 2, 1)
        }

        /// True only when rows exceed the screen cap and vertical scrolling is required.
        var isScrollable: Bool { contentHeight > panelSize.height + 0.5 }
    }

    static func metrics(windowCount: Int, available: CGSize) -> Metrics {
        let count = max(windowCount, 1)
        let maxWidth = max(available.width * maximumScreenFraction, 1)
        let maxHeight = max(available.height * maximumScreenFraction, 1)
        let columnsByWidth = max(
            Int((maxWidth - padding * 2 + spacing) / (minimumTileWidth + spacing)),
            1
        )
        let columnLimit = min(count, min(maximumColumns, columnsByWidth))

        var columns = min(count, min(preferredColumns, columnLimit))
        while columns < columnLimit,
              panelHeight(count: count, columns: columns, tileHeight: preferredTileHeight) > maxHeight {
            columns += 1
        }

        let rowCount = rows(count: count, columns: columns)
        let heightBudget = (maxHeight - padding * 2 - CGFloat(rowCount - 1) * spacing) / CGFloat(rowCount)
        let minimumHeight = minimumTileWidth * tileAspect + headerHeight
        let heightLimit = max(minimumHeight, min(preferredTileHeight, heightBudget))

        let widthBudget = (maxWidth - padding * 2 - CGFloat(columns - 1) * spacing) / CGFloat(columns)
        let widthFromHeight = (heightLimit - headerHeight) / tileAspect
        let tileWidth = max(min(preferredTileWidth, widthFromHeight, widthBudget), 0)
        let tileHeight = tileWidth * tileAspect + headerHeight

        let contentHeight = panelHeight(count: count, columns: columns, tileHeight: tileHeight)
        let contentWidth = CGFloat(columns) * tileWidth + CGFloat(columns - 1) * spacing + padding * 2

        return Metrics(
            columns: columns,
            tileSize: CGSize(width: tileWidth, height: tileHeight),
            panelSize: CGSize(width: min(contentWidth, maxWidth), height: min(contentHeight, maxHeight)),
            contentHeight: contentHeight
        )
    }

    /// Splits `0..<windowCount` into row index ranges so incomplete trailing rows render centered.
    static func rowRanges(windowCount: Int, columns: Int) -> [Range<Int>] {
        let cols = max(columns, 1)
        guard windowCount > 0 else { return [] }
        var ranges: [Range<Int>] = []
        var start = 0
        while start < windowCount {
            let end = min(start + cols, windowCount)
            ranges.append(start..<end)
            start = end
        }
        return ranges
    }

    /// Places the switcher centered horizontally and slightly above vertical center within `available`.
    static func panelFrame(size: CGSize, available: CGRect) -> CGRect {
        let x = available.midX - size.width / 2
        let centred = available.minY + (available.height - size.height) / 2
        let y = centred + available.height * 0.05
        return CGRect(
            x: min(max(x, available.minX), max(available.maxX - size.width, available.minX)),
            y: min(max(y, available.minY), max(available.maxY - size.height, available.minY)),
            width: size.width,
            height: size.height
        )
    }

    private static var preferredTileHeight: CGFloat {
        preferredTileWidth * tileAspect + headerHeight
    }

    private static func rows(count: Int, columns: Int) -> Int {
        Int((Double(count) / Double(columns)).rounded(.up))
    }

    private static func panelHeight(count: Int, columns: Int, tileHeight: CGFloat) -> CGFloat {
        let rowCount = rows(count: count, columns: columns)
        return CGFloat(rowCount) * tileHeight + CGFloat(rowCount - 1) * spacing + padding * 2
    }
}
