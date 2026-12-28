//
//  PermissionGuideGeometry.swift
//  Light Stats
//

import CoreGraphics
import Foundation

/// Pure geometry and sampling for the permission guide card.
///
/// Motion uses one unified clock based on the closed-form critically damped step response
/// (`settleCrit(t, λ) = 1 - e^(-λt) * (1 + λt)`), normalized to land cleanly on `1.0` with zero
/// overshoot so position, size, and corner radius always agree.
///
/// Every rectangle here is in **Cocoa screen points** (origin bottom-left, `y` up).
nonisolated enum PermissionGuideGeometry {

    // MARK: - Sampling

    /// One frame of the flight.
    struct Sample: Equatable, Sendable {
        var frame: CGRect
        var cornerRadius: CGFloat
        /// Grounded at `restingShadowOpacity` at both ends, lifting gently mid-flight.
        var shadowOpacity: Double
        /// Keeps text and glyphs hidden while the card is still button-sized so nothing clips.
        var contentOpacity: Double
    }

    /// Critical damping decay constant (at `t = 1`, reaches 98.5% before normalization to `1.0`).
    static let criticalDecay: Double = 6.2

    static func sample(_ flight: PermissionGuideFlight, atProgress progress: Double) -> Sample {
        let t = min(max(progress, 0), 1)
        let settle = criticalSpringEnvelope(t)
        let width = flight.startFrame.width + (flight.endFrame.width - flight.startFrame.width) * settle
        let height = flight.startFrame.height + (flight.endFrame.height - flight.startFrame.height) * settle
        let centre = point(
            from: flight.startFrame,
            to: flight.endFrame,
            control: controlPoint(for: flight),
            at: settle
        )
        let radius = PermissionGuideFlight.startCornerRadius
            + (PermissionGuideFlight.endCornerRadius - PermissionGuideFlight.startCornerRadius) * settle
        let lift = 4 * t * (1 - t)
        let resting = PermissionGuideFlight.restingShadowOpacity
        let shadow = resting + (1 - resting) * lift
        let changesSize = abs(flight.endFrame.width - flight.startFrame.width) > 1
        let contentOpacity: Double
        if !changesSize {
            contentOpacity = 1
        } else if flight.endFrame.width > flight.startFrame.width {
            contentOpacity = smoothRamp(t, from: 0.32, to: 0.85)
        } else {
            contentOpacity = 1 - smoothRamp(t, from: 0.0, to: 0.35)
        }

        return Sample(
            frame: CGRect(
                x: centre.x - width / 2,
                y: centre.y - height / 2,
                width: width,
                height: height
            ),
            cornerRadius: radius,
            shadowOpacity: shadow,
            contentOpacity: contentOpacity
        )
    }

    /// The Bézier control point: modestly above the higher of the two endpoints.
    static func controlPoint(for flight: PermissionGuideFlight) -> CGPoint {
        CGPoint(
            x: (flight.startFrame.midX + flight.endFrame.midX) / 2,
            y: max(flight.startFrame.maxY, flight.endFrame.maxY) + flight.apexHeight
        )
    }

    /// Position at `t` on the quadratic Bézier through `control`.
    static func point(from start: CGRect, to end: CGRect, control: CGPoint, at t: Double) -> CGPoint {
        let origin = CGPoint(x: start.midX, y: start.midY)
        let target = CGPoint(x: end.midX, y: end.midY)
        let inverse = 1 - t
        let startWeight = inverse * inverse
        let controlWeight = 2 * inverse * t
        let endWeight = t * t
        return CGPoint(
            x: startWeight * origin.x + controlWeight * control.x + endWeight * target.x,
            y: startWeight * origin.y + controlWeight * control.y + endWeight * target.y
        )
    }

    /// Normalized closed-form critically damped step response (`ζ = 1.0`, zero overshoot).
    ///
    /// Starts at `0`, departs confidently, decelerates monotonically without bouncing, and lands
    /// cleanly on `1.0` (matching GestureGuide's `settleCrit` + rest-snap rule).
    static func criticalSpringEnvelope(_ t: Double) -> Double {
        let clamped = min(max(t, 0), 1)
        return rawCriticalSpring(clamped) / rawCriticalSpring(1)
    }

    private static func rawCriticalSpring(_ t: Double) -> Double {
        let decay = criticalDecay * t
        return 1 - exp(-decay) * (1 + decay)
    }

    /// Smooth Hermite ramp from `0` at `start` to `1` at `end`.
    static func smoothRamp(_ t: Double, from start: Double, to end: Double) -> Double {
        guard end > start else { return t >= end ? 1 : 0 }
        let x = min(max((t - start) / (end - start), 0), 1)
        return x * x * (3 - 2 * x)
    }

    // MARK: - Docking

    /// The slot the card rests in, and which way the list lies from it.
    struct Dock: Equatable, Sendable {
        var frame: CGRect
        var side: PermissionGuideDockSide
    }

    static let dockInset: CGFloat = 16
    static let screenEdge: CGFloat = 8

    static func dock(cardSize: CGSize, beside settingsFrame: CGRect, visibleFrame: CGRect) -> Dock {
        let bounds = visibleFrame.insetBy(dx: screenEdge, dy: screenEdge)

        for side in PermissionGuideDockSide.allCases {
            let frame = unclampedFrame(side: side, cardSize: cardSize, beside: settingsFrame)
            guard bounds.contains(frame), !frame.intersects(settingsFrame) else { continue }
            return Dock(frame: frame, side: side)
        }

        let below = PermissionGuideDockSide.below
        return Dock(
            frame: clampedFrame(unclampedFrame(side: below, cardSize: cardSize, beside: settingsFrame),
                                into: visibleFrame),
            side: below
        )
    }

    private static func unclampedFrame(side: PermissionGuideDockSide,
                                       cardSize: CGSize,
                                       beside settingsFrame: CGRect) -> CGRect {
        switch side {
        case .below:
            return CGRect(
                x: settingsFrame.maxX - cardSize.width - dockInset,
                y: settingsFrame.minY - cardSize.height - dockInset,
                width: cardSize.width,
                height: cardSize.height
            )
        case .above:
            return CGRect(
                x: settingsFrame.maxX - cardSize.width - dockInset,
                y: settingsFrame.maxY + dockInset,
                width: cardSize.width,
                height: cardSize.height
            )
        case .left:
            return CGRect(
                x: settingsFrame.minX - cardSize.width - dockInset,
                y: settingsFrame.maxY - cardSize.height - dockInset,
                width: cardSize.width,
                height: cardSize.height
            )
        case .right:
            return CGRect(
                x: settingsFrame.maxX + dockInset,
                y: settingsFrame.maxY - cardSize.height - dockInset,
                width: cardSize.width,
                height: cardSize.height
            )
        }
    }

    private static func clampedFrame(_ frame: CGRect, into visibleFrame: CGRect) -> CGRect {
        CGRect(
            x: clamp(frame.origin.x, visibleFrame.minX + screenEdge,
                     visibleFrame.maxX - frame.width - screenEdge),
            y: clamp(frame.origin.y, visibleFrame.minY + screenEdge,
                     visibleFrame.maxY - frame.height - screenEdge),
            width: frame.width,
            height: frame.height
        )
    }

    private static func clamp(_ value: CGFloat, _ lowest: CGFloat, _ highest: CGFloat) -> CGFloat {
        guard highest > lowest else { return lowest }
        return min(max(value, lowest), highest)
    }
}
