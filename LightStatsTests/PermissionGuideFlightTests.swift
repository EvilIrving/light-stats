//
//  PermissionGuideFlightTests.swift
//  Light Stats
//

import XCTest
@testable import Light_Stats

/// The guide card's flight, sampled as pure values.
///
/// Follows GestureGuide's high-clarity motion contract: one unified critically damped clock
/// (`ζ = 1.0`, zero overshoot), short restrained arc, grounded resting shadow, and clean content
/// fade so text never clips while the card is button-sized.
final class PermissionGuideFlightTests: XCTestCase {

    private let anchor = CGRect(x: 1200, y: 900, width: 80, height: 24)
    private let docked = CGRect(x: 600, y: 180, width: 468, height: 104)

    private var flight: PermissionGuideFlight {
        PermissionGuideFlight(startFrame: anchor, endFrame: docked)
    }

    private func sample(_ progress: Double) -> PermissionGuideGeometry.Sample {
        PermissionGuideGeometry.sample(flight, atProgress: progress)
    }

    // MARK: - Critically damped clock

    func testCriticalSpringEnvelopeStartsAtZeroAndLandsExactlyOnOne() {
        XCTAssertEqual(PermissionGuideGeometry.criticalSpringEnvelope(0), 0, accuracy: 1e-12)
        XCTAssertEqual(PermissionGuideGeometry.criticalSpringEnvelope(1), 1, accuracy: 1e-12)
        XCTAssertEqual(PermissionGuideGeometry.criticalSpringEnvelope(-2), 0, accuracy: 1e-12)
        XCTAssertEqual(PermissionGuideGeometry.criticalSpringEnvelope(4), 1, accuracy: 1e-12)
    }

    func testCriticalSpringEnvelopeIsMonotonicWithZeroOvershoot() {
        let samples = (0...100).map { PermissionGuideGeometry.criticalSpringEnvelope(Double($0) / 100) }
        for (earlier, later) in zip(samples, samples.dropFirst()) {
            XCTAssertGreaterThanOrEqual(later, earlier, "critical damping never oscillates backwards")
        }
        XCTAssertEqual(samples.max() ?? 0, 1, accuracy: 1e-12, "zero overshoot above target")
        XCTAssertGreaterThan(PermissionGuideGeometry.criticalSpringEnvelope(0.25), 0.4,
                             "confident departure avoids sluggish cubic lag")
        XCTAssertGreaterThan(PermissionGuideGeometry.criticalSpringEnvelope(0.5), 0.8,
                             "most travel finishes in the first half so settling feels calm")
    }

    func testFlightDurationsAndArcStayRestrained() {
        XCTAssertEqual(PermissionGuideFlight.outwardDuration, 0.46, accuracy: 1e-9)
        XCTAssertEqual(PermissionGuideFlight.reverseDuration, 0.30, accuracy: 1e-9)
        XCTAssertEqual(PermissionGuideFlight.reducedDuration, 0.12, accuracy: 1e-9)
        XCTAssertEqual(PermissionGuideFlight.apexHeight, 48, accuracy: 1e-9)
    }

    // MARK: - The path

    func testCardStartsOnTheAnchorAndEndsInTheDock() {
        let start = sample(0).frame
        XCTAssertEqual(start.midX, anchor.midX, accuracy: 1e-9)
        XCTAssertEqual(start.midY, anchor.midY, accuracy: 1e-9)
        XCTAssertEqual(start.size.width, anchor.size.width, accuracy: 1e-9)

        let end = sample(1).frame
        XCTAssertEqual(end.origin.x, docked.origin.x, accuracy: 1e-9)
        XCTAssertEqual(end.origin.y, docked.origin.y, accuracy: 1e-9)
        XCTAssertEqual(end.size, docked.size)
    }

    func testPathArcsModestlyAboveTheEndpoints() {
        let middle = sample(0.5).frame
        let straight = PermissionGuideGeometry.point(
            from: anchor,
            to: docked,
            control: CGPoint(x: (anchor.midX + docked.midX) / 2, y: (anchor.midY + docked.midY) / 2),
            at: PermissionGuideGeometry.criticalSpringEnvelope(0.5)
        )
        XCTAssertGreaterThan(middle.midY, straight.y, "subtle lift reads as deliberate without crossing the window")
    }

    func testCardGrowsMonotonicallyWithoutOvershootingDockSize() {
        let widths = [0, 0.25, 0.5, 0.75, 1].map { sample($0).frame.width }
        XCTAssertEqual(widths.first ?? 0, anchor.width, accuracy: 1e-9)
        XCTAssertEqual(widths.last ?? 0, docked.width, accuracy: 1e-9)
        for (earlier, later) in zip(widths, widths.dropFirst()) {
            XCTAssertGreaterThanOrEqual(later, earlier)
        }
        XCTAssertLessThanOrEqual(widths.max() ?? 0, docked.width + 1e-9)
    }

    func testCornerRadiusSharesTheSameClockFromTwelveToTwenty() {
        XCTAssertEqual(sample(0).cornerRadius, 12, accuracy: 1e-9)
        let settle = PermissionGuideGeometry.criticalSpringEnvelope(0.5)
        XCTAssertEqual(sample(0.5).cornerRadius, 12 + 8 * settle, accuracy: 1e-9)
        XCTAssertEqual(sample(1).cornerRadius, 20, accuracy: 1e-9)
    }

    func testShadowStaysGroundedAtRestAndLiftsMidFlight() {
        let resting = PermissionGuideFlight.restingShadowOpacity
        XCTAssertEqual(sample(0).shadowOpacity, resting, accuracy: 1e-12)
        XCTAssertEqual(sample(0.5).shadowOpacity, 1, accuracy: 1e-12)
        XCTAssertEqual(sample(1).shadowOpacity, resting, accuracy: 1e-12)
    }

    func testContentOpacityPreventsClippedTextDuringExpansionAndCollapse() {
        XCTAssertEqual(sample(0).contentOpacity, 0, accuracy: 1e-12)
        XCTAssertEqual(sample(0.3).contentOpacity, 0, accuracy: 1e-12)
        XCTAssertGreaterThan(sample(0.6).contentOpacity, 0.4)
        XCTAssertEqual(sample(0.9).contentOpacity, 1, accuracy: 1e-12)
        XCTAssertEqual(sample(1).contentOpacity, 1, accuracy: 1e-12)

        let reverse = flight.reversed()
        XCTAssertEqual(PermissionGuideGeometry.sample(reverse, atProgress: 0).contentOpacity, 1, accuracy: 1e-12)
        XCTAssertEqual(PermissionGuideGeometry.sample(reverse, atProgress: 0.4).contentOpacity, 0, accuracy: 1e-12)

        let slideOnly = PermissionGuideFlight(
            startFrame: docked,
            endFrame: docked.offsetBy(dx: 120, dy: 0)
        )
        XCTAssertEqual(PermissionGuideGeometry.sample(slideOnly, atProgress: 0).contentOpacity, 1, accuracy: 1e-12)
    }

    func testReversedFlightSwapsTheEndpoints() {
        let reversed = flight.reversed()
        XCTAssertEqual(reversed.startFrame, docked)
        XCTAssertEqual(reversed.endFrame, anchor)
        XCTAssertEqual(reversed.duration, PermissionGuideFlight.reverseDuration)
        XCTAssertEqual(reversed.apexHeight, flight.apexHeight)
    }

    func testReversedFlightSamplesBackOntoTheAnchor() {
        let back = PermissionGuideGeometry.sample(flight.reversed(), atProgress: 1).frame
        XCTAssertEqual(back.midX, anchor.midX, accuracy: 1e-9)
        XCTAssertEqual(back.midY, anchor.midY, accuracy: 1e-9)
    }
}
