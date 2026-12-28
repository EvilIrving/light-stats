//
//  PermissionPaneTests.swift
//  Light Stats
//

import XCTest
@testable import Light_Stats

/// Each Privacy pane is one value: its deep link, its name in the card's sentence, and the System
/// Settings window owners it can appear under.
///
/// The deep link is the fragile part — Apple renames the pane's *title* between releases ("Screen
/// Recording" became "Screen & System Audio Recording") while the `?Privacy_…` anchor has stayed
/// put. A typo here sends the user to the wrong pane and the card then points at a list that does not
/// exist, which is exactly the dead end this feature replaced.
final class PermissionPaneTests: XCTestCase {

    func testAccessibilityPaneOpensTheAccessibilityList() {
        XCTAssertEqual(
            PermissionPane.accessibility.settingsURLString,
            "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility"
        )
        XCTAssertNotNil(PermissionPane.accessibility.url)
    }

    func testScreenRecordingPaneOpensTheCaptureList() {
        XCTAssertEqual(
            PermissionPane.screenRecording.settingsURLString,
            "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture"
        )
        XCTAssertNotNil(PermissionPane.screenRecording.url)
    }

    func testFinderExtensionPaneTargetsExtensionPointWithLoginItemsFallback() {
        XCTAssertEqual(
            PermissionPane.finderExtension.settingsURLString,
            "x-apple.systempreferences:com.apple.ExtensionsPreferences?extensionPointIdentifier=com.apple.fileprovider-nonui"
        )
        XCTAssertEqual(
            PermissionPane.finderExtension.fallbackSettingsURLString,
            "x-apple.systempreferences:com.apple.LoginItems-Settings.extension"
        )
        XCTAssertEqual(PermissionPane.finderExtension.action(osMajorVersion: 27), .toggleExtension)
        XCTAssertEqual(PermissionPane.accessibility.action(osMajorVersion: 26), .dragAppToList)
        XCTAssertEqual(PermissionPane.accessibility.action(osMajorVersion: 27), .inspectOrAddApp)
        XCTAssertEqual(PermissionPane.screenRecording.action(osMajorVersion: 26), .dragAppToList)
        XCTAssertEqual(PermissionPane.screenRecording.action(osMajorVersion: 27), .toggleOrAddApp)
        XCTAssertTrue(PermissionGuideAction.dragAppToList.usesDraggableAppIcon)
        XCTAssertTrue(PermissionGuideAction.inspectOrAddApp.usesDraggableAppIcon)
        XCTAssertTrue(PermissionGuideAction.toggleOrAddApp.usesDraggableAppIcon)
        XCTAssertFalse(PermissionGuideAction.toggleExtension.usesDraggableAppIcon)
        XCTAssertEqual(
            PermissionPane.accessibility.notGrantedToastKey(osMajorVersion: 26),
            "permission.guide.notGranted"
        )
        XCTAssertEqual(
            PermissionPane.accessibility.notGrantedToastKey(osMajorVersion: 27),
            "permission.guide.accessibility.macos27.notGranted"
        )
        XCTAssertEqual(
            PermissionPane.screenRecording.notGrantedToastKey(osMajorVersion: 27),
            "permission.guide.screenRecording.macos27.notGranted"
        )
        XCTAssertEqual(
            PermissionPane.finderExtension.notGrantedToastKey(osMajorVersion: 27),
            "permission.guide.extension.notGranted"
        )
        XCTAssertGreaterThan(PermissionPane.finderExtension.pollInterval, PermissionPane.accessibility.pollInterval)

        let macos15URLs = PermissionPane.finderExtension.preferredSettingsURLs(osMajorVersion: 15).map(\.absoluteString)
        XCTAssertEqual(macos15URLs.first, PermissionPane.finderExtension.settingsURLString)
        XCTAssertEqual(macos15URLs.last, PermissionPane.finderExtension.fallbackSettingsURLString)

        let macos14URLs = PermissionPane.finderExtension.preferredSettingsURLs(osMajorVersion: 14).map(\.absoluteString)
        XCTAssertEqual(macos14URLs.first, PermissionPane.finderExtension.fallbackSettingsURLString)
    }

    func testPanesHaveDistinctNamesForTheCardSentence() {
        for major in [14, 15, 26, 27] {
            let keys = PermissionPane.allCases.map { $0.displayNameKey(osMajorVersion: major) }
            XCTAssertEqual(Set(keys).count, PermissionPane.allCases.count)
            XCTAssertFalse(keys.contains(where: \.isEmpty))
        }
        XCTAssertEqual(
            PermissionPane.accessibility.displayNameKey(osMajorVersion: 26),
            "permission.guide.pane.accessibility"
        )
        XCTAssertEqual(
            PermissionPane.accessibility.displayNameKey(osMajorVersion: 27),
            "permission.guide.pane.accessibility.macos27"
        )
        XCTAssertEqual(
            PermissionPane.screenRecording.displayNameKey(osMajorVersion: 14),
            "permission.guide.pane.screenRecording"
        )
        XCTAssertEqual(
            PermissionPane.screenRecording.displayNameKey(osMajorVersion: 15),
            "permission.guide.pane.screenRecording.macos27"
        )
        XCTAssertEqual(
            PermissionPane.screenRecording.displayNameKey(osMajorVersion: 27),
            "permission.guide.pane.screenRecording.macos27"
        )
        XCTAssertEqual(
            PermissionPane.finderExtension.displayNameKey(osMajorVersion: 14),
            "permission.guide.pane.finderExtension"
        )
        XCTAssertEqual(
            PermissionPane.finderExtension.displayNameKey(osMajorVersion: 27),
            "permission.guide.pane.finderExtension"
        )
        XCTAssertEqual(
            PermissionPane.accessibilityRequiredTitleKey(osMajorVersion: 27),
            "settings.snap.permission.title.macos27"
        )
    }

    func testRawValueRoundTripsSoALaunchArgumentCanNameAPane() {
        for pane in PermissionPane.allCases {
            XCTAssertEqual(PermissionPane(rawValue: pane.rawValue), pane)
        }
        XCTAssertEqual(PermissionPane(rawValue: "screenRecording"), .screenRecording)
        XCTAssertEqual(PermissionPane(rawValue: "finderExtension"), .finderExtension)
        XCTAssertNil(PermissionPane(rawValue: "microphone"))
    }

    func testBothSystemSettingsOwnerNamesAreAccepted() {
        XCTAssertTrue(PermissionPane.isSettingsOwner("System Settings"))
        XCTAssertTrue(PermissionPane.isSettingsOwner("System Preferences"),
                      "the pre-Ventura shell must still be recognised, or the card never docks")
    }

    func testAnotherApplicationIsNotTheSettingsWindow() {
        XCTAssertFalse(PermissionPane.isSettingsOwner("Finder"))
        XCTAssertFalse(PermissionPane.isSettingsOwner("System Settings Helper"))
        XCTAssertFalse(PermissionPane.isSettingsOwner(""))
    }
}
