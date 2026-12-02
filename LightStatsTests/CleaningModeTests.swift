import AppKit
import CoreGraphics
import XCTest
@testable import Light_Stats

final class CleaningModeTests: XCTestCase {

    // MARK: - KeyboardLockEventPolicy

    func testPolicySwallowsKeyboardAndSystemEvents() {
        let mustSwallow: [UInt32] = [
            CGEventType.keyDown.rawValue,
            CGEventType.keyUp.rawValue,
            CGEventType.flagsChanged.rawValue,
            14, // NX_SYSDEFINED (brightness / volume / media / aux keys)
            CGEventType.rightMouseDown.rawValue,
            CGEventType.rightMouseUp.rawValue,
            CGEventType.rightMouseDragged.rawValue,
            CGEventType.scrollWheel.rawValue,
            CGEventType.otherMouseDown.rawValue,
            CGEventType.otherMouseUp.rawValue,
            CGEventType.otherMouseDragged.rawValue,
            18, // rotate
            19, // beginGesture
            20, // endGesture
            28, // zoom
            29, // gesture
            30, // magnify
            31, // swipe
            32, // smartMagnify
            33, // quickLook
            34, // pressure
            37, // directTouch (Touch Bar)
            38, // changeMode
            45, // undocumented/future event bit
        ]

        for rawValue in mustSwallow {
            XCTAssertTrue(
                KeyboardLockEventPolicy.shouldSwallow(eventTypeRawValue: rawValue),
                "Expected event type \(rawValue) to be swallowed"
            )
            let bit = CGEventMask(1) << CGEventMask(rawValue)
            XCTAssertNotEqual(
                KeyboardLockEventPolicy.swallowedEventMask & bit,
                0,
                "Expected mask bit \(rawValue) to be set"
            )
        }
    }

    func testPolicyAllowsExitPointerAndInternalEvents() {
        let mustPass: [UInt32] = [
            CGEventType.null.rawValue,
            CGEventType.leftMouseDown.rawValue,
            CGEventType.leftMouseUp.rawValue,
            CGEventType.mouseMoved.rawValue,
            CGEventType.leftMouseDragged.rawValue,
            8,  // mouseEntered
            9,  // mouseExited
            13, // appKitDefined
            15, // applicationDefined
            16, // periodic
            17, // cursorUpdate
            40, // mouseCancelled
        ]

        for rawValue in mustPass {
            XCTAssertFalse(
                KeyboardLockEventPolicy.shouldSwallow(eventTypeRawValue: rawValue),
                "Expected event type \(rawValue) to pass through"
            )
            let bit = CGEventMask(1) << CGEventMask(rawValue)
            XCTAssertEqual(
                KeyboardLockEventPolicy.swallowedEventMask & bit,
                0,
                "Expected mask bit \(rawValue) to be cleared"
            )
        }
    }

    func testPolicyNeverSwallowsTapDisabledNotifications() {
        XCTAssertFalse(
            KeyboardLockEventPolicy.shouldSwallow(
                eventTypeRawValue: CGEventType.tapDisabledByTimeout.rawValue
            )
        )
        XCTAssertFalse(
            KeyboardLockEventPolicy.shouldSwallow(
                eventTypeRawValue: CGEventType.tapDisabledByUserInput.rawValue
            )
        )
    }

    func testMaskAndShouldSwallowAgreeAcrossAll64Bits() {
        for rawValue: UInt32 in 0..<64 {
            let bitSet = (KeyboardLockEventPolicy.swallowedEventMask & (CGEventMask(1) << CGEventMask(rawValue))) != 0
            XCTAssertEqual(
                bitSet,
                KeyboardLockEventPolicy.shouldSwallow(eventTypeRawValue: rawValue),
                "Mask/predicate mismatch for rawValue \(rawValue)"
            )
        }
    }

    // MARK: - CleaningModeViewModel

    @MainActor
    func testViewModelStartTickEnsureActiveAndStop() {
        let spy = KeyboardLockSpy()
        let viewModel = CleaningModeViewModel(service: spy)

        viewModel.start()
        XCTAssertTrue(viewModel.isActive)
        XCTAssertEqual(viewModel.remainingSeconds, CleaningModeViewModel.duration)
        XCTAssertEqual(spy.startCount, 1)

        // Idempotent second start
        viewModel.start()
        XCTAssertEqual(spy.startCount, 1)

        // Countdown tick verifies tap health via ensureActive()
        viewModel.tick()
        XCTAssertEqual(viewModel.remainingSeconds, CleaningModeViewModel.duration - 1)
        XCTAssertEqual(spy.ensureActiveCount, 1)

        viewModel.requestEarlyStop()
        XCTAssertFalse(viewModel.isActive)
        XCTAssertEqual(spy.stopCount, 1)
    }

    @MainActor
    func testViewModelAutoStopsAtZero() {
        let spy = KeyboardLockSpy()
        let viewModel = CleaningModeViewModel(service: spy)
        viewModel.start()

        for _ in 0..<CleaningModeViewModel.duration {
            viewModel.tick()
        }

        XCTAssertFalse(viewModel.isActive)
        XCTAssertEqual(viewModel.remainingSeconds, 0)
        XCTAssertEqual(spy.stopCount, 1)
        XCTAssertEqual(spy.ensureActiveCount, CleaningModeViewModel.duration - 1)
    }

    @MainActor
    func testViewModelDoesNotActivateWhenTapStartFails() {
        let spy = KeyboardLockSpy()
        spy.startResult = false
        let viewModel = CleaningModeViewModel(service: spy)

        viewModel.start()
        XCTAssertFalse(viewModel.isActive)
        XCTAssertEqual(spy.startCount, 1)
        XCTAssertEqual(spy.stopCount, 0)
    }

    // MARK: - Presentation Options Validity

    @MainActor
    func testLockedPresentationOptionsIncludeDockHiding() {
        let options = CleaningModeOverlayController.lockedPresentationOptions
        XCTAssertTrue(options.contains(.hideDock))
        XCTAssertTrue(options.contains(.hideMenuBar))
        XCTAssertTrue(options.contains(.disableProcessSwitching))
        XCTAssertTrue(options.contains(.disableForceQuit))
        XCTAssertTrue(options.contains(.disableSessionTermination))
        XCTAssertTrue(options.contains(.disableHideApplication))
    }

    // MARK: - KeyboardLockService Idempotency

    func testStopBeforeStartIsSafe() {
        let service = KeyboardLockService()
        service.stop()
        service.ensureActive()
    }
}

private final class KeyboardLockSpy: KeyboardLocking {
    var trusted = true
    var startResult = true
    var startCount = 0
    var stopCount = 0
    var ensureActiveCount = 0

    func checkPermission(promptIfNeeded: Bool) -> Bool {
        trusted
    }

    func start() -> Bool {
        startCount += 1
        return startResult
    }

    func stop() {
        stopCount += 1
    }

    func ensureActive() {
        ensureActiveCount += 1
    }
}
