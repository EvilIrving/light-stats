//
//  TrackpadSwitcherTests.swift
//  Light Stats Tests
//

import CoreGraphics
import XCTest
@testable import Light_Stats

final class TrackpadSwitcherGestureKernelTests: XCTestCase {

    private func touches(_ xs: [CGFloat], y: CGFloat = 0.5) -> [TrackpadTouchSample] {
        xs.enumerated().map { index, x in
            TrackpadTouchSample(id: "f\(index)", position: CGPoint(x: x, y: y))
        }
    }

    private func makeKernel(holdDuration: TimeInterval = 0.35) -> TrackpadSwitcherGestureKernel {
        var config = TrackpadSwitcherConfiguration.default
        config.holdDuration = holdDuration
        return TrackpadSwitcherGestureKernel(configuration: config)
    }

    func testDefaultConfigurationUsesThreeFingersAndCodeInternalPause() {
        let config = TrackpadSwitcherConfiguration.default
        XCTAssertEqual(config.requiredFingers, 3)
        XCTAssertEqual(config.holdDuration, 0.35, accuracy: 0.0001)
    }

    func testStationaryThreeFingersActivateAfterHoldAndCommitOnRelease() {
        var kernel = makeKernel(holdDuration: 0.40)

        let scheduled = kernel.handleFrame(touches: touches([0.3, 0.5, 0.7]), now: 10.0)
        XCTAssertEqual(scheduled, .scheduleHold(deadline: 10.40))
        XCTAssertTrue(kernel.isHolding)

        // Slight finger cushion jitter stays inside holdRadius.
        XCTAssertEqual(
            kernel.handleFrame(touches: touches([0.305, 0.504, 0.703]), now: 10.20),
            .none
        )

        // Timer fires even if no further frames arrived while fingers sat completely still.
        XCTAssertEqual(kernel.handleHoldTimerFired(now: 10.40), .activate)
        XCTAssertTrue(kernel.isSwitching)

        // Releasing fingers commits the selection.
        XCTAssertEqual(kernel.handleFrame(touches: [], now: 10.80), .commit)
        XCTAssertFalse(kernel.isSwitching)
    }

    func testThreeFingerHoldActivatesDirectlyFromIncomingMultitouchFrames() {
        var kernel = makeKernel(holdDuration: 0.35)

        XCTAssertEqual(
            kernel.handleFrame(touches: touches([0.3, 0.5, 0.7]), now: 2.00),
            .scheduleHold(deadline: 2.35)
        )
        // Continuous 120 Hz hardware frames while fingers rest on the pad activate at deadline
        // even without waiting for the backup timer.
        XCTAssertEqual(
            kernel.handleFrame(touches: touches([0.301, 0.501, 0.701]), now: 2.36),
            .activate
        )
        XCTAssertTrue(kernel.isSwitching)
    }

    func testImmediateThreeFingerDragCancelsHoldAndLatchesUntilLift() {
        var kernel = makeKernel(holdDuration: 0.40)

        _ = kernel.handleFrame(touches: touches([0.3, 0.5, 0.7]), now: 1.0)
        // Immediate drag travels 6% across the trackpad well before 0.40s.
        let cancelled = kernel.handleFrame(touches: touches([0.36, 0.56, 0.76]), now: 1.04)
        XCTAssertEqual(cancelled, .cancelHold)

        // Pausing mid-drag for two full seconds must NEVER summon the switcher.
        XCTAssertEqual(kernel.handleFrame(touches: touches([0.36, 0.56, 0.76]), now: 3.20), .none)
        XCTAssertEqual(kernel.handleHoldTimerFired(now: 3.20), .none)

        // Lifting fingers clears the latch so the next deliberate hold works cleanly.
        XCTAssertEqual(kernel.handleFrame(touches: [], now: 3.50), .none)
        XCTAssertEqual(
            kernel.handleFrame(touches: touches([0.3, 0.5, 0.7]), now: 4.0),
            .scheduleHold(deadline: 4.40)
        )
    }

    func testHorizontalAndVerticalSwipesStepSmoothlyWithRemainder() {
        var kernel = makeKernel(holdDuration: 0.30)
        _ = kernel.handleFrame(touches: touches([0.30, 0.50, 0.70], y: 0.50), now: 0)
        XCTAssertEqual(kernel.handleHoldTimerFired(now: 0.30), .activate)

        // Swipe right by 0.05 (+1 step, keeping +0.006 remainder).
        XCTAssertEqual(
            kernel.handleFrame(touches: touches([0.35, 0.55, 0.75], y: 0.50), now: 0.35),
            .step(horizontal: 1, verticalRows: 0)
        )

        // Fast swipe left by 0.10 (-2 steps).
        XCTAssertEqual(
            kernel.handleFrame(touches: touches([0.25, 0.45, 0.65], y: 0.50), now: 0.40),
            .step(horizontal: -2, verticalRows: 0)
        )

        // Vertical upward push (+0.08 in Y -> upper row -1).
        XCTAssertEqual(
            kernel.handleFrame(touches: touches([0.25, 0.45, 0.65], y: 0.58), now: 0.46),
            .step(horizontal: 0, verticalRows: -1)
        )
    }

    func testFloatingOneFingerMidSessionDoesNotCausePhantomJump() {
        var kernel = makeKernel(holdDuration: 0.30)
        _ = kernel.handleFrame(touches: touches([0.20, 0.50, 0.80]), now: 0)
        XCTAssertEqual(kernel.handleHoldTimerFired(now: 0.30), .activate)

        // Rightmost finger lifts slightly while the remaining two fingers stay completely still.
        // Centroid shifted from 0.50 to 0.35 (-0.15!), but common-finger incremental delta is 0.
        let remaining = [
            TrackpadTouchSample(id: "f0", position: CGPoint(x: 0.20, y: 0.5)),
            TrackpadTouchSample(id: "f1", position: CGPoint(x: 0.50, y: 0.5))
        ]
        XCTAssertEqual(kernel.handleFrame(touches: remaining, now: 0.35), .none)
    }

    func testExtraFingerOrSingleFingerClickDragBlocksActivation() {
        var kernel = makeKernel(holdDuration: 0.30)
        // A pre-existing physical single-finger click-drag blocks 3-finger activation.
        XCTAssertEqual(
            kernel.handleFrame(
                touches: touches([0.2, 0.4, 0.6]),
                now: 0,
                isSingleFingerButtonDown: true
            ),
            .none
        )
        _ = kernel.handleFrame(touches: [], now: 0.1, isSingleFingerButtonDown: false)

        // When Three-Finger Drag is enabled in macOS, single-finger entry was NOT pressed
        // (`isSingleFingerButtonDown == false`), so 3 fingers landing schedules normally.
        XCTAssertEqual(
            kernel.handleFrame(
                touches: touches([0.2, 0.4, 0.6]),
                now: 0.5,
                isSingleFingerButtonDown: false
            ),
            .scheduleHold(deadline: 0.80)
        )
        // Four-finger Space swipe cancels the 3-finger hold.
        XCTAssertEqual(
            kernel.handleFrame(touches: touches([0.2, 0.4, 0.6, 0.8]), now: 0.53),
            .cancelHold
        )
    }
}

final class RawMTTouchLayoutTests: XCTestCase {

    func testRawMTTouchDecodesExact96ByteArm64CBuffer() {
        XCTAssertEqual(RawMTTouch.cByteStride, 96)
        var bytes = [UInt8](repeating: 0, count: RawMTTouch.cByteStride * 2)
        bytes.withUnsafeMutableBytes { rawBuffer in
            let secondBase = RawMTTouch.cByteStride
            rawBuffer.storeBytes(of: Double(42.5), toByteOffset: secondBase + 8, as: Double.self)
            rawBuffer.storeBytes(of: Int32(9), toByteOffset: secondBase + 16, as: Int32.self)
            rawBuffer.storeBytes(of: UInt32(4), toByteOffset: secondBase + 20, as: UInt32.self)
            rawBuffer.storeBytes(of: Float(0.25), toByteOffset: secondBase + 32, as: Float.self)
            rawBuffer.storeBytes(of: Float(0.75), toByteOffset: secondBase + 36, as: Float.self)
            rawBuffer.storeBytes(of: Float(10.5), toByteOffset: secondBase + 60, as: Float.self)
            rawBuffer.storeBytes(of: Float(0.88), toByteOffset: secondBase + 92, as: Float.self)

            guard let baseAddress = rawBuffer.baseAddress else {
                XCTFail("Expected contiguous byte buffer")
                return
            }
            let decoded = RawMTTouch.decode(from: UnsafeRawPointer(baseAddress), index: 1)
            XCTAssertEqual(decoded.timestamp, 42.5, accuracy: 0.0001)
            XCTAssertEqual(decoded.pathID, 9)
            XCTAssertEqual(decoded.phase, 4)
            XCTAssertEqual(decoded.normalizedX, 0.25, accuracy: 0.0001)
            XCTAssertEqual(decoded.normalizedY, 0.75, accuracy: 0.0001)
            XCTAssertEqual(decoded.majorAxis, 10.5, accuracy: 0.0001)
            XCTAssertEqual(decoded.zDensity, 0.88, accuracy: 0.0001)
            XCTAssertTrue(decoded.isTouchingSurface)
            XCTAssertFalse(decoded.isLikelyPalm)
        }
    }

    func testTouchingPhaseAndPalmFiltering() {
        var touch = RawMTTouch(
            timestamp: 12.0,
            pathID: 7,
            phase: 4,
            normalizedX: 0.4,
            normalizedY: 0.5,
            majorAxis: 11.5,
            zDensity: 1.0
        )
        XCTAssertTrue(touch.isTouchingSurface)
        XCTAssertFalse(touch.isLikelyPalm)

        touch.phase = 3
        XCTAssertTrue(touch.isTouchingSurface)

        touch.phase = 7
        XCTAssertFalse(touch.isTouchingSurface)

        touch.phase = 4
        touch.majorAxis = 36.0
        XCTAssertFalse(touch.isLikelyPalm, "flat thumb contacts must not be filtered out")

        touch.majorAxis = 58.0
        XCTAssertTrue(touch.isLikelyPalm)
    }
}

final class TrackpadSwitcherEndToEndPipelineTests: XCTestCase {

    private func makeRawMTBuffer(fingers: [(id: Int32, x: Float, y: Float, phase: UInt32)]) -> [UInt8] {
        var bytes = [UInt8](repeating: 0, count: max(fingers.count, 1) * RawMTTouch.cByteStride)
        bytes.withUnsafeMutableBytes { raw in
            for (idx, finger) in fingers.enumerated() {
                let base = idx * RawMTTouch.cByteStride
                raw.storeBytes(of: Double(100.0), toByteOffset: base + RawMTTouch.timestampOffset, as: Double.self)
                raw.storeBytes(of: finger.id, toByteOffset: base + RawMTTouch.pathIDOffset, as: Int32.self)
                raw.storeBytes(of: finger.phase, toByteOffset: base + RawMTTouch.phaseOffset, as: UInt32.self)
                raw.storeBytes(of: finger.x, toByteOffset: base + RawMTTouch.normalizedXOffset, as: Float.self)
                raw.storeBytes(of: finger.y, toByteOffset: base + RawMTTouch.normalizedYOffset, as: Float.self)
                raw.storeBytes(of: Float(12.0), toByteOffset: base + RawMTTouch.majorAxisOffset, as: Float.self)
            }
        }
        return bytes
    }

    private func decode(_ bytes: [UInt8], count: Int) -> [TrackpadTouchSample] {
        bytes.withUnsafeBytes { raw in
            MultitouchTrackpadMonitor.decodeSamples(rawTouches: raw.baseAddress, count: count)
        }
    }

    func testRawMultitouchThroughGestureKernelAndAppSwitcherWithCommandTabOff() {
        let windows = (0..<7).map { index in
            WindowPreviewItem(
                id: "win-\(index)",
                title: "Window \(index)",
                isMinimized: false,
                isOnScreen: true,
                frame: CGRect(x: 0, y: 0, width: 800, height: 600),
                element: AXUIElementCreateSystemWide(),
                processID: pid_t(100 + index),
                appName: "App \(index)",
                bundleIdentifier: "com.example.app\(index)",
                windowID: CGWindowID(1000 + index),
                zOrderRank: index
            )
        }

        // Verify candidateSession for trackpad starts at index 0 even when capturesCommandTab is off.
        let switcher = AppSwitcherService()
        switcher.setCapturesCommandTab(false)
        switcher.setGridColumns(4)
        switcher.sessionProvider = { AppSwitcherSession(windows: windows) }

        guard var session = switcher.candidateSession(backwards: false, origin: .trackpad) else {
            XCTFail("Expected non-nil trackpad candidate session")
            return
        }
        XCTAssertEqual(session.selectedIndex, 0, "Trackpad pause highlights current window first")

        var kernel = TrackpadSwitcherGestureKernel()
        // 1. Three fingers land on trackpad (raw 96-byte MultitouchSupport buffer).
        let landBytes = makeRawMTBuffer(fingers: [
            (1, 0.30, 0.50, 3),
            (2, 0.50, 0.50, 3),
            (3, 0.70, 0.50, 3)
        ])
        XCTAssertEqual(
            kernel.handleFrame(touches: decode(landBytes, count: 3), now: 10.00),
            .scheduleHold(deadline: 10.35)
        )

        // 2. Stationary hold completes at 0.35s via continuous 120 Hz hardware frame.
        let holdBytes = makeRawMTBuffer(fingers: [
            (1, 0.302, 0.501, 4),
            (2, 0.501, 0.500, 4),
            (3, 0.701, 0.501, 4)
        ])
        XCTAssertEqual(
            kernel.handleFrame(touches: decode(holdBytes, count: 3), now: 10.36),
            .activate
        )

        // 3. Swipe right by +0.05 -> steps +1 to previous window (index 1).
        let right1Bytes = makeRawMTBuffer(fingers: [
            (1, 0.352, 0.501, 4),
            (2, 0.551, 0.500, 4),
            (3, 0.751, 0.501, 4)
        ])
        let step1 = kernel.handleFrame(touches: decode(right1Bytes, count: 3), now: 10.42)
        XCTAssertEqual(step1, .step(horizontal: 1, verticalRows: 0))
        XCTAssertTrue(session.advance(by: 1, wraps: false))
        XCTAssertEqual(session.selectedIndex, 1)

        // 4. Swipe right again by +0.05 -> steps +1 to index 2.
        let right2Bytes = makeRawMTBuffer(fingers: [
            (1, 0.402, 0.501, 4),
            (2, 0.601, 0.500, 4),
            (3, 0.801, 0.501, 4)
        ])
        let step2 = kernel.handleFrame(touches: decode(right2Bytes, count: 3), now: 10.48)
        XCTAssertEqual(step2, .step(horizontal: 1, verticalRows: 0))
        XCTAssertTrue(session.advance(by: 1, wraps: false))
        XCTAssertEqual(session.selectedIndex, 2)

        // 5. Pull fingers downward (-0.08 in trackpad Y) -> moves down 1 row (+1) in 4-col centered grid.
        // Row 0: [0, 1, 2, 3], Row 1: [4, 5, 6] (centers 0.5, 1.5, 2.5); col 2.0 lands on index 6 (2.5) or 5 (1.5).
        let downBytes = makeRawMTBuffer(fingers: [
            (1, 0.402, 0.421, 4),
            (2, 0.601, 0.420, 4),
            (3, 0.801, 0.421, 4)
        ])
        let stepDown = kernel.handleFrame(touches: decode(downBytes, count: 3), now: 10.55)
        XCTAssertEqual(stepDown, .step(horizontal: 0, verticalRows: 1))
        XCTAssertTrue(session.moveRow(by: 1, columns: 4, wraps: false))
        XCTAssertEqual(session.selectedIndex, 5)

        // 6. Lift fingers (phase = 7 out-of-range) -> commits selected window cleanly.
        let liftBytes = makeRawMTBuffer(fingers: [
            (1, 0.402, 0.421, 7),
            (2, 0.601, 0.420, 7),
            (3, 0.801, 0.421, 7)
        ])
        XCTAssertEqual(
            kernel.handleFrame(touches: decode(liftBytes, count: 3), now: 10.65),
            .commit
        )
        XCTAssertEqual(session.commit()?.id, "win-5")
    }

    func testLiveHardwareMonitorAttachesAndStopsCleanlyWhenTrackpadPresent() {
        let monitor = MultitouchTrackpadMonitor()
        if monitor.start() {
            monitor.stop()
        }
    }
}
