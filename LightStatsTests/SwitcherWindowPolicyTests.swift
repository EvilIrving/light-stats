//
//  SwitcherWindowPolicyTests.swift
//  Light Stats Tests
//

import ApplicationServices
import CoreGraphics
import XCTest
@testable import Light_Stats

final class SwitcherWindowPolicyTests: XCTestCase {

    private func makeCandidate(
        role: String? = "AXWindow",
        subrole: String? = "AXStandardWindow",
        title: String = "Workspace",
        frame: CGRect? = CGRect(x: 0, y: 0, width: 900, height: 600),
        isMinimized: Bool = false,
        isFullScreen: Bool = false,
        isModal: Bool = false,
        isAppHidden: Bool = false,
        windowID: CGWindowID? = 101,
        isOnScreenInServer: Bool? = true,
        isOnInactiveSpace: Bool = false
    ) -> SwitcherWindowPolicy.AXCandidate {
        SwitcherWindowPolicy.AXCandidate(
            role: role,
            subrole: subrole,
            title: title,
            frame: frame,
            isMinimized: isMinimized,
            isFullScreen: isFullScreen,
            isModal: isModal,
            isAppHidden: isAppHidden,
            windowID: windowID,
            isOnScreenInServer: isOnScreenInServer,
            isOnInactiveSpace: isOnInactiveSpace
        )
    }

    func testIncludesStandardDocumentAndFullScreenWorkspaceWindows() {
        XCTAssertTrue(
            SwitcherWindowPolicy.shouldInclude(
                makeCandidate(subrole: "AXStandardWindow"),
                appHasPrimaryWindow: true,
                bundleIdentifier: "com.google.Chrome",
                executableName: "Google Chrome",
                userExclusions: []
            )
        )
        XCTAssertTrue(
            SwitcherWindowPolicy.shouldInclude(
                makeCandidate(subrole: "AXDocumentWindow"),
                appHasPrimaryWindow: true,
                bundleIdentifier: "com.apple.TextEdit",
                executableName: "TextEdit",
                userExclusions: []
            )
        )
        XCTAssertTrue(
            SwitcherWindowPolicy.shouldInclude(
                makeCandidate(frame: nil, isFullScreen: true),
                appHasPrimaryWindow: true,
                bundleIdentifier: "com.apple.dt.Xcode",
                executableName: "Xcode",
                userExclusions: []
            )
        )
    }

    func testExcludesFloatingPalettesTinyStripsAttachedModalsAndOrderedOutGhosts() {
        // Floating tool palette
        XCTAssertFalse(
            SwitcherWindowPolicy.shouldInclude(
                makeCandidate(subrole: "AXFloatingWindow"),
                appHasPrimaryWindow: true,
                bundleIdentifier: "com.figma.Desktop",
                executableName: "Figma",
                userExclusions: []
            )
        )
        // Thin toolbar / find-bar strip (1226x87)
        XCTAssertFalse(
            SwitcherWindowPolicy.shouldInclude(
                makeCandidate(frame: CGRect(x: 0, y: 0, width: 1_226, height: 87)),
                appHasPrimaryWindow: true,
                bundleIdentifier: "com.google.Chrome",
                executableName: "Google Chrome",
                userExclusions: []
            )
        )
        // Attached modal Save/Open sheet when parent primary window already exists
        XCTAssertFalse(
            SwitcherWindowPolicy.shouldInclude(
                makeCandidate(subrole: "AXDialog", isModal: true),
                appHasPrimaryWindow: true,
                bundleIdentifier: "com.apple.TextEdit",
                executableName: "TextEdit",
                userExclusions: []
            )
        )
        // Ordered-out closed ghost window on active Space
        XCTAssertFalse(
            SwitcherWindowPolicy.shouldInclude(
                makeCandidate(
                    title: "What's New in Xcode",
                    isMinimized: false,
                    isAppHidden: false,
                    isOnScreenInServer: false,
                    isOnInactiveSpace: false
                ),
                appHasPrimaryWindow: true,
                bundleIdentifier: "com.apple.dt.Xcode",
                executableName: "Xcode",
                userExclusions: []
            )
        )
        // Same window when genuinely mapped onto another Desktop Space IS included
        XCTAssertTrue(
            SwitcherWindowPolicy.shouldInclude(
                makeCandidate(
                    title: "文稿",
                    isMinimized: false,
                    isAppHidden: false,
                    isOnScreenInServer: false,
                    isOnInactiveSpace: true
                ),
                appHasPrimaryWindow: true,
                bundleIdentifier: "com.apple.finder",
                executableName: "Finder",
                userExclusions: []
            )
        )
    }

    func testIntraAppSideBySideAndCrossSpacePerWindowRecencyOrdering() {
        func win(_ pid: pid_t, _ wid: CGWindowID, _ title: String, zOrder: Int?, onScreen: Bool = true) -> WindowPreviewItem {
            WindowPreviewItem(
                id: "\(pid):window:\(wid)",
                title: title,
                isMinimized: false,
                isOnScreen: onScreen,
                frame: CGRect(x: 0, y: 0, width: 800, height: 600),
                element: AXUIElementCreateSystemWide(),
                processID: pid,
                appName: "App \(pid)",
                bundleIdentifier: nil,
                windowID: wid,
                zOrderRank: zOrder
            )
        }

        // Frontmost IDE (pid 1) has Left Window (listed first by X coordinate, z=2) and Right Window
        // (currently focused, z=0). Finder (pid 2) has "下载" on current Space (z=1) and "文稿" on Space 2 (z=nil),
        // where the user just came from Space 2's "文稿" (wid=202) before focusing Right Window (wid=102).
        let ideGroup = ApplicationWindowGroup(
            processID: 1,
            appName: "IDE",
            bundleIdentifier: nil,
            windows: [
                win(1, 101, "Left Repo", zOrder: 2),
                win(1, 102, "Right Repo", zOrder: 0)
            ]
        )
        let finderGroup = ApplicationWindowGroup(
            processID: 2,
            appName: "Finder",
            bundleIdentifier: nil,
            windows: [
                win(2, 201, "下载", zOrder: 1, onScreen: true),
                win(2, 202, "文稿", zOrder: nil, onScreen: false)
            ]
        )

        let ordered = ApplicationOrdering.orderedWindows(
            groups: [finderGroup, ideGroup],
            recency: [1, 2],
            windowRecency: [102, 202]
        )
        XCTAssertEqual(
            ordered.map(\.title),
            ["Right Repo", "文稿", "下载", "Left Repo"],
            "Focused side-by-side window sits at 0, Space-2 window at 1, sibling intra-app window remains switchable"
        )
    }

    func testSameTitledWindowsAcrossSpacesBothSurviveMergeWhileClosedSameFrameGhostDrops() {
        let app = WindowPreviewMerge.Application(
            processID: 500,
            appName: "Chrome",
            bundleIdentifier: "com.google.Chrome",
            element: AXUIElementCreateApplication(500)
        )
        let activeNewTab = WindowPreviewItem(
            id: "500:window:10",
            title: "New Tab",
            isMinimized: false,
            isOnScreen: true,
            frame: CGRect(x: 100, y: 100, width: 1_200, height: 800),
            element: AXUIElementCreateApplication(500),
            processID: 500,
            appName: "Chrome",
            bundleIdentifier: "com.google.Chrome",
            windowID: 10
        )
        let serverEntries = [
            WindowServerInventory.Entry(
                windowID: 10, processID: 500,
                bounds: CGRect(x: 100, y: 100, width: 1_200, height: 800),
                title: "New Tab", layer: 0, alpha: 1, isOnScreen: true, ownerName: "Chrome"
            ),
            // Distinct Chrome window on Space 2 carrying the same "New Tab" title
            WindowServerInventory.Entry(
                windowID: 20, processID: 500,
                bounds: CGRect(x: 140, y: 120, width: 1_200, height: 800),
                title: "New Tab", layer: 0, alpha: 1, isOnScreen: false, ownerName: "Chrome"
            ),
            // Closed cached window at the same 1200x800 frame when the app has zero native AXTabButtons
            WindowServerInventory.Entry(
                windowID: 30, processID: 500,
                bounds: CGRect(x: 100, y: 100, width: 1_200, height: 800),
                title: "Old Closed Window", layer: 0, alpha: 1, isOnScreen: false, ownerName: "Chrome"
            )
        ]

        let merged = WindowPreviewMerge.items(
            accessibility: [activeNewTab],
            serverWindows: serverEntries,
            inactiveSpaceWindowIDs: [20],
            application: app,
            knownTabTitles: []
        )
        XCTAssertEqual(merged.map(\.windowID), [10, 20])
    }
}
