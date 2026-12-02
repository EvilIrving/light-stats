//
//  RuntimeFeatureRegistryTests.swift
//  LightStatsTests
//

import Foundation
import XCTest
@testable import Light_Stats

@MainActor
final class RuntimeFeatureRegistryTests: XCTestCase {

    private static var retainedSettings: [SettingsManager] = []

    func testRegistryStartsActivatesAndStopsFeaturesInOrder() {
        let registry = RuntimeFeatureRegistry(publishesGlobalSnapshot: false)
        var events: [String] = []
        var firstRunning = false
        var secondRunning = false

        registry.register(ClosureRuntimeFeature(
            id: "alpha",
            isRunning: { firstRunning },
            startOrSync: {
                firstRunning = true
                events.append("start:alpha")
            },
            handleAppDidBecomeActive: { events.append("active:alpha") },
            stop: {
                firstRunning = false
                events.append("stop:alpha")
            }
        ))
        registry.register(ClosureRuntimeFeature(
            id: "beta",
            isRunning: { secondRunning },
            startOrSync: {
                secondRunning = true
                events.append("start:beta")
            },
            handleAppDidBecomeActive: { events.append("active:beta") },
            stop: {
                secondRunning = false
                events.append("stop:beta")
            }
        ))

        registry.startAll()
        XCTAssertEqual(registry.statusSnapshot(), ["alpha": true, "beta": true])

        registry.handleAppDidBecomeActive()
        registry.stopAll()
        XCTAssertEqual(registry.statusSnapshot(), ["alpha": false, "beta": false])
        XCTAssertEqual(
            events,
            ["start:alpha", "start:beta", "active:alpha", "active:beta", "stop:beta", "stop:alpha"]
        )
    }

    func testPopoverSettingsSliceTracksOnlyPopoverDomainKeys() {
        let suite = "RuntimeFeatureRegistryTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defaults.removePersistentDomain(forName: suite)
        let settings = SettingsManager(defaults: defaults)
        Self.retainedSettings.append(settings)

        let slice = settings.popoverSettingsSlice()
        XCTAssertEqual(slice.keepAwakeEnabled, settings.keepAwakeEnabled)

        settings.keepAwakeEnabled = true
        XCTAssertTrue(slice.keepAwakeEnabled)

        settings.temperatureUnit = .fahrenheit
        XCTAssertEqual(slice.temperatureUnit, .fahrenheit)

        settings.setAIProviderEnabled(.opencodego, true)
        XCTAssertTrue(slice.enabledAIProviders.contains(.opencodego))
    }
}
