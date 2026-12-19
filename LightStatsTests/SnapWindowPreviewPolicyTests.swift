//
//  SnapWindowPreviewPolicyTests.swift
//  Light Stats Tests
//

import XCTest
@testable import Light_Stats

/// The window-preview group's gate, per surface.
///
/// Thumbnails and the ⌘Tab switcher ship; the Dock hover preview is still unfinished, so it stays
/// hidden and inert however a stored preference is set. Availability and the user's own switch are
/// two separate questions, and a surface needs both.
final class SnapWindowPreviewPolicyTests: XCTestCase {

    private func configuration(
        dockPreview: Bool = true,
        commandTab: Bool = true,
        trackpadSwitcher: Bool = true
    ) -> SnapConfiguration {
        var configuration = SnapConfiguration.default
        configuration.isDockPreviewEnabled = dockPreview
        configuration.isCommandTabPlusEnabled = commandTab
        configuration.isTrackpadSwitcherEnabled = trackpadSwitcher
        return configuration
    }

    func testTheFinishedSurfacesAreAvailable() {
        XCTAssertTrue(SnapWindowPreviewPolicy.isAvailable(.commandTab))
        XCTAssertTrue(SnapWindowPreviewPolicy.isAvailable(.trackpadSwitcher))
        XCTAssertTrue(
            SnapWindowPreviewPolicy.hasAvailableSurface,
            "the settings group is drawn because at least one surface ships"
        )
    }

    func testTheDockHoverPreviewStaysHiddenAndInert() {
        XCTAssertFalse(SnapWindowPreviewPolicy.isAvailable(.dockPreview))
        XCTAssertFalse(
            SnapWindowPreviewPolicy.isActive(
                .dockPreview,
                configuration: configuration(),
                windowManagementEnabled: true
            ),
            "default-on Dock preview must not start itself while the surface is unfinished"
        )
    }

    func testTheShippingSurfacesFollowTheStoredPreferences() {
        XCTAssertTrue(
            SnapWindowPreviewPolicy.isActive(
                .commandTab, configuration: configuration(), windowManagementEnabled: true
            )
        )
        XCTAssertFalse(
            SnapWindowPreviewPolicy.isActive(
                .commandTab,
                configuration: configuration(commandTab: false),
                windowManagementEnabled: true
            )
        )
        XCTAssertTrue(
            SnapWindowPreviewPolicy.isActive(
                .trackpadSwitcher, configuration: configuration(), windowManagementEnabled: true
            )
        )
        XCTAssertFalse(
            SnapWindowPreviewPolicy.isActive(
                .trackpadSwitcher,
                configuration: configuration(trackpadSwitcher: false),
                windowManagementEnabled: true
            )
        )
    }

    func testAnInjectedAvailabilityOverridesTheShippedGate() {
        let all = configuration()
        for surface in SnapWindowPreviewPolicy.Surface.allCases {
            XCTAssertFalse(
                SnapWindowPreviewPolicy.isActive(
                    surface,
                    configuration: all,
                    windowManagementEnabled: true,
                    available: false
                )
            )
        }
        XCTAssertTrue(
            SnapWindowPreviewPolicy.isActive(
                .dockPreview, configuration: all, windowManagementEnabled: true, available: true
            )
        )
    }

    func testWindowManagementStillOwnsTheWholeGroup() {
        XCTAssertFalse(
            SnapWindowPreviewPolicy.isActive(
                .commandTab, configuration: configuration(), windowManagementEnabled: false
            )
        )
        XCTAssertFalse(
            SnapWindowPreviewPolicy.isActive(
                .trackpadSwitcher, configuration: configuration(), windowManagementEnabled: false
            )
        )
    }
}
