//
//  StatusBarRenderDeduplicationTests.swift
//  LightStatsTests
//

import AppKit
import XCTest
@testable import Light_Stats

@MainActor
final class StatusBarRenderDeduplicationTests: XCTestCase {

    // Retain SettingsManager instances across test methods to avoid the macOS 14 back-deploy
    // @MainActor deinit double-free documented in SettingsDefaultsTests.
    private static var retainedSettings: [SettingsManager] = []

    private func makeSettings() -> SettingsManager {
        let suite = "StatusBarRenderDeduplicationTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defaults.removePersistentDomain(forName: suite)
        let settings = SettingsManager(defaults: defaults)
        Self.retainedSettings.append(settings)
        return settings
    }

    func testIdenticalFormattedReadoutsSkipRedundantImageRender() {
        let settings = makeSettings()
        settings.showLogo = false
        settings.showCPU = true
        settings.showGPU = false
        settings.showMemory = true
        settings.showDisk = false
        settings.showNetwork = false
        settings.showFan = false
        settings.showBattery = false
        settings.showHealth = false

        let button = NSButton(frame: NSRect(x: 0, y: 0, width: 100, height: 22))
        let view = StatusBarView(frame: button.bounds)
        view.attach(to: button)
        let afterAttach = view.renderCount

        let first = StatusBarView.Metrics(
            cpu: 12.1,
            gpu: 10.0,
            memory: 45.2,
            disk: 100_000_000_000,
            upload: 0,
            download: 0,
            fan: nil,
            battery: .noBattery,
            health: .perfect,
            hasFanHardware: false,
            hasBatteryHardware: false
        )
        view.updateValues(metrics: first, settings: settings)
        let afterFirst = view.renderCount
        XCTAssertEqual(afterFirst, afterAttach + 1)

        var sameDisplay = first
        sameDisplay.cpu = 12.4
        sameDisplay.gpu = 99.0
        view.updateValues(metrics: sameDisplay, settings: settings)
        XCTAssertEqual(view.renderCount, afterFirst, "unchanged displayed items must skip redraw")

        var changedCPU = first
        changedCPU.cpu = 38.0
        view.updateValues(metrics: changedCPU, settings: settings)
        XCTAssertEqual(view.renderCount, afterFirst + 1, "changed visible readout must redraw")

        settings.showStatusBarSeparator = true
        view.updateValues(metrics: changedCPU, settings: settings)
        XCTAssertEqual(view.renderCount, afterFirst + 2, "separator toggle must redraw")
    }
}
