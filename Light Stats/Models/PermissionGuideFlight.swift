//
//  PermissionGuideFlight.swift
//  Light Stats
//

import CoreGraphics

/// The guide card's path from where the user clicked to the slot it docks into beside the System
/// Settings window: two rectangles, a duration, and a restrained lift between them.
///
/// Timing and shape follow GestureGuide's high-clarity rules: short crisp duration, minimal arc
/// lift so the card conveys origin without crossing over System Settings content, and a unified
/// critically damped settle curve sampled in `PermissionGuideGeometry`.
///
/// **Coordinates are Cocoa screen points** (origin bottom-left, `y` up).
nonisolated struct PermissionGuideFlight: Sendable, Equatable {

    /// 460 ms out, 300 ms back. Short enough to orient the eye without competing with System Settings.
    static let outwardDuration: TimeInterval = 0.46
    static let reverseDuration: TimeInterval = 0.30
    /// Under Reduce Motion: quick, quiet transition with minimal displacement.
    static let reducedDuration: TimeInterval = 0.12

    /// Corner radius progression from compact button anchor to docked guide card.
    static let startCornerRadius: CGFloat = 12
    static let endCornerRadius: CGFloat = 20

    /// Restrained lift above the higher endpoint (down from a dizzy 160 pt throw). Keeps spatial
    /// continuity clear without throwing the card across the list it points to.
    static let apexHeight: CGFloat = 48

    /// Grounded shadow opacity at rest so the card never flickers from flat to floating.
    static let restingShadowOpacity: Double = 0.35

    var startFrame: CGRect
    var endFrame: CGRect
    var duration: TimeInterval
    var apexHeight: CGFloat

    init(
        startFrame: CGRect,
        endFrame: CGRect,
        duration: TimeInterval = PermissionGuideFlight.outwardDuration,
        apexHeight: CGFloat = PermissionGuideFlight.apexHeight
    ) {
        self.startFrame = startFrame
        self.endFrame = endFrame
        self.duration = duration
        self.apexHeight = apexHeight
    }

    /// The same path run backwards, from wherever the card currently rests.
    func reversed(duration: TimeInterval = PermissionGuideFlight.reverseDuration) -> PermissionGuideFlight {
        PermissionGuideFlight(
            startFrame: endFrame,
            endFrame: startFrame,
            duration: duration,
            apexHeight: apexHeight
        )
    }
}
