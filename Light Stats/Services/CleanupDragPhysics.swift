//
//  CleanupDragPhysics.swift
//  Light Stats
//
//  Fixed-timestep spring physics, signed rubber-band mapping, and 100ms pointer velocity
//  tracking for Cleanup drag-to-pin interactions (parameters aligned with gesture-guide).
//

import CoreGraphics
import Foundation

nonisolated enum CleanupDragPhysics {

    enum Constants {
        /// 4ms fixed physics substep (MS_PER_STEP = 4).
        static let stepDuration: TimeInterval = 0.004
        /// Upper bound on substeps per frame to prevent spiral-of-death after stalls.
        static let maxStepsPerFrame: Int = 500
        /// Pointer travel before drag starts (GESTURE.TOUCH_SLOP = 10).
        static let touchSlop: CGFloat = 10
        /// Window used to sample release velocity (VELOCITY_WINDOW_MS = 100).
        static let velocityWindow: TimeInterval = 0.100
        /// Ring buffer size for pointer history.
        static let pointerBufferCapacity: Int = 20
        /// Spring convergence threshold (|v| < 0.01 && |dest - pos| < 0.01).
        static let restThreshold: Double = 0.01
        /// Standard iOS/gesture-guide rubber-band coefficient.
        static let rubberCoefficient: Double = 0.55
        /// Horizontal asymptotic range while dragging vertically in the app list.
        static let horizontalRubberRange: CGFloat = 24
        /// Clamp release velocity per axis so fast flings stay inside the 360pt popover.
        static let maxReleaseVelocity: CGFloat = 1_800
        /// Subtle scale lift while holding a 328pt-wide row.
        static let liftedScale: Double = 1.03
        /// Gentle tuck when the dragged row enters the drop target.
        static let hoverDropScale: Double = 0.97
        /// Pinned header scale pulse when targeted.
        static let dropTargetActiveScale: Double = 1.02
        /// Lifted row opacity so the target remains readable underneath.
        static let liftedOpacity: Double = 0.90
        /// Forgiving hit-zone expansion around the pinned drop header.
        static let dropZoneHitExpansion = CGSize(width: 8, height: 10)
    }

    struct SpringPreset: Equatable, Sendable {
        let stiffness: Double
        let damping: Double

        /// SPRING.DEFAULT (k=290, b=24): crisp underdamped settle for x/y motion.
        static let defaultPosition = SpringPreset(stiffness: 290, damping: 24)
        /// drag-direct scaleSpring (k=400, b=22): lively lift and drop scale feedback.
        static let liftScale = SpringPreset(stiffness: 400, damping: 22)
        /// SPRING.STIFF (k=400, b=28): responsive drop-target highlight/scale.
        static let dropTarget = SpringPreset(stiffness: 400, damping: 28)
        /// SPRING.GENTLE (k=170, b=26): smooth opacity and shadow transitions.
        static let gentle = SpringPreset(stiffness: 170, damping: 26)
    }

    struct Spring: Equatable, Sendable {
        var position: Double
        var destination: Double
        var velocity: Double
        let stiffness: Double
        let damping: Double

        init(position: Double, velocity: Double = 0, preset: SpringPreset = .defaultPosition) {
            self.position = position
            self.destination = position
            self.velocity = velocity
            self.stiffness = preset.stiffness
            self.damping = preset.damping
        }

        mutating func step(dt: Double = Constants.stepDuration) {
            let forceSpring = -stiffness * (position - destination)
            let forceDamper = -damping * velocity
            let acceleration = forceSpring + forceDamper
            velocity += acceleration * dt
            position += velocity * dt
        }

        var isAtRest: Bool {
            abs(velocity) < Constants.restThreshold
                && abs(destination - position) < Constants.restThreshold
        }

        mutating func snapToDestination() {
            position = destination
            velocity = 0
        }

        mutating func setImmediate(_ value: Double) {
            position = value
            destination = value
            velocity = 0
        }
    }

    struct SpringClock: Equatable, Sendable {
        var animatedUntilTime: TimeInterval?

        mutating func stepCount(
            at now: TimeInterval,
            stepDuration: TimeInterval = Constants.stepDuration
        ) -> Int {
            let base = animatedUntilTime ?? now
            let rawSteps = Int(floor((now - base) / stepDuration))
            let clamped = min(max(rawSteps, 0), Constants.maxStepsPerFrame)
            animatedUntilTime = base + Double(clamped) * stepDuration
            return clamped
        }

        mutating func reset() {
            animatedUntilTime = nil
        }
    }

    struct PointerSample: Equatable, Sendable {
        let point: CGPoint
        let timestamp: TimeInterval
    }

    struct PointerTracker: Equatable, Sendable {
        private(set) var samples: [PointerSample] = []

        mutating func push(_ point: CGPoint, at timestamp: TimeInterval) {
            samples.append(PointerSample(point: point, timestamp: timestamp))
            if samples.count > Constants.pointerBufferCapacity {
                samples.removeFirst(samples.count - Constants.pointerBufferCapacity)
            }
        }

        mutating func reset() {
            samples.removeAll(keepingCapacity: true)
        }

        /// Computes release velocity (pt/s) over the trailing 100ms window, clamped per axis.
        func velocity(at now: TimeInterval? = nil) -> CGVector {
            guard samples.count >= 2, let newest = samples.last else { return .zero }
            let referenceTime = now ?? newest.timestamp
            var index = samples.count - 1
            while index > 0 && (referenceTime - samples[index].timestamp) <= Constants.velocityWindow {
                index -= 1
            }
            let oldest = samples[index]
            let dt = newest.timestamp - oldest.timestamp
            guard dt >= 0.001 else { return .zero }
            let rawX = (newest.point.x - oldest.point.x) / CGFloat(dt)
            let rawY = (newest.point.y - oldest.point.y) / CGFloat(dt)
            let limit = Constants.maxReleaseVelocity
            return CGVector(
                dx: min(max(rawX, -limit), limit),
                dy: min(max(rawY, -limit), limit)
            )
        }
    }

    /// Signed rubber-band mapping: `sign(d) * (|d| * 0.55 * R) / (R + 0.55 * |d|)`.
    static func rubberBand(_ distance: CGFloat, range: CGFloat = Constants.horizontalRubberRange) -> CGFloat {
        let absDist = abs(Double(distance))
        let r = Double(range)
        guard absDist > 0, r > 0 else { return 0 }
        let coeff = Constants.rubberCoefficient
        let mapped = (absDist * coeff * r) / (r + coeff * absDist)
        return distance < 0 ? -CGFloat(mapped) : CGFloat(mapped)
    }

    /// Advances a collection of springs using fixed 4ms substeps; returns true if any spring is still moving.
    static func stepSprings(
        _ springs: inout [Spring],
        at now: TimeInterval,
        clock: inout SpringClock,
        reduceMotion: Bool
    ) -> Bool {
        if reduceMotion {
            for index in springs.indices {
                springs[index].snapToDestination()
            }
            clock.reset()
            return false
        }

        let steps = clock.stepCount(at: now)
        if steps > 0 {
            for _ in 0..<steps {
                for index in springs.indices {
                    springs[index].step()
                }
            }
        }

        var stillAnimating = false
        for index in springs.indices {
            if springs[index].isAtRest {
                springs[index].snapToDestination()
            } else {
                stillAnimating = true
            }
        }

        if !stillAnimating {
            clock.reset()
        }
        return stillAnimating
    }

    /// Forgiving drop-zone check: true when either the pointer or the dragged row's center
    /// lands inside the expanded pinned header rect.
    static func isTargetingPinZone(
        pointer: CGPoint,
        rowCenter: CGPoint,
        pinnedHeaderFrame: CGRect
    ) -> Bool {
        guard !pinnedHeaderFrame.isEmpty else { return false }
        let hitRect = pinnedHeaderFrame.insetBy(
            dx: -Constants.dropZoneHitExpansion.width,
            dy: -Constants.dropZoneHitExpansion.height
        )
        return hitRect.contains(pointer) || hitRect.contains(rowCenter)
    }

    /// Unpin drop check: true when a pinned row is dragged clearly below the pinned section.
    static func isTargetingUnpinZone(
        pointer: CGPoint,
        rowCenter: CGPoint,
        pinnedSectionFrame: CGRect
    ) -> Bool {
        guard !pinnedSectionFrame.isEmpty else { return false }
        let thresholdY = pinnedSectionFrame.maxY + 8
        return pointer.y > thresholdY || rowCenter.y > thresholdY
    }
}
