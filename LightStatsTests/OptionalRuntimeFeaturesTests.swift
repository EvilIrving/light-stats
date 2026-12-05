//
//  OptionalRuntimeFeaturesTests.swift
//  LightStatsTests
//
//  Pins observable lifecycle, health reporting, suspension forwarding, callback wiring,
//  and preference reactivity for the extracted optional runtime feature coordinators.
//

import AppKit
import Foundation
import XCTest
@testable import Light_Stats

@MainActor
private final class FakeScrollReversingService: ScrollReversing {
    var hasPermission = true
    var shouldStartSucceed = true

    private(set) var isRunning = false
    private(set) var startCallCount = 0
    private(set) var stopCallCount = 0
    private(set) var lastConfig: ScrollConfig?
    private(set) var suspendedStates: [Bool] = []
    private(set) var permissionPromptFlags: [Bool] = []

    func checkPermission(promptIfNeeded: Bool) -> Bool {
        permissionPromptFlags.append(promptIfNeeded)
        return hasPermission
    }

    func start() -> Bool {
        startCallCount += 1
        guard shouldStartSucceed else { return false }
        isRunning = true
        return true
    }

    func stop() {
        stopCallCount += 1
        isRunning = false
    }

    func setSuspended(_ suspended: Bool) {
        suspendedStates.append(suspended)
    }

    func updateConfig(_ config: ScrollConfig) {
        lastConfig = config
    }
}

@MainActor
private final class FakePanelHotKeyService: PanelHotKeyControlling {
    var shouldStartSucceed = true

    private(set) var isRunning = false
    var onPressed: (() -> Void)?
    private(set) var registeredHotKey: PanelHotKey?
    private(set) var startCallCount = 0
    private(set) var stopCallCount = 0
    private(set) var suspendedStates: [Bool] = []

    func start(hotKey: PanelHotKey) -> Bool {
        startCallCount += 1
        guard shouldStartSucceed else {
            isRunning = false
            registeredHotKey = nil
            return false
        }
        isRunning = true
        registeredHotKey = hotKey
        return true
    }

    func stop() {
        stopCallCount += 1
        isRunning = false
        registeredHotKey = nil
    }

    func setSuspended(_ suspended: Bool) {
        suspendedStates.append(suspended)
    }

    func simulatePress() {
        onPressed?()
    }
}

@MainActor
final class OptionalRuntimeFeaturesTests: XCTestCase {

    /// Retain isolated SettingsManager instances for the test process lifetime so
    /// `@MainActor` deinit on macOS 14.x does not trip the Swift Concurrency runtime
    /// double-free, and so `SettingsManager.shared` is never mutated.
    private static var retainedSettings: [SettingsManager] = []

    private var createdSuites: [String] = []

    override func tearDown() {
        for suite in createdSuites {
            UserDefaults(suiteName: suite)?.removePersistentDomain(forName: suite)
        }
        createdSuites.removeAll()
        super.tearDown()
    }

    private func makeIsolatedSettings() -> SettingsManager {
        let suite = "OptionalRuntimeFeaturesTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defaults.removePersistentDomain(forName: suite)
        createdSuites.append(suite)
        let settings = SettingsManager(defaults: defaults)
        Self.retainedSettings.append(settings)
        return settings
    }

    private func drainMainQueue() async {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            DispatchQueue.main.async {
                continuation.resume()
            }
        }
    }

    // MARK: - ScrollDirectionFeature

    func testScrollDirectionInactiveWhenAllActivatingOptionsDisabled() {
        let settings = makeIsolatedSettings()
        settings.scrollStepMultiplier = 2.0
        settings.scrollLines = 5
        settings.scrollIncludeTrackpad = true

        let service = FakeScrollReversingService()
        let feature = ScrollDirectionFeature(settings: settings, service: service)

        XCTAssertEqual(feature.id, "scrollDirection")
        feature.startOrSync()

        XCTAssertFalse(feature.isRunning)
        XCTAssertEqual(feature.health, .inactive)
        XCTAssertEqual(service.startCallCount, 0)

        feature.handleAppDidBecomeActive()
        XCTAssertFalse(feature.isRunning)
        XCTAssertEqual(feature.health, .inactive)
        XCTAssertEqual(service.startCallCount, 0)
    }

    func testScrollDirectionStartsWithConfiguredOptionsAndStopsCleanly() {
        let settings = makeIsolatedSettings()
        settings.scrollReverseEnabled = true
        settings.scrollReverseHorizontalEnabled = true
        settings.scrollStepMultiplier = 1.5
        settings.scrollDisableAcceleration = true
        settings.scrollLines = 6
        settings.scrollIncludeTrackpad = true

        let service = FakeScrollReversingService()
        let feature = ScrollDirectionFeature(settings: settings, service: service)

        feature.startOrSync()

        XCTAssertTrue(feature.isRunning)
        XCTAssertEqual(feature.health, .running)
        XCTAssertEqual(
            service.lastConfig,
            ScrollConfig(
                reverseVertical: true,
                reverseHorizontal: true,
                stepMultiplier: 1.5,
                disableAcceleration: true,
                scrollLines: 6,
                includeTrackpad: true
            )
        )

        feature.stop()
        XCTAssertFalse(feature.isRunning)
        XCTAssertFalse(service.isRunning)
    }

    func testScrollDirectionDegradesOnTapStartFailureAndRecoversOnAppDidBecomeActive() {
        let settings = makeIsolatedSettings()
        settings.scrollReverseEnabled = true

        let service = FakeScrollReversingService()
        service.hasPermission = true
        service.shouldStartSucceed = false
        let feature = ScrollDirectionFeature(settings: settings, service: service)

        feature.startOrSync()

        XCTAssertFalse(feature.isRunning)
        XCTAssertEqual(feature.health, .degraded(reason: "tapStartFailed"))
        XCTAssertTrue(service.permissionPromptFlags.allSatisfy { !$0 })

        service.shouldStartSucceed = true
        feature.handleAppDidBecomeActive()

        XCTAssertTrue(feature.isRunning)
        XCTAssertEqual(feature.health, .running)

        let startsAfterRecovery = service.startCallCount
        feature.handleAppDidBecomeActive()
        XCTAssertEqual(service.startCallCount, startsAfterRecovery, "Active retry must not restart an already running tap")
    }

    func testScrollDirectionReportsAccessibilityMissingWithoutPrompting() {
        let settings = makeIsolatedSettings()
        settings.scrollDisableAcceleration = true

        let service = FakeScrollReversingService()
        service.hasPermission = false
        service.shouldStartSucceed = false
        let feature = ScrollDirectionFeature(settings: settings, service: service)

        feature.handleAppDidBecomeActive()

        XCTAssertFalse(feature.isRunning)
        XCTAssertEqual(feature.health, .degraded(reason: "accessibilityMissing"))
        XCTAssertEqual(service.permissionPromptFlags, [false])
    }

    func testScrollDirectionForwardsSuspensionAndReactsToPreferenceUpdates() async {
        let settings = makeIsolatedSettings()
        let service = FakeScrollReversingService()
        let feature = ScrollDirectionFeature(settings: settings, service: service)

        feature.startOrSync()
        XCTAssertFalse(feature.isRunning)
        XCTAssertEqual(feature.health, .inactive)

        settings.scrollReverseHorizontalEnabled = true
        await drainMainQueue()
        XCTAssertTrue(feature.isRunning)
        XCTAssertEqual(feature.health, .running)
        XCTAssertEqual(service.lastConfig?.reverseHorizontal, true)
        XCTAssertEqual(service.startCallCount, 1)

        settings.scrollStepMultiplier = 2.0
        await drainMainQueue()
        XCTAssertEqual(service.lastConfig?.stepMultiplier, 2.0)
        XCTAssertEqual(service.startCallCount, 1, "Parameter changes should hot-update config without restarting the tap")

        feature.setSuspended(true)
        feature.setSuspended(false)
        XCTAssertEqual(service.suspendedStates, [true, false])

        settings.scrollReverseHorizontalEnabled = false
        await drainMainQueue()
        XCTAssertFalse(feature.isRunning)
        XCTAssertEqual(feature.health, .inactive)
    }

    // MARK: - CleanupHotKeyFeature

    func testCleanupHotKeyInactiveWhenDisabled() {
        let settings = makeIsolatedSettings()
        let service = FakePanelHotKeyService()
        let feature = CleanupHotKeyFeature(settings: settings, service: service, onPressed: {})

        XCTAssertEqual(feature.id, "cleanupPanelHotKey")
        feature.startOrSync()

        XCTAssertFalse(feature.isRunning)
        XCTAssertEqual(feature.health, .inactive)
        XCTAssertEqual(service.startCallCount, 0)
    }

    func testCleanupHotKeyStartsForwardsSuspensionAndInvokesOnPressed() {
        let settings = makeIsolatedSettings()
        let customHotKey = PanelHotKey(
            keyCode: 8,
            modifiers: PanelHotKey.controlModifier | PanelHotKey.shiftModifier,
            displayKey: "C"
        )
        settings.cleanupPanelHotKeyEnabled = true
        settings.cleanupPanelHotKey = customHotKey

        let service = FakePanelHotKeyService()
        var pressedCount = 0
        let feature = CleanupHotKeyFeature(settings: settings, service: service) {
            pressedCount += 1
        }

        feature.startOrSync()

        XCTAssertTrue(feature.isRunning)
        XCTAssertEqual(feature.health, .running)
        XCTAssertEqual(service.registeredHotKey, customHotKey)

        service.simulatePress()
        XCTAssertEqual(pressedCount, 1)

        feature.setSuspended(true)
        feature.setSuspended(false)
        XCTAssertEqual(service.suspendedStates, [true, false])

        feature.stop()
        XCTAssertFalse(feature.isRunning)
        XCTAssertFalse(service.isRunning)
    }

    func testCleanupHotKeyDegradesOnRegistrationFailureAndRecoversOnAppDidBecomeActive() {
        let settings = makeIsolatedSettings()
        settings.cleanupPanelHotKeyEnabled = true

        let service = FakePanelHotKeyService()
        service.shouldStartSucceed = false
        let feature = CleanupHotKeyFeature(settings: settings, service: service, onPressed: {})

        feature.startOrSync()

        XCTAssertFalse(feature.isRunning)
        XCTAssertEqual(feature.health, .degraded(reason: "hotkeyRegisterFailed"))

        service.shouldStartSucceed = true
        feature.handleAppDidBecomeActive()

        XCTAssertTrue(feature.isRunning)
        XCTAssertEqual(feature.health, .running)
        XCTAssertEqual(service.registeredHotKey, settings.cleanupPanelHotKey)
    }

    func testCleanupHotKeyReactsToPreferenceToggleAndShortcutChange() async {
        let settings = makeIsolatedSettings()
        let service = FakePanelHotKeyService()
        let feature = CleanupHotKeyFeature(settings: settings, service: service, onPressed: {})

        feature.startOrSync()
        XCTAssertEqual(feature.health, .inactive)

        settings.cleanupPanelHotKeyEnabled = true
        await drainMainQueue()
        XCTAssertTrue(feature.isRunning)
        XCTAssertEqual(feature.health, .running)
        XCTAssertEqual(service.registeredHotKey, .default)

        let updatedHotKey = PanelHotKey(
            keyCode: 40,
            modifiers: PanelHotKey.optionModifier | PanelHotKey.commandModifier,
            displayKey: "K"
        )
        settings.cleanupPanelHotKey = updatedHotKey
        await drainMainQueue()
        XCTAssertEqual(service.registeredHotKey, updatedHotKey)
        XCTAssertEqual(feature.health, .running)

        settings.cleanupPanelHotKeyEnabled = false
        await drainMainQueue()
        XCTAssertFalse(feature.isRunning)
        XCTAssertEqual(feature.health, .inactive)
    }

    // MARK: - WindowManagementCoordinator

    func testWindowManagementCoordinatorDisabledLifecycleAndEvents() {
        let settings = makeIsolatedSettings()
        XCTAssertFalse(settings.windowManagementEnabled)

        let previousOnRefresh = WindowPreviewIndex.shared.onRefresh
        let runningPIDs = Set(NSWorkspace.shared.runningApplications.map(\.processIdentifier))
        defer {
            WindowPreviewIndex.shared.onRefresh = previousOnRefresh
            ApplicationActivationTracker.shared.prune(keeping: runningPIDs)
        }

        let coordinator = WindowManagementCoordinator(settings: settings)
        XCTAssertEqual(coordinator.id, "windowManagement")

        coordinator.startOrSync()
        XCTAssertFalse(coordinator.isRunning)
        XCTAssertEqual(coordinator.health, .inactive)
        XCTAssertNil(coordinator.windowControlsStatusItem)

        let syntheticPID: pid_t = 999_991
        coordinator.handleApplicationActivated(syntheticPID)
        XCTAssertEqual(coordinator.lastExternalApplicationPID, syntheticPID)
        XCTAssertEqual(ApplicationActivationTracker.shared.order.first, syntheticPID)

        coordinator.setSuspended(true)
        coordinator.setSuspended(false)
        coordinator.handleScreenParametersChanged()
        coordinator.stop()

        XCTAssertFalse(coordinator.isRunning)
        XCTAssertEqual(coordinator.health, .inactive)
        XCTAssertNil(coordinator.windowControlsStatusItem)
    }

    // MARK: - Registry Integration

    func testRegistryCoordinatesExtractedFeaturesSuspensionAndHealth() {
        let settings = makeIsolatedSettings()
        settings.scrollReverseEnabled = true
        settings.cleanupPanelHotKeyEnabled = true
        settings.windowManagementEnabled = false

        let previousOnRefresh = WindowPreviewIndex.shared.onRefresh
        defer { WindowPreviewIndex.shared.onRefresh = previousOnRefresh }

        let scrollService = FakeScrollReversingService()
        let hotKeyService = FakePanelHotKeyService()
        hotKeyService.shouldStartSucceed = false

        let scrollFeature = ScrollDirectionFeature(settings: settings, service: scrollService)
        let hotKeyFeature = CleanupHotKeyFeature(settings: settings, service: hotKeyService, onPressed: {})
        let windowCoordinator = WindowManagementCoordinator(settings: settings)

        let registry = RuntimeFeatureRegistry(publishesGlobalSnapshot: false)
        registry.register(scrollFeature)
        registry.register(hotKeyFeature)
        registry.register(windowCoordinator)

        registry.startAll()

        XCTAssertEqual(
            registry.registeredIDs,
            ["scrollDirection", "cleanupPanelHotKey", "windowManagement"]
        )
        XCTAssertEqual(
            registry.healthSnapshot(),
            [
                "scrollDirection": .running,
                "cleanupPanelHotKey": .degraded(reason: "hotkeyRegisterFailed"),
                "windowManagement": .inactive
            ]
        )

        registry.setSuspended(true, reason: "cleaningMode")
        XCTAssertEqual(scrollService.suspendedStates, [true])
        XCTAssertEqual(hotKeyService.suspendedStates, [true])
        XCTAssertEqual(
            registry.healthSnapshot(),
            [
                "scrollDirection": .suspended,
                "cleanupPanelHotKey": .degraded(reason: "hotkeyRegisterFailed"),
                "windowManagement": .inactive
            ]
        )

        registry.setSuspended(false, reason: "cleaningMode")
        XCTAssertEqual(scrollService.suspendedStates, [true, false])
        XCTAssertEqual(hotKeyService.suspendedStates, [true, false])
        XCTAssertEqual(registry.healthSnapshot()["scrollDirection"], .running)

        registry.stopAll()
        XCTAssertFalse(scrollFeature.isRunning)
        XCTAssertFalse(hotKeyFeature.isRunning)
        XCTAssertFalse(windowCoordinator.isRunning)
    }
}
