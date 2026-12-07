import AppKit
import XCTest
@testable import Light_Stats

@MainActor
final class SettingsWindowOpenerTests: XCTestCase {

    private final class TargetSpy: NSObject {
        var triggerCount = 0

        @objc func handleSettings(_ sender: Any?) {
            triggerCount += 1
        }
    }

    func testPerformMainMenuSettingsActionTriggersCommandCommaItemOnly() {
        let spy = TargetSpy()
        let mainMenu = NSMenu()
        let appMenuItem = NSMenuItem()
        let appSubmenu = NSMenu()

        let plainComma = NSMenuItem(title: "Other", action: #selector(TargetSpy.handleSettings(_:)), keyEquivalent: ",")
        plainComma.target = spy
        plainComma.keyEquivalentModifierMask = []

        let settingsItem = NSMenuItem(title: "Settings…", action: #selector(TargetSpy.handleSettings(_:)), keyEquivalent: ",")
        settingsItem.target = spy
        settingsItem.keyEquivalentModifierMask = [.command]

        appSubmenu.addItem(plainComma)
        appSubmenu.addItem(settingsItem)
        appMenuItem.submenu = appSubmenu
        mainMenu.addItem(appMenuItem)

        XCTAssertEqual(SettingsWindowOpener.settingsMenuItem(in: mainMenu)?.index, 1)
        XCTAssertTrue(SettingsWindowOpener.performMainMenuSettingsAction(in: mainMenu))
        XCTAssertEqual(spy.triggerCount, 1)
    }

    func testHostAppMainMenuExposesCommandCommaSettingsItemAtLaunch() {
        XCTAssertNotNil(SettingsWindowOpener.settingsMenuItem(in: NSApp.mainMenu))
    }
}
