//
//  FeatureFlagStoreTests.swift
//  LightStatsTests
//

import XCTest
@testable import Light_Stats

@MainActor
final class FeatureFlagStoreTests: XCTestCase {
    private var suiteName = ""
    private var defaults: UserDefaults!
    private static var retainedSettings: [SettingsManager] = []

    override func setUp() {
        super.setUp()
        suiteName = "LightStatsTests.FeatureFlags.\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suiteName)
        defaults.removePersistentDomain(forName: suiteName)
    }

    override func tearDown() {
        defaults.removePersistentDomain(forName: suiteName)
        defaults = nil
        super.tearDown()
    }

    func testStoreDefaultsOverridesPersistenceAndReset() {
        let store = FeatureFlagStore(defaults: defaults)
        XCTAssertFalse(store.isEnabled(.dockHoverPreview))
        XCTAssertTrue(store.isEnabled(.commandTabSwitcher))
        XCTAssertTrue(store.nonDefaultOverrides.isEmpty)

        store.setOverride(true, for: .dockHoverPreview)
        XCTAssertTrue(store.isEnabled(.dockHoverPreview))
        XCTAssertTrue(store.hasOverride(.dockHoverPreview))
        XCTAssertEqual(store.nonDefaultOverrides[.dockHoverPreview], true)

        let reloaded = FeatureFlagStore(defaults: defaults)
        XCTAssertTrue(reloaded.isEnabled(.dockHoverPreview))

        reloaded.setOverride(false, for: .dockHoverPreview)
        XCTAssertFalse(reloaded.hasOverride(.dockHoverPreview))
        XCTAssertTrue(reloaded.nonDefaultOverrides.isEmpty)

        reloaded.setOverride(true, for: .coloredStatusBarNetwork)
        reloaded.resetAllOverrides()
        XCTAssertFalse(reloaded.isEnabled(.coloredStatusBarNetwork))
        XCTAssertTrue(reloaded.nonDefaultOverrides.isEmpty)
    }

    func testSnapWindowPreviewPolicyMapsEachSurfaceToFeatureFlag() {
        XCTAssertEqual(SnapWindowPreviewPolicy.Surface.commandTab.featureFlag, .commandTabSwitcher)
        XCTAssertEqual(SnapWindowPreviewPolicy.Surface.trackpadSwitcher.featureFlag, .commandTabSwitcher)
        XCTAssertEqual(SnapWindowPreviewPolicy.Surface.dockPreview.featureFlag, .dockHoverPreview)
    }

    func testReadOverridesSkipsDefaultMatchingValues() {
        defaults.set(true, forKey: FeatureFlag.dockHoverPreview.storageKey)
        defaults.set(true, forKey: FeatureFlag.commandTabSwitcher.storageKey)

        let overrides = FeatureFlagStore.readOverrides(from: defaults)
        XCTAssertEqual(overrides, [.dockHoverPreview: true])
    }

    func testLicenseManagerSupportsGenericFeatureUnlockCheck() {
        let settings = SettingsManager(defaults: defaults, proGiftEnabled: false)
        Self.retainedSettings.append(settings)
        let manager = LicenseManager(
            settings: settings,
            validateCode: { code in
                code == LicenseCodec.normalize("VALID-CODE")
                    ? LicensePayload(
                        features: [.findMouse],
                        owner: "test",
                        issuedAt: Date(timeIntervalSince1970: 1_700_000_000)
                    )
                    : nil
            }
        )
        XCTAssertFalse(manager.isUnlocked(.findMouse))
        XCTAssertTrue(manager.activate("VALID-CODE"))
        XCTAssertTrue(manager.isUnlocked(.findMouse))
        XCTAssertEqual(manager.isFindMouseUnlocked, manager.isUnlocked(.findMouse))
    }
}
