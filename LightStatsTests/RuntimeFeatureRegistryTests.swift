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

    func testRegistryRefCountsSuspensionReasonsAndReportsHealth() {
        let registry = RuntimeFeatureRegistry(publishesGlobalSnapshot: false)
        var suspendedTransitions: [Bool] = []
        var activatedPIDs: [pid_t] = []
        var screenChanges = 0

        registry.register(ClosureRuntimeFeature(
            id: "tap",
            isRunning: { true },
            health: { .running },
            startOrSync: {},
            setSuspended: { suspendedTransitions.append($0) },
            handleApplicationActivated: { activatedPIDs.append($0) },
            handleScreenParametersChanged: { screenChanges += 1 },
            stop: {}
        ))
        registry.register(ClosureRuntimeFeature(
            id: "broken",
            isRunning: { false },
            health: { .degraded(reason: "permissionMissing") },
            startOrSync: {},
            stop: {}
        ))
        registry.register(ClosureRuntimeFeature(
            id: "keepAwake",
            isRunning: { true },
            health: { .running },
            startOrSync: {},
            stop: {}
        ))

        XCTAssertEqual(
            registry.healthLabelSnapshot(),
            ["tap": "running", "broken": "degraded:permissionMissing", "keepAwake": "running"]
        )

        registry.setSuspended(true, reason: "cleaningMode")
        registry.setSuspended(true, reason: "finderFilePanel")
        XCTAssertEqual(suspendedTransitions, [true], "重叠挂起原因只应触发一次挂起广播")
        XCTAssertEqual(registry.healthSnapshot()["tap"], .suspended)
        XCTAssertEqual(
            registry.healthSnapshot()["keepAwake"],
            .running,
            "不支持挂起的常驻能力在输入挂起期间仍应报告 running"
        )

        registry.setSuspended(false, reason: "cleaningMode")
        XCTAssertTrue(registry.isSuspended, "仍有其它挂起原因时不得提前恢复")
        XCTAssertEqual(suspendedTransitions, [true])

        registry.setSuspended(false, reason: "finderFilePanel")
        XCTAssertFalse(registry.isSuspended)
        XCTAssertEqual(suspendedTransitions, [true, false])
        XCTAssertEqual(registry.healthSnapshot()["tap"], .running)

        registry.setSuspended(true, reason: "cleaningMode")
        registry.stopAll()
        XCTAssertFalse(registry.isSuspended)
        XCTAssertEqual(suspendedTransitions, [true, false, true, false], "stopAll 必须先解除挂起再停止，避免重启后残留挂起态")

        registry.handleApplicationActivated(1234)
        registry.handleScreenParametersChanged()
        XCTAssertEqual(activatedPIDs, [1234])
        XCTAssertEqual(screenChanges, 1)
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
