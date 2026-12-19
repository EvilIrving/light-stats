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
        let controller = PopoverPanelController(
            rootView: EmptyView(),
            contentSize: NSSize(width: 360, height: 320)
        )
        let anchor = NSRect(x: 800, y: 1_000, width: 48, height: 22)
        defer { controller.close() }

        controller.toggleFromStatusItem(anchorScreenRect: anchor)
        XCTAssertTrue(controller.isVisible)

        // Panel closes due to clicking outside (not on the status item).
        controller.dismiss(reason: .globalMouseDown)
        XCTAssertFalse(controller.isVisible)

        // Clicking the status item immediately (< 250 ms) must reopen the panel.
        controller.toggleFromStatusItem(anchorScreenRect: anchor)
        XCTAssertTrue(
            controller.isVisible,
            "An outside-click auto-close must not swallow a fast subsequent click on the status item"
        )
    }

    func testSlowStatusItemClickStaysClosedWithoutBouncingAndPointerAnchorMovesToStatusItem() async {
        let controller = PopoverPanelController(
            rootView: EmptyView(),
            contentSize: NSSize(width: 360, height: 320)
        )
        let anchor = NSRect(x: 800, y: 1_000, width: 48, height: 22)
        defer {
            controller.close()
            SystemMonitor.shared.setActivePopoverTab(0)
            AppMemoryManager.shared.setActivePopoverTab(0)
        }

        controller.toggleFromStatusItem(anchorScreenRect: anchor)
        XCTAssertTrue(controller.isVisible)

        // Status-item mouseDown arrives while panel is visible, then resignKey dismisses on mouseDown.
        controller.recordStatusItemMouseDown()
        controller.dismiss(reason: .resignKey)
        XCTAssertFalse(controller.isVisible)

        // Hold click past the old 250 ms threshold before mouseUp dispatches toggleFromStatusItem.
        try? await Task.sleep(for: .milliseconds(320))
        controller.toggleFromStatusItem(anchorScreenRect: anchor)
        XCTAssertFalse(
            controller.isVisible,
            "A status-item click held past 250 ms must close cleanly instead of bouncing back open on mouseUp"
        )

        // Next click immediately reopens the panel.
        controller.toggleFromStatusItem(anchorScreenRect: anchor)
        XCTAssertTrue(controller.isVisible)
        controller.close()

        // When summoned at pointer via hotkey, clicking the status item moves it under the status item.
        controller.toggleCleanupAtPointer()
        XCTAssertTrue(controller.isVisible)
        controller.recordStatusItemMouseDown()
        controller.dismiss(reason: .resignKey)
        controller.toggleFromStatusItem(anchorScreenRect: anchor)
        XCTAssertTrue(
            controller.isVisible,
            "Clicking the status item while pointer-anchored must move the panel under the status item"
        )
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

        let initialDeadline = Date().addingTimeInterval(2.0)
        while !manager.hasCompletedSampleInSession && Date() < initialDeadline {
            try? await Task.sleep(for: .milliseconds(15))
        }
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

        let refreshDeadline = Date().addingTimeInterval(2.0)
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

        let warmDeadline = Date().addingTimeInterval(2.0)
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
}
