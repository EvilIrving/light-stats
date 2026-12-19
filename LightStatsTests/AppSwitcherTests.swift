//
//  AppSwitcherTests.swift
//  Light Stats Tests
//
//  Full-window grid switcher model: cross-application window ordering, wrapping and bounded
//  horizontal stepping, centered-row vertical navigation, keyboard intents, click shielding,
//  and responsive grid geometry.
//

import CoreGraphics
import XCTest
@testable import Light_Stats

final class AppSwitcherSessionTests: XCTestCase {

    private func item(
        _ processID: pid_t,
        _ title: String,
        isMinimized: Bool = false,
        zOrderRank: Int? = nil
    ) -> WindowPreviewItem {
        WindowPreviewItem(
            id: "\(processID)-\(title)",
            title: title,
            isMinimized: isMinimized,
            isOnScreen: !isMinimized,
            frame: CGRect(x: 0, y: 0, width: 100, height: 100),
            element: AXUIElementCreateSystemWide(),
            processID: processID,
            appName: "App \(processID)",
            bundleIdentifier: "com.example.app\(processID)",
            windowID: nil,
            zOrderRank: zOrderRank
        )
    }

    private func session(groups: [(pid_t, Int)], backwards: Bool = false) -> AppSwitcherSession {
        AppSwitcherSession(
            groups: groups.map { processID, count in
                ApplicationWindowGroup(
                    processID: processID,
                    appName: "App \(processID)",
                    bundleIdentifier: "com.example.app\(processID)",
                    windows: (0..<count).map { item(processID, "w\($0)") }
                )
            },
            backwards: backwards
        )
    }

    func testOpeningSelectsTheSecondWindowInRecencyOrder() {
        let subject = session(groups: [(1, 2), (2, 2)])
        XCTAssertEqual(subject.windows.count, 4)
        XCTAssertEqual(subject.selectedIndex, 1)
        XCTAssertEqual(subject.selectedWindow?.id, "1-w1")

        let single = session(groups: [(1, 1)])
        XCTAssertEqual(single.selectedIndex, 0)
        XCTAssertEqual(single.selectedWindow?.id, "1-w0")
    }

    func testReverseOpeningStartsAtTheLastWindow() {
        let subject = session(groups: [(1, 2), (2, 2)], backwards: true)
        XCTAssertEqual(subject.selectedIndex, 3)
        XCTAssertEqual(subject.selectedWindow?.id, "2-w1")
    }

    func testTrackpadOriginStartsAtCurrentWindowSoSwipeRightSelectsPreviousWindow() {
        var subject = AppSwitcherSession(
            groups: [
                ApplicationWindowGroup(
                    processID: 1,
                    appName: "App 1",
                    bundleIdentifier: "com.example.app1",
                    windows: [item(1, "current", zOrderRank: 0)]
                ),
                ApplicationWindowGroup(
                    processID: 2,
                    appName: "App 2",
                    bundleIdentifier: "com.example.app2",
                    windows: [item(2, "previous", zOrderRank: 1), item(2, "older", zOrderRank: 2)]
                )
            ],
            startsAtCurrentWindow: true
        )
        XCTAssertEqual(subject.selectedIndex, 0)
        XCTAssertEqual(subject.selectedWindow?.id, "1-current")

        XCTAssertTrue(subject.advance(by: 1, wraps: false))
        XCTAssertEqual(subject.selectedIndex, 1)
        XCTAssertEqual(subject.selectedWindow?.id, "2-previous")
    }

    func testEmptyWindowGroupsCannotStartAnEmptySwitcher() {
        let subject = session(groups: [(1, 0), (2, 0)])
        XCTAssertFalse(subject.isShowing)
        XCTAssertNil(subject.selectedWindow)
    }

    func testWrappingAdvanceCyclesAcrossAllWindows() {
        var subject = session(groups: [(1, 2), (2, 2)])
        XCTAssertTrue(subject.advance(by: 1, wraps: true))
        XCTAssertEqual(subject.selectedWindow?.id, "2-w0")
        XCTAssertTrue(subject.advance(by: 2, wraps: true))
        XCTAssertEqual(subject.selectedWindow?.id, "1-w0")
        XCTAssertTrue(subject.advance(by: -1, wraps: true))
        XCTAssertEqual(subject.selectedWindow?.id, "2-w1")
    }

    func testBoundedAdvanceClampsAtEdgesForTrackpadSwipes() {
        var subject = session(groups: [(1, 2), (2, 1)])
        // Starts at index 1 of 3.
        XCTAssertTrue(subject.advance(by: 1, wraps: false))
        XCTAssertEqual(subject.selectedIndex, 2)
        XCTAssertFalse(subject.advance(by: 1, wraps: false), "stops at last tile without wrapping")
        XCTAssertEqual(subject.selectedIndex, 2)

        XCTAssertTrue(subject.advance(by: -5, wraps: false))
        XCTAssertEqual(subject.selectedIndex, 0)
        XCTAssertFalse(subject.advance(by: -1, wraps: false), "stops at first tile without wrapping")
    }

    func testVerticalRowNavigationAlignsWithCenteredTrailingRow() {
        // 6 windows in 4 columns:
        // Row 0: [0, 1, 2, 3] (centers 0.0, 1.0, 2.0, 3.0)
        // Row 1:    [4, 5]    (centers 1.0, 2.0)
        var subject = session(groups: [(1, 6)])
        _ = subject.selectWindow(at: 0)
        XCTAssertTrue(subject.moveRow(by: 1, columns: 4, wraps: false))
        XCTAssertEqual(subject.selectedIndex, 4, "leftmost upper tile lands on left centered tile below")

        _ = subject.selectWindow(at: 3)
        XCTAssertTrue(subject.moveRow(by: 1, columns: 4, wraps: false))
        XCTAssertEqual(subject.selectedIndex, 5, "rightmost upper tile lands on right centered tile below")

        XCTAssertTrue(subject.moveRow(by: -1, columns: 4, wraps: false))
        XCTAssertEqual(subject.selectedIndex, 2, "moving straight up from center 2.0 hits column 2")
    }

    func testPointerSelectionCommitAndCancel() {
        var subject = session(groups: [(1, 2), (2, 2)])
        XCTAssertTrue(subject.selectWindow(at: 2))
        XCTAssertEqual(subject.selectedWindow?.id, "2-w0")
        XCTAssertFalse(subject.selectWindow(at: 99))
        XCTAssertEqual(subject.selectedIndex, 2)

        XCTAssertEqual(subject.commit()?.id, "2-w0")
        XCTAssertFalse(subject.isShowing)
        XCTAssertNil(subject.commit())

        var cancelled = session(groups: [(1, 2)])
        cancelled.cancel()
        XCTAssertFalse(cancelled.isShowing)
        XCTAssertNil(cancelled.commit())
    }
}

final class ApplicationOrderingTests: XCTestCase {

    private func window(
        _ processID: pid_t,
        _ title: String,
        zOrderRank: Int? = nil,
        isMinimized: Bool = false
    ) -> WindowPreviewItem {
        WindowPreviewItem(
            id: "\(processID)-\(title)",
            title: title,
            isMinimized: isMinimized,
            isOnScreen: !isMinimized,
            frame: CGRect(x: 0, y: 0, width: 200, height: 150),
            element: AXUIElementCreateSystemWide(),
            processID: processID,
            appName: "App \(processID)",
            bundleIdentifier: nil,
            windowID: nil,
            zOrderRank: zOrderRank
        )
    }

    private func group(_ processID: pid_t, windows: [WindowPreviewItem] = []) -> ApplicationWindowGroup {
        ApplicationWindowGroup(processID: processID, appName: "A\(processID)", bundleIdentifier: nil, windows: windows)
    }

    func testMostRecentlyUsedComesFirstAndKeepsUnseenApps() {
        let ordered = ApplicationOrdering.mostRecentlyUsed(
            groups: [group(1), group(2), group(3)],
            recency: [3, 1]
        )
        XCTAssertEqual(ordered.map(\.processID), [3, 1, 2])
    }

    func testOrderedWindowsInterleavesMultiWindowAppsByLiveZOrder() {
        // User switched from App 2's window (z=1) to App 1's front window (z=0), while App 1's
        // second window sits way behind (z=7) and App 2 also has a minimized window (z=2).
        let app1 = group(1, windows: [
            window(1, "front", zOrderRank: 0),
            window(1, "buried", zOrderRank: 7)
        ])
        let app2 = group(2, windows: [
            window(2, "previous", zOrderRank: 1),
            window(2, "minimized", zOrderRank: 2, isMinimized: true)
        ])

        let ordered = ApplicationOrdering.orderedWindows(groups: [app2, app1], recency: [1, 2])
        XCTAssertEqual(
            ordered.map(\.id),
            ["1-front", "2-previous", "1-buried", "2-minimized"],
            "index 1 must be the previously active cross-app window rather than App 1's buried sibling"
        )
    }
}

final class AppSwitcherServiceCandidateTests: XCTestCase {

    func testWithoutWindowsThereIsNoSession() {
        let subject = AppSwitcherService()
        XCTAssertNil(subject.candidateSession(backwards: false))

        subject.sessionProvider = { AppSwitcherSession(windows: []) }
        XCTAssertNil(subject.candidateSession(backwards: false))
    }
}

final class AppSwitcherKeyTests: XCTestCase {

    private func intent(
        _ keyCode: Int64,
        command: Bool = true,
        shift: Bool = false,
        showing: Bool,
        origin: AppSwitcherOrigin = .commandTab,
        capturesCommandTab: Bool = true
    ) -> AppSwitcherKey {
        var flags: CGEventFlags = []
        if command { flags.insert(.maskCommand) }
        if shift { flags.insert(.maskShift) }
        return AppSwitcherService.intent(
            keyCode: keyCode,
            flags: flags,
            isShowing: showing,
            origin: origin,
            capturesCommandTab: capturesCommandTab
        )
    }

    func testCommandTabBeginsSessionOnlyWhenCaptureIsEnabled() {
        XCTAssertEqual(intent(48, showing: false), .begin(backwards: false))
        XCTAssertEqual(intent(48, shift: true, showing: false), .begin(backwards: true))
        XCTAssertEqual(intent(48, showing: false, capturesCommandTab: false), .passthrough)
    }

    func testTabWithoutCommandIsIgnoredInCommandTabOrigin() {
        XCTAssertEqual(intent(48, command: false, showing: false), .passthrough)
        XCTAssertEqual(intent(48, command: false, showing: true), .passthrough)
    }

    func testDirectionalArrowsNavigateTwoDimensionalGrid() {
        XCTAssertEqual(intent(123, showing: true), .previous)
        XCTAssertEqual(intent(124, showing: true), .next)
        XCTAssertEqual(intent(126, showing: true), .upRow)
        XCTAssertEqual(intent(125, showing: true), .downRow)
        XCTAssertEqual(intent(125, showing: false), .passthrough)
    }

    func testTrackpadSessionAllowsBareArrowsReturnAndEscape() {
        XCTAssertEqual(intent(124, command: false, showing: true, origin: .trackpad), .next)
        XCTAssertEqual(intent(126, command: false, showing: true, origin: .trackpad), .upRow)
        XCTAssertEqual(intent(36, command: false, showing: true, origin: .trackpad), .confirm)
        XCTAssertEqual(intent(53, command: false, showing: true, origin: .trackpad), .cancel)
    }

    func testUnrelatedKeysPassThroughSoCommandQStillQuits() {
        XCTAssertEqual(intent(12, showing: true), .passthrough)
        XCTAssertEqual(intent(0, showing: true), .passthrough)
    }
}

final class AppSwitcherGridLayoutTests: XCTestCase {

    private let wide = CGSize(width: 1_600, height: 900)
    private let laptop = CGSize(width: 1_024, height: 640)
    private let screenFraction: CGFloat = 0.9

    func testThreeWindowsSitInOneRowAtPreferredTileWidth() {
        let metrics = AppSwitcherGridLayout.metrics(windowCount: 3, available: wide)
        XCTAssertEqual(metrics.columns, 3)
        XCTAssertEqual(metrics.tileSize.width, AppSwitcherGridLayout.preferredTileWidth, accuracy: 0.5)
        XCTAssertEqual(
            metrics.panelSize.width,
            3 * metrics.tileSize.width + 2 * AppSwitcherGridLayout.spacing + AppSwitcherGridLayout.padding * 2,
            accuracy: 0.5
        )
        XCTAssertEqual(
            metrics.panelSize.height,
            metrics.tileSize.height + AppSwitcherGridLayout.padding * 2,
            accuracy: 0.5
        )
    }

    func testRowRangesSplitTrailingRowCleanly() {
        let ranges = AppSwitcherGridLayout.rowRanges(windowCount: 6, columns: 4)
        XCTAssertEqual(ranges, [0..<4, 4..<6])
    }

    func testColumnsStayWithinBoundsAndNeverShrinkAsCountGrows() {
        for available in [wide, laptop] {
            var previous = 0
            for count in 1...80 {
                let metrics = AppSwitcherGridLayout.metrics(windowCount: count, available: available)
                XCTAssertGreaterThanOrEqual(metrics.columns, previous)
                XCTAssertLessThanOrEqual(metrics.columns, AppSwitcherGridLayout.maximumColumns)
                XCTAssertLessThanOrEqual(metrics.panelSize.width, available.width * screenFraction + 0.5)
                XCTAssertLessThanOrEqual(metrics.panelSize.height, available.height * screenFraction + 0.5)
                previous = metrics.columns
            }
        }
    }

    func testTilesPreserveHeaderAndAspectAndScrollOnlyWhenCapped() {
        let display = CGSize(width: 1_512, height: 900)
        let small = AppSwitcherGridLayout.metrics(windowCount: 4, available: display)
        XCTAssertFalse(small.isScrollable)
        XCTAssertEqual(
            small.tileSize.height,
            small.tileSize.width * AppSwitcherGridLayout.tileAspect + AppSwitcherGridLayout.headerHeight,
            accuracy: 0.5
        )

        let huge = AppSwitcherGridLayout.metrics(windowCount: 60, available: display)
        XCTAssertTrue(huge.isScrollable)
        XCTAssertEqual(huge.tileSize.width, AppSwitcherGridLayout.minimumTileWidth, accuracy: 0.5)
        XCTAssertEqual(huge.panelSize.height, display.height * screenFraction, accuracy: 0.5)
    }

    func testPanelFrameStaysClampedInsideScreen() {
        let available = CGRect(x: 0, y: 0, width: 1_512, height: 950)
        let frame = AppSwitcherGridLayout.panelFrame(
            size: CGSize(width: 1_100, height: 420),
            available: available
        )
        XCTAssertGreaterThanOrEqual(frame.minX, available.minX)
        XCTAssertLessThanOrEqual(frame.maxX, available.maxX)
        XCTAssertGreaterThanOrEqual(frame.minY, available.minY)
        XCTAssertLessThanOrEqual(frame.maxY, available.maxY)
    }
}

final class DockPreviewLayoutTests: XCTestCase {

    func testDockPreviewShrinksForManyWindows() {
        let wide = CGSize(width: 1_600, height: 900)
        let metrics = DockPreviewLayout.metrics(windowCount: 20, available: wide)
        XCTAssertGreaterThanOrEqual(metrics.cardSize.width, DockPreviewLayout.minimumCardWidth)
        XCTAssertLessThanOrEqual(metrics.panelSize.width, min(wide.width, DockPreviewLayout.maximumPanelWidth))
        XCTAssertEqual(metrics.visibleWindowCount + metrics.overflowCount, 20)
    }
}

final class ScreenRecordingAuthorizationTests: XCTestCase {

    func testThreeStateAuthorizationResolution() {
        XCTAssertEqual(
            ScreenRecordingAuthorization.resolve(isGranted: true, hasRequestedThisSession: false),
            .authorized
        )
        XCTAssertEqual(
            ScreenRecordingAuthorization.resolve(isGranted: false, hasRequestedThisSession: false),
            .denied
        )
        XCTAssertEqual(
            ScreenRecordingAuthorization.resolve(isGranted: false, hasRequestedThisSession: true),
            .requiresRestart
        )
        XCTAssertEqual(
            ScreenRecordingAuthorization.resolve(isGranted: true, hasRequestedThisSession: true),
            .authorized
        )
    }
}

final class WindowThumbnailSizingTests: XCTestCase {

    func testPixelWidthSupportsRetinaTilesAndClampsRunawayRequests() {
        XCTAssertEqual(WindowThumbnailService.pixelWidth(for: 40), 120)
        XCTAssertEqual(WindowThumbnailService.pixelWidth(for: 512), 512)
        XCTAssertEqual(WindowThumbnailService.pixelWidth(for: 4_000), 960)
    }

    func testHeightPreservesAspectRatioAndClampsExtremes() {
        XCTAssertEqual(WindowThumbnailService.pixelHeight(for: CGSize(width: 800, height: 600), width: 400), 300)
        XCTAssertEqual(WindowThumbnailService.pixelHeight(for: CGSize(width: 600, height: 900), width: 400), 600)
        XCTAssertGreaterThan(WindowThumbnailService.pixelHeight(for: .zero, width: 400), 0)
        XCTAssertLessThanOrEqual(
            WindowThumbnailService.pixelHeight(for: CGSize(width: 100, height: 10_000), width: 400),
            1_200
        )
        XCTAssertGreaterThanOrEqual(
            WindowThumbnailService.pixelHeight(for: CGSize(width: 10_000, height: 10), width: 400),
            80
        )
    }
}

final class AppSwitcherClickShieldTests: XCTestCase {

    private let panel = CGRect(x: 100, y: 100, width: 400, height: 200)

    func testClickShieldBehavior() {
        XCTAssertFalse(
            AppSwitcherService.swallowsClick(isShowing: false, panelFrame: panel, point: CGPoint(x: 900, y: 900))
        )
        XCTAssertFalse(
            AppSwitcherService.swallowsClick(isShowing: true, panelFrame: nil, point: CGPoint(x: 0, y: 0))
        )
        XCTAssertFalse(
            AppSwitcherService.swallowsClick(isShowing: true, panelFrame: panel, point: CGPoint(x: 200, y: 150))
        )
        XCTAssertTrue(
            AppSwitcherService.swallowsClick(isShowing: true, panelFrame: panel, point: CGPoint(x: 99, y: 150))
        )
        XCTAssertTrue(
            AppSwitcherService.swallowsClick(isShowing: true, panelFrame: panel, point: CGPoint(x: 501, y: 150))
        )
    }
}
