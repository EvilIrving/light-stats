//
//  TrackpadSwitcherGestureKernel.swift
//  Light Stats
//

import CoreGraphics
import Foundation

/// Normalized fingertip contact sample (`0...1`, origin at bottom-left of trackpad).
nonisolated struct TrackpadTouchSample: Equatable, Sendable {
    var id: String
    var position: CGPoint
    var isResting: Bool = false
}

/// Internal tuning constants for the 3-finger hold-and-swipe window switcher gesture.
/// Kept in code rather than exposed in Settings UI.
nonisolated struct TrackpadSwitcherConfiguration: Equatable, Sendable {
    var requiredFingers: Int = 3
    /// Stationary pause before opening the window grid.
    var holdDuration: TimeInterval = 0.35
    /// Maximum normalized per-finger drift allowed during the stationary pause (`~3.2%` pad).
    var holdRadius: CGFloat = 0.032
    /// Normalized horizontal travel per window tile step (`~4.4%` of trackpad width).
    var horizontalStep: CGFloat = 0.044
    /// Normalized vertical travel per grid row step (`~6.8%` of trackpad height).
    var verticalStep: CGFloat = 0.068

    static let `default` = TrackpadSwitcherConfiguration()
}

/// Pure, deterministic state machine for the 3-finger pause-then-swipe window switcher gesture.
///
/// Flow:
/// 1. `idle` → 3 fingers land on the trackpad (without a pre-existing single-finger physical drag):
///    records each finger's landing coordinate and returns `.scheduleHold(deadline:)`.
///    (Note: macOS Three-Finger Drag synthesizes a virtual left-mouse press *after* 3 fingers land,
///    so mouse-button state is checked only during single-finger entry, never once 3 fingers touch.)
/// 2. `holding` → if any finger travels beyond `holdRadius`, extra fingers land, or fingers lift
///    before `holdDuration` elapses, cancels the hold (latching `rejectedUntilLift` on movement so
///    pausing mid-three-finger-drag never summons the switcher).
/// 3. `holding` reaches `deadline` (via incoming hardware contact frame or backup hold timer):
///    transitions to `switching` and returns `.activate`.
/// 4. `switching` → accumulates incremental frame-to-frame centroid deltas across common finger IDs
///    (preventing jumps if one finger briefly floats), emitting `.step(horizontal:verticalRows:)`
///    with remainder preservation, and `.commit` once multi-finger contact releases (`<= 1`).
nonisolated struct TrackpadSwitcherGestureKernel: Sendable {

    enum Action: Equatable, Sendable {
        case none
        case scheduleHold(deadline: TimeInterval)
        case cancelHold
        case activate
        case step(horizontal: Int, verticalRows: Int)
        case commit
    }

    private enum Phase: Equatable, Sendable {
        case idle
        case holding(startedAt: TimeInterval, deadline: TimeInterval, anchors: [String: CGPoint])
        case rejectedUntilLift
        case switching(previous: [String: CGPoint], accumulatedX: CGFloat, accumulatedY: CGFloat)
    }

    var configuration: TrackpadSwitcherConfiguration

    private var phase: Phase = .idle

    var isSwitching: Bool {
        if case .switching = phase { return true }
        return false
    }

    var isHolding: Bool {
        if case .holding = phase { return true }
        return false
    }

    init(configuration: TrackpadSwitcherConfiguration = .default) {
        self.configuration = configuration
    }

    mutating func reset() {
        phase = .idle
    }

    /// Processes one hardware contact frame from the trackpad.
    ///
    /// - Parameter isSingleFingerButtonDown: `true` only when a physical mouse/clickpad button was
    ///   already pressed while `<= 1` finger was on the pad (an active click-drag).
    mutating func handleFrame(
        touches: [TrackpadTouchSample],
        now: TimeInterval,
        isSingleFingerButtonDown: Bool = false
    ) -> Action {
        let active = touches.filter { !$0.isResting }
        let count = active.count

        switch phase {
        case .idle:
            return handleIdle(
                active: active,
                count: count,
                now: now,
                isSingleFingerButtonDown: isSingleFingerButtonDown
            )

        case let .holding(startedAt, deadline, anchors):
            return handleHolding(
                active: active,
                count: count,
                now: now,
                startedAt: startedAt,
                deadline: deadline,
                anchors: anchors
            )

        case .rejectedUntilLift:
            if count <= 1 && !isSingleFingerButtonDown {
                phase = .idle
            }
            return .none

        case let .switching(previous, accumulatedX, accumulatedY):
            return handleSwitching(
                active: active,
                count: count,
                previous: previous,
                accumulatedX: accumulatedX,
                accumulatedY: accumulatedY
            )
        }
    }

    /// Backup timer check when a trackpad pauses frame delivery while completely motionless.
    mutating func handleHoldTimerFired(now: TimeInterval) -> Action {
        guard case let .holding(_, deadline, anchors) = phase, now + 0.002 >= deadline else {
            return .none
        }
        phase = .switching(previous: anchors, accumulatedX: 0, accumulatedY: 0)
        return .activate
    }

    // MARK: - Phase Transitions

    private mutating func handleIdle(
        active: [TrackpadTouchSample],
        count: Int,
        now: TimeInterval,
        isSingleFingerButtonDown: Bool
    ) -> Action {
        if isSingleFingerButtonDown {
            if count >= 1 { phase = .rejectedUntilLift }
            return .none
        }
        let required = configuration.requiredFingers
        if count > required {
            phase = .rejectedUntilLift
            return .none
        }
        guard count == required else { return .none }
        let anchors = Dictionary(uniqueKeysWithValues: active.map { ($0.id, $0.position) })
        let deadline = now + configuration.holdDuration
        phase = .holding(startedAt: now, deadline: deadline, anchors: anchors)
        return .scheduleHold(deadline: deadline)
    }

    private mutating func handleHolding(
        active: [TrackpadTouchSample],
        count: Int,
        now: TimeInterval,
        startedAt: TimeInterval,
        deadline: TimeInterval,
        anchors: [String: CGPoint]
    ) -> Action {
        let required = configuration.requiredFingers
        if count > required {
            phase = .rejectedUntilLift
            return .cancelHold
        }
        if count < required {
            phase = count <= 1 ? .idle : .rejectedUntilLift
            return .cancelHold
        }

        var updatedAnchors = anchors
        for sample in active {
            guard let origin = anchors[sample.id] else {
                if now - startedAt <= 0.09 {
                    updatedAnchors[sample.id] = sample.position
                    continue
                }
                phase = .rejectedUntilLift
                return .cancelHold
            }
            let distance = hypot(sample.position.x - origin.x, sample.position.y - origin.y)
            if distance > configuration.holdRadius {
                phase = .rejectedUntilLift
                return .cancelHold
            }
        }
        let currentIDs = Set(active.map(\.id))
        updatedAnchors = updatedAnchors.filter { currentIDs.contains($0.key) }

        if now >= deadline {
            let currentPositions = Dictionary(uniqueKeysWithValues: active.map { ($0.id, $0.position) })
            phase = .switching(previous: currentPositions, accumulatedX: 0, accumulatedY: 0)
            return .activate
        }
        phase = .holding(startedAt: startedAt, deadline: deadline, anchors: updatedAnchors)
        return .none
    }

    private mutating func handleSwitching(
        active: [TrackpadTouchSample],
        count: Int,
        previous: [String: CGPoint],
        accumulatedX: CGFloat,
        accumulatedY: CGFloat
    ) -> Action {
        if count <= 1 {
            phase = .idle
            return .commit
        }

        var deltaXSum: CGFloat = 0
        var deltaYSum: CGFloat = 0
        var commonCount: CGFloat = 0
        for sample in active {
            if let last = previous[sample.id] {
                deltaXSum += sample.position.x - last.x
                deltaYSum += sample.position.y - last.y
                commonCount += 1
            }
        }

        let currentPositions = Dictionary(uniqueKeysWithValues: active.map { ($0.id, $0.position) })
        guard commonCount > 0 else {
            phase = .switching(previous: currentPositions, accumulatedX: accumulatedX, accumulatedY: accumulatedY)
            return .none
        }

        var nextX = accumulatedX + deltaXSum / commonCount
        var nextY = accumulatedY + deltaYSum / commonCount
        let hStep = configuration.horizontalStep
        let vStep = configuration.verticalStep

        var horizontalSteps = 0
        var verticalRows = 0

        if abs(nextX) >= hStep && abs(nextX) >= abs(nextY) * 0.85 {
            horizontalSteps = Int((nextX / hStep).rounded(.towardZero))
            nextX -= CGFloat(horizontalSteps) * hStep
            nextY = 0
        } else if abs(nextY) >= vStep && abs(nextY) > abs(nextX) * 1.25 {
            let rawSteps = Int((nextY / vStep).rounded(.towardZero))
            // Trackpad Y grows upward: pushing fingers up moves to the upper row (-1).
            verticalRows = -rawSteps
            nextY -= CGFloat(rawSteps) * vStep
            nextX = 0
        }

        phase = .switching(previous: currentPositions, accumulatedX: nextX, accumulatedY: nextY)
        if horizontalSteps != 0 || verticalRows != 0 {
            return .step(horizontal: horizontalSteps, verticalRows: verticalRows)
        }
        return .none
    }
}
