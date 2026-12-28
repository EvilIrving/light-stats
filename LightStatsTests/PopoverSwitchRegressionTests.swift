import AppKit
import SwiftUI
import XCTest
@testable import Light_Stats

@MainActor
final class PopoverSwitchRegressionTests: XCTestCase {

    private final class StubProcessService: ProcessServiceProtocol {
        var sampleCallCount = 0
        var memoryBytes: UInt64 = 512 * 1_024 * 1_024

        func getBundleInfo(for pid: pid_t) -> ProcessBundleInfo {
            ProcessBundleInfo(
                execPath: "/Applications/SampleApp.app/Contents/MacOS/SampleApp",
                bundlePath: "/Applications/SampleApp.app",
                bundleId: "com.example.sampleapp"
            )
        }

        func getProcessName(for pid: pid_t) -> String? {
            "SampleApp"
        }

        func getTopMemoryProcesses(count: Int, forceRefresh: Bool) async -> [TopProcessInfo] {
            sampleCallCount += 1
            let identity = ProcessIdentity(pid: 4_242, startSeconds: 1_000, startMicroseconds: 0)
            let bundle = getBundleInfo(for: 4_242)
            return [
                TopProcessInfo(
                    pid: 4_242,
                    parentPid: 1,
                    command: "/Applications/SampleApp.app/Contents/MacOS/SampleApp",
                    memoryBytes: memoryBytes,
                    identity: identity,
                    bundleInfo: bundle,
                    responsiblePid: 4_242
                )
            ]
        }

        func terminateApp(_ app: AppGroup) -> Bool { false }
        func forceTerminateApp(_ app: AppGroup) -> Bool { false }
        func forceTerminateAppAsync(_ app: AppGroup) async -> Bool { false }
        func terminateAppAsync(_ app: AppGroup) async -> Bool { false }
        func isProcessAlive(_ pid: pid_t) -> Bool { true }
    }

    private func makeIsolatedAppMemoryManager(service: StubProcessService) -> AppMemoryManager {
        AppMemoryManager(
            processService: service,
            runningApplicationsProvider: {
                [
                    RunningApplicationSnapshot(
                        pid: 4_242,
                        name: "SampleApp",
                        rawLocalizedName: "SampleApp",
                        bundlePath: "/Applications/SampleApp.app",
                        executablePath: "/Applications/SampleApp.app/Contents/MacOS/SampleApp",
                        bundleIdentifier: "com.example.sampleapp",
                        isRegularActivation: true
                    )
                ]
            }
        )
    }

    func testOutsideClickDismissDoesNotSwallowImmediateStatusItemReopen() {
        let statusRect = NSRect(x: 800, y: 1_084, width: 48, height: 33)
        var probe = PopoverPanelController.EventProbe(
            mouseLocation: NSPoint(x: 400, y: 500),
            modifierFlags: [],
            pressedMouseButtons: 1,
            secondsSinceLeftMouseDown: 0.002,
            secondsSinceRightMouseDown: 10,
            secondsSinceKeyDown: 10
        )
        let controller = PopoverPanelController(
            rootView: EmptyView(),
            contentSize: NSSize(width: 360, height: 320),
            statusItemHooks: PopoverPanelController.StatusItemHooks(
                primaryRectOverride: { statusRect },
                eventProbeProvider: { probe },
                clickSettleMilliseconds: 40
            )
        )
        let anchor = NSRect(x: 804, y: 1_089, width: 40, height: 22)
        defer { controller.close() }

        controller.toggleFromStatusItem(anchorScreenRect: anchor)
        XCTAssertTrue(controller.isVisible)

        // Clicking outside the status item dismisses immediately.
        controller.handleGlobalMouseDown(eventType: .leftMouseDown)
        XCTAssertFalse(controller.isVisible)

        // Clicking the status item immediately afterwards reopens the panel.
        probe.mouseLocation = NSPoint(x: 820, y: 1_098)
        controller.toggleFromStatusItem(anchorScreenRect: anchor)
        XCTAssertTrue(
            controller.isVisible,
            "An outside-click auto-close must not swallow a fast subsequent click on the status item"
        )
    }

    func testMenuBarGlobalMouseDownAndTrackpadTapCloseCleanlyWithoutReopening() {
        let statusRect = NSRect(x: 800, y: 1_084, width: 48, height: 33)
        var probe = PopoverPanelController.EventProbe(
            mouseLocation: NSPoint(x: 820, y: 1_098),
            modifierFlags: [],
            pressedMouseButtons: 1,
            secondsSinceLeftMouseDown: 0.002,
            secondsSinceRightMouseDown: 30,
            secondsSinceKeyDown: 30
        )
        let controller = PopoverPanelController(
            rootView: EmptyView(),
            contentSize: NSSize(width: 360, height: 320),
            statusItemHooks: PopoverPanelController.StatusItemHooks(
                primaryRectOverride: { statusRect },
                eventProbeProvider: { probe },
                clickSettleMilliseconds: 40
            )
        )
        let anchor = NSRect(x: 804, y: 1_089, width: 40, height: 22)
        defer {
            controller.close()
            SystemMonitor.shared.setActivePopoverTab(0)
            AppMemoryManager.shared.setActivePopoverTab(0)
        }

        // Path 1: macOS menu bar host triggers globalMouseDown before NSStatusBarButton action.
        controller.toggleFromStatusItem(anchorScreenRect: anchor)
        XCTAssertTrue(controller.isVisible)

        probe.pressedMouseButtons = 1
        probe.secondsSinceLeftMouseDown = 0.001
        controller.handleGlobalMouseDown(eventType: .leftMouseDown)
        controller.handlePanelDidResignKey(keyWindow: nil)
        controller.handleAppDidResignActive()
        XCTAssertTrue(controller.isVisible, "Panel must stay steady during status-item mouseDown instead of flashing closed")

        probe.pressedMouseButtons = 0
        controller.toggleFromStatusItem(anchorScreenRect: anchor)
        XCTAssertFalse(controller.isVisible, "Status-item mouseUp toggle must close the panel and keep it closed")

        // Path 2: Trackpad tap-to-click / synthetic 0ms tap where pressedMouseButtons is 0 and even stale session age closes cleanly.
        controller.toggleFromStatusItem(anchorScreenRect: anchor)
        XCTAssertTrue(controller.isVisible)

        probe.pressedMouseButtons = 0
        probe.secondsSinceLeftMouseDown = 5.0
        controller.handlePanelDidResignKey(keyWindow: nil)
        controller.handleAppDidResignActive()
        XCTAssertTrue(controller.isVisible, "Zero-hold tap resignKey over status item must defer until NSStatusBarButton toggle runs")

        controller.toggleFromStatusItem(anchorScreenRect: anchor)
        XCTAssertFalse(controller.isVisible, "Tap on status item must close cleanly without reopening")

        // Pointer-anchored panel moves under status item instead of closing.
        controller.toggleCleanupAtPointer()
        XCTAssertTrue(controller.isVisible)

        probe.pressedMouseButtons = 1
        probe.secondsSinceLeftMouseDown = 0.002
        controller.handleGlobalMouseDown(eventType: .leftMouseDown)
        controller.handlePanelDidResignKey(keyWindow: nil)
        probe.pressedMouseButtons = 0
        controller.toggleFromStatusItem(anchorScreenRect: anchor)
        XCTAssertTrue(
            controller.isVisible,
            "Clicking the status item while pointer-anchored must move the panel under the status item"
        )
    }

    func testSlowHoldAndCancelledStatusItemDragOffSettleClosedAndRespectKeyboardShortcut() async {
        let primaryRect = NSRect(x: 800, y: 1_084, width: 48, height: 33)
        let runnerRect = NSRect(x: 740, y: 1_084, width: 44, height: 33)
        var probe = PopoverPanelController.EventProbe(
            mouseLocation: NSPoint(x: 820, y: 1_098),
            modifierFlags: [],
            pressedMouseButtons: 1,
            secondsSinceLeftMouseDown: 0.002,
            secondsSinceRightMouseDown: 20,
            secondsSinceKeyDown: 20
        )
        let controller = PopoverPanelController(
            rootView: EmptyView(),
            contentSize: NSSize(width: 360, height: 320),
            statusItemHooks: PopoverPanelController.StatusItemHooks(
                primaryRectOverride: { primaryRect },
                additionalRectsOverride: { [runnerRect] },
                eventProbeProvider: { probe },
                clickSettleMilliseconds: 40
            )
        )
        let anchor = NSRect(x: 804, y: 1_089, width: 40, height: 22)
        defer { controller.close() }

        // Slow click-and-hold keeps panel alive while held, then drag-off release settles closed without swallowing next open.
        controller.toggleFromStatusItem(anchorScreenRect: anchor)
        XCTAssertTrue(controller.isVisible)

        probe.pressedMouseButtons = 1
        probe.secondsSinceLeftMouseDown = 0.001
        controller.handleGlobalMouseDown(eventType: .leftMouseDown)
        controller.handlePanelDidResignKey(keyWindow: nil)

        try? await Task.sleep(for: .milliseconds(110))
        XCTAssertTrue(controller.isVisible, "Holding mouse button down on status item must not expire while pressed")

        // User drags off the button and releases outside so NSStatusBarButton never fires toggleFromStatusItem.
        probe.mouseLocation = NSPoint(x: 500, y: 600)
        probe.pressedMouseButtons = 0
        try? await Task.sleep(for: .milliseconds(110))
        XCTAssertFalse(controller.isVisible, "Cancelled drag-off status-item click must settle closed after release")

        // Subsequent status-item click opens immediately.
        probe.mouseLocation = NSPoint(x: 820, y: 1_098)
        controller.toggleFromStatusItem(anchorScreenRect: anchor)
        XCTAssertTrue(controller.isVisible)

        // Keyboard shortcut focus loss (e.g. Cmd+Tab) while cursor passively rests over status item dismisses immediately.
        probe.pressedMouseButtons = 0
        probe.secondsSinceLeftMouseDown = 4.0
        probe.secondsSinceKeyDown = 0.005
        controller.handlePanelDidResignKey(keyWindow: nil)
        XCTAssertFalse(controller.isVisible)

        // Control+left-click on Runner status item opens Runner context menu, so popover dismisses immediately.
        probe.secondsSinceKeyDown = 20
        controller.toggleFromStatusItem(anchorScreenRect: anchor)
        XCTAssertTrue(controller.isVisible)
        probe.mouseLocation = NSPoint(x: 760, y: 1_098)
        probe.modifierFlags = [.control]
        controller.handleGlobalMouseDown(eventType: .leftMouseDown, modifierFlags: [.control])
        XCTAssertFalse(controller.isVisible)
    }

    func testReopeningPopoverAfterIdleClearRestoresTrendsImmediately() async {
        let monitor = SystemMonitor.shared
        defer {
            monitor.setPopoverVisible(false)
            monitor.stopMonitoring()
        }

        monitor.setPopoverVisible(true)
        monitor.startMonitoring(interval: 60)

        let deadline = Date().addingTimeInterval(3.0)
        while monitor.trends.cpu.isEmpty && Date() < deadline {
            try? await Task.sleep(for: .milliseconds(25))
        }
        XCTAssertFalse(monitor.trends.cpu.isEmpty, "Initial sample must populate live trends")

        monitor.stopMonitoring()
        monitor.setPopoverVisible(false)
        monitor.clearPopoverOnlyState()
        XCTAssertTrue(monitor.trends.cpu.isEmpty)

        // Reopen before any new background timer tick arrives: frame 0 must already have trends restored.
        monitor.setPopoverVisible(true)
        XCTAssertFalse(
            monitor.trends.cpu.isEmpty,
            "Reopening the popover after idle state purge must restore cached trends synchronously on frame 0"
        )
    }

    func testCleanupReopenWithinIdleGraceWindowPreservesAppsAndResumesPolling() async {
        let service = StubProcessService()
        let manager = makeIsolatedAppMemoryManager(service: service)
        defer { manager.stopMonitoring() }

        manager.setActivePopoverTab(1, interval: 60)
        manager.setPopoverVisible(true, interval: 60)

        let initialDeadline = Date().addingTimeInterval(10.0)
        while !manager.hasCompletedSampleInSession && Date() < initialDeadline {
            try? await Task.sleep(for: .milliseconds(15))
        }
        XCTAssertTrue(manager.hasCompletedSampleInSession)
        XCTAssertEqual(manager.runningApps.count, 1)
        XCTAssertEqual(manager.runningApps.first?.totalMemoryBytes, 512 * 1_024 * 1_024)
        XCTAssertTrue(manager.isActivelyPolling)

        // Close popover (< 1.5 s before idle teardown runs purgePopoverState).
        manager.setPopoverVisible(false)
        XCTAssertFalse(manager.isActivelyPolling)
        XCTAssertEqual(
            manager.runningApps.count,
            1,
            "Closing before idle teardown must retain warm Cleanup rows for instant <1.5s reopen"
        )

        // Reopen within 1.5 s while Cleanup tab remains mounted (no SwiftUI .onAppear fires).
        service.memoryBytes = 768 * 1_024 * 1_024
        let prevRevision = manager.sampleRevision
        manager.setPopoverVisible(true, interval: 60)
        XCTAssertEqual(manager.runningApps.count, 1, "Frame 0 on reopen must never flash 0 apps")
        XCTAssertTrue(manager.isActivelyPolling, "Reopening on Cleanup tab must resume live polling")

        let refreshDeadline = Date().addingTimeInterval(10.0)
        while manager.sampleRevision == prevRevision && Date() < refreshDeadline {
            try? await Task.sleep(for: .milliseconds(15))
        }
        XCTAssertEqual(manager.runningApps.first?.totalMemoryBytes, 768 * 1_024 * 1_024)
    }

    func testOverviewOpenPrewarmsCleanupOnceAndRapidTabTogglesNeverClearApps() async {
        let service = StubProcessService()
        let manager = makeIsolatedAppMemoryManager(service: service)
        defer { manager.stopMonitoring() }

        // Opening on Overview (tab 0) pre-warms one sample without starting a repeating timer.
        manager.setActivePopoverTab(0, interval: 60)
        manager.setPopoverVisible(true, interval: 60)
        XCTAssertFalse(manager.isActivelyPolling, "Overview tab must not run Cleanup's repeating timer")

        let warmDeadline = Date().addingTimeInterval(10.0)
        while !manager.hasCompletedSampleInSession && Date() < warmDeadline {
            try? await Task.sleep(for: .milliseconds(15))
        }
        XCTAssertEqual(manager.runningApps.count, 1, "Pre-warm makes Cleanup tab instant on first switch")
        XCTAssertEqual(service.sampleCallCount, 1)

        // Rapid tab switching (0 -> 1 -> 0 -> 1 -> 0 -> 1) must never wipe runningApps or drop polling.
        for tab in [1, 0, 1, 0, 1] {
            manager.setActivePopoverTab(tab, interval: 60)
            XCTAssertEqual(
                manager.runningApps.count,
                1,
                "Tab switching while popover is open must never clear runningApps to 0"
            )
        }
        XCTAssertTrue(manager.isActivelyPolling)

        // purgePopoverState while visible is a no-op; after close + idle teardown it reclaims everything.
        manager.purgePopoverState()
        XCTAssertEqual(manager.runningApps.count, 1)

        manager.setPopoverVisible(false)
        manager.purgePopoverState()
        XCTAssertTrue(manager.runningApps.isEmpty)
        XCTAssertFalse(manager.hasCompletedSampleInSession)
        XCTAssertFalse(manager.isActivelyPolling)
    }

    func testCleanupExpandMotionProvidesSpringAndGuardsDeferredCollapsePurge() {
        XCTAssertNotNil(CleanupExpandMotion.animation(reduceMotion: false))
        XCTAssertNil(CleanupExpandMotion.animation(reduceMotion: true))
        XCTAssertNotNil(
            PopoverContentView.resolveTabSelectionAnimation(
                isPanelVisible: true,
                reduceMotion: false
            )
        )
        XCTAssertNil(
            PopoverContentView.resolveTabSelectionAnimation(
                isPanelVisible: false,
                reduceMotion: false
            ),
            "Hidden-panel hotkey tab jumps must place the pill directly without an open-time slide"
        )
        XCTAssertNil(
            PopoverContentView.resolveTabSelectionAnimation(
                isPanelVisible: true,
                reduceMotion: true
            )
        )

        XCTAssertTrue(
            CleanupExpandMotion.shouldPurgeCollapsedMembers(
                isExpanded: false,
                currentRevision: 2,
                completedRevision: 2
            )
        )
        XCTAssertFalse(
            CleanupExpandMotion.shouldPurgeCollapsedMembers(
                isExpanded: true,
                currentRevision: 3,
                completedRevision: 2
            ),
            "Stale collapse completion after re-expanding must not wipe cachedMembers"
        )
        XCTAssertFalse(
            CleanupExpandMotion.shouldPurgeCollapsedMembers(
                isExpanded: false,
                currentRevision: 4,
                completedRevision: 2
            ),
            "Stale collapse completion during a newer collapse cycle must not prematurely wipe cachedMembers"
        )
    }
}
