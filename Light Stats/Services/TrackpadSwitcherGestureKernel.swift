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

/// Internal tuning constants for the 3-finger hold-and-hover window switcher gesture.
/// Kept in code rather than exposed in Settings UI.
nonisolated struct TrackpadSwitcherConfiguration: Equatable, Sendable {
    var requiredFingers: Int = 3
    /// Stationary pause before opening the window grid.
    var holdDuration: TimeInterval = 0.35
    /// Maximum normalized per-finger drift allowed during the stationary pause (`~3.2%` pad).
    var holdRadius: CGFloat = 0.032
    /// Minimum normalized pointer movement required to emit a `.pointer` update.
    var pointerEpsilon: CGFloat = 0.001

    static let `default` = TrackpadSwitcherConfiguration()
}

/// Pure, deterministic state machine for the 3-finger pause-then-hover window switcher gesture.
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
///    transitions to `switching`, initializing the normalized pointer at the contact centroid, and
///    returns `.activate`.
/// 4. `switching` → applies incremental frame-to-frame centroid deltas across common finger IDs
///    (preventing phantom jumps if one finger briefly floats), emitting `.pointer(normalized:)`
///    clamped to `0...1`, and `.commit` once multi-finger contact releases (`<= 1`).
nonisolated struct TrackpadSwitcherGestureKernel: Sendable {

    enum Action: Equatable, Sendable {
        case none
        case scheduleHold(deadline: TimeInterval)
        case cancelHold
        case activate
        case pointer(normalized: CGPoint)
        case commit
    }

    private enum Phase: Equatable, Sendable {
        case idle
        case holding(startedAt: TimeInterval, deadline: TimeInterval, anchors: [String: CGPoint])
        case rejectedUntilLift
        case switching(previous: [String: CGPoint], pointer: CGPoint)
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

    var activePointer: CGPoint? {
        if case .switching(_, let pointer) = phase { return pointer }
        return nil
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

        case let .switching(previous, pointer):
            return handleSwitching(
                active: active,
                count: count,
                previous: previous,
                pointer: pointer
            )
        }
    }

    /// Backup timer check when a trackpad pauses frame delivery while completely motionless.
    mutating func handleHoldTimerFired(now: TimeInterval) -> Action {
        guard case let .holding(_, deadline, anchors) = phase, now + 0.002 >= deadline else {
            return .none
        }
        phase = .switching(previous: anchors, pointer: Self.centroid(of: anchors))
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
            phase = .switching(previous: currentPositions, pointer: Self.centroid(of: currentPositions))
            return .activate
        }
        phase = .holding(startedAt: startedAt, deadline: deadline, anchors: updatedAnchors)
        return .none
    }

    private mutating func handleSwitching(
        active: [TrackpadTouchSample],
        count: Int,
        previous: [String: CGPoint],
        pointer: CGPoint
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
            phase = .switching(previous: currentPositions, pointer: pointer)
            return .none
        }

        let nextPointer = CGPoint(
            x: min(max(pointer.x + deltaXSum / commonCount, 0), 1),
            y: min(max(pointer.y + deltaYSum / commonCount, 0), 1)
        )
        phase = .switching(previous: currentPositions, pointer: nextPointer)
        let moved = hypot(nextPointer.x - pointer.x, nextPointer.y - pointer.y)
        if moved >= configuration.pointerEpsilon {
            return .pointer(normalized: nextPointer)
        }
        return .none
    }

    private static func centroid(of positions: [String: CGPoint]) -> CGPoint {
        guard !positions.isEmpty else { return CGPoint(x: 0.5, y: 0.5) }
        var sumX: CGFloat = 0
        var sumY: CGFloat = 0
        for point in positions.values {
            sumX += point.x
            sumY += point.y
        }
        let count = CGFloat(positions.count)
        return CGPoint(
            x: min(max(sumX / count, 0), 1),
            y: min(max(sumY / count, 0), 1)
        )
    }
}
