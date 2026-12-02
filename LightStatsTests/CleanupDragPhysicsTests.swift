//
//  CleanupDragPhysicsTests.swift
//  Light Stats Tests
//

import CoreGraphics
import XCTest
@testable import Light_Stats

final class CleanupDragPhysicsTests: XCTestCase {

    func testDefaultSpringConvergesToDestination() {
        var springs = [CleanupDragPhysics.Spring(position: 0, preset: .defaultPosition)]
        springs[0].destination = 120
        var clock = CleanupDragPhysics.SpringClock()

        var time: TimeInterval = 0
        var stillAnimating = true
        for _ in 0..<120 {
            time += 1.0 / 60.0
            stillAnimating = CleanupDragPhysics.stepSprings(
                &springs,
                at: time,
                clock: &clock,
                reduceMotion: false
            )
            if !stillAnimating { break }
        }

        XCTAssertFalse(stillAnimating, "默认弹簧 k=290, b=24 应在 2 秒内收敛")
        XCTAssertEqual(springs[0].position, 120, accuracy: 0.001)
        XCTAssertEqual(springs[0].velocity, 0, accuracy: 0.001)
    }

    func testVelocityTransferCarriesReleaseMomentumIntoSpring() {
        var spring = CleanupDragPhysics.Spring(position: 100, velocity: -900, preset: .defaultPosition)
        spring.destination = 100

        // First few substeps should carry the item upward (negative Y) before pulling back.
        for _ in 0..<10 {
            spring.step()
        }
        XCTAssertLessThan(spring.position, 90, "注入向上释放速度后应先顺势惯性运动再回弹")

        for _ in 0..<500 {
            spring.step()
        }
        XCTAssertEqual(spring.position, 100, accuracy: 0.05)
    }

    func testRubberBandIsSignedMonotonicAndAsymptoticallyBounded() {
        XCTAssertEqual(CleanupDragPhysics.rubberBand(0, range: 24), 0)

        let small = CleanupDragPhysics.rubberBand(10, range: 24)
        let medium = CleanupDragPhysics.rubberBand(40, range: 24)
        let huge = CleanupDragPhysics.rubberBand(5_000, range: 24)

        XCTAssertGreaterThan(small, 0)
        XCTAssertGreaterThan(medium, small)
        XCTAssertGreaterThan(huge, medium)
        XCTAssertLessThan(huge, 24, "橡皮筋位移必须严格收敛在渐近线 range 之内")

        XCTAssertEqual(
            CleanupDragPhysics.rubberBand(-40, range: 24),
            -medium,
            accuracy: 0.0001,
            "负向拖拽应对称"
        )
    }

    func testPointerTrackerComputes100msWindowVelocityAndClamps() {
        var tracker = CleanupDragPhysics.PointerTracker()
        tracker.push(CGPoint(x: 0, y: 200), at: 1.00)
        tracker.push(CGPoint(x: 0, y: 180), at: 1.05)
        tracker.push(CGPoint(x: 10, y: 120), at: 1.10)

        let velocity = tracker.velocity(at: 1.10)
        XCTAssertEqual(velocity.dx, 100, accuracy: 1.0)
        XCTAssertEqual(velocity.dy, -800, accuracy: 1.0)

        var fast = CleanupDragPhysics.PointerTracker()
        fast.push(CGPoint(x: 0, y: 500), at: 2.00)
        fast.push(CGPoint(x: 0, y: 0), at: 2.01)
        let clamped = fast.velocity(at: 2.01)
        XCTAssertEqual(clamped.dy, -CleanupDragPhysics.Constants.maxReleaseVelocity, accuracy: 0.01)
    }

    func testStepSpringsSnapsImmediatelyUnderReduceMotion() {
        var springs = [
            CleanupDragPhysics.Spring(position: 0, velocity: 500, preset: .defaultPosition),
            CleanupDragPhysics.Spring(position: 1.03, velocity: 0, preset: .liftScale)
        ]
        springs[0].destination = 240
        springs[1].destination = 1.0
        var clock = CleanupDragPhysics.SpringClock()

        let stillAnimating = CleanupDragPhysics.stepSprings(
            &springs,
            at: 0.016,
            clock: &clock,
            reduceMotion: true
        )

        XCTAssertFalse(stillAnimating)
        XCTAssertEqual(springs[0].position, 240)
        XCTAssertEqual(springs[0].velocity, 0)
        XCTAssertEqual(springs[1].position, 1.0)
    }

    func testDropZoneHitTestingIncludesExpansionSlop() {
        let header = CGRect(x: 16, y: 120, width: 328, height: 34)
        // Pointer slightly above top edge (within 10pt expansion) should hit.
        XCTAssertTrue(
            CleanupDragPhysics.isTargetingPinZone(
                pointer: CGPoint(x: 100, y: 112),
                rowCenter: CGPoint(x: 180, y: 200),
                pinnedHeaderFrame: header
            )
        )
        // Row center entering expanded zone also hits even if pointer is slightly below.
        XCTAssertTrue(
            CleanupDragPhysics.isTargetingPinZone(
                pointer: CGPoint(x: 100, y: 175),
                rowCenter: CGPoint(x: 180, y: 160),
                pinnedHeaderFrame: header
            )
        )
        // Clearly outside does not hit.
        XCTAssertFalse(
            CleanupDragPhysics.isTargetingPinZone(
                pointer: CGPoint(x: 100, y: 240),
                rowCenter: CGPoint(x: 180, y: 240),
                pinnedHeaderFrame: header
            )
        )

        let section = CGRect(x: 16, y: 120, width: 328, height: 102)
        XCTAssertFalse(
            CleanupDragPhysics.isTargetingUnpinZone(
                pointer: CGPoint(x: 100, y: 220),
                rowCenter: CGPoint(x: 180, y: 210),
                pinnedSectionFrame: section
            )
        )
        XCTAssertTrue(
            CleanupDragPhysics.isTargetingUnpinZone(
                pointer: CGPoint(x: 100, y: 235),
                rowCenter: CGPoint(x: 180, y: 210),
                pinnedSectionFrame: section
            )
        )
    }
}
