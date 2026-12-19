//
//  DockPreviewLayout.swift
//  Light Stats
//

import CoreGraphics

/// Sizing for the Dock hover preview.
nonisolated enum DockPreviewLayout {

    static let preferredCardWidth: CGFloat = 190
    static let minimumCardWidth: CGFloat = 108
    static let cardSpacing: CGFloat = 10
    static let panelPadding: CGFloat = 12
    static let headerHeight: CGFloat = 30
    static let cardTitleHeight: CGFloat = 30
    static let maximumPanelWidth: CGFloat = 900

    struct Metrics: Hashable {
        var panelSize: CGSize
        var cardSize: CGSize
        var visibleWindowCount: Int
        var overflowCount: Int
    }

    static func metrics(windowCount: Int, available: CGSize) -> Metrics {
        let count = max(windowCount, 1)
        let usableWidth = max(min(available.width, maximumPanelWidth) - panelPadding * 2, minimumCardWidth)
        let gaps = cardSpacing * CGFloat(max(count - 1, 0))
        let idealWidth = (usableWidth - gaps) / CGFloat(count)
        let cardWidth = min(max(idealWidth, minimumCardWidth), preferredCardWidth)
        let perCard = cardWidth + cardSpacing
        let fits = max(Int((usableWidth + cardSpacing) / perCard), 1)
        let visible = min(count, fits)

        let cardHeight = cardWidth * 0.62 + cardTitleHeight
        let contentWidth = CGFloat(visible) * cardWidth + cardSpacing * CGFloat(max(visible - 1, 0))
        let height = panelPadding * 2 + headerHeight + cardHeight

        return Metrics(
            panelSize: CGSize(width: contentWidth + panelPadding * 2, height: height),
            cardSize: CGSize(width: cardWidth, height: cardHeight),
            visibleWindowCount: visible,
            overflowCount: count - visible
        )
    }
}
