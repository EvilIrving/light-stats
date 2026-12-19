//
//  AppSwitcherPanelState.swift
//  Light Stats
//

import CoreGraphics
import Observation

/// Observable presentation model bound once to the switcher's `NSHostingView`, so stepping the
/// selection across tiles only redraws the old and new highlight borders instead of rebuilding the
/// hosting view tree on every gesture delta.
@MainActor
@Observable
final class AppSwitcherPanelState {
    var windows: [WindowPreviewItem] = []
    var selectedIndex: Int = 0
    var metrics = AppSwitcherGridLayout.metrics(windowCount: 1, available: CGSize(width: 1_440, height: 900))
    var thumbnailService: WindowThumbnailService?
}
