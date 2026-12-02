import XCTest
@testable import LightStatsCore

final class FeatureFlagTests: XCTestCase {
    func testDefaultsAndStagesMatchRolloutContract() {
        XCTAssertTrue(FeatureFlag.windowThumbnails.defaultEnabled)
        XCTAssertEqual(FeatureFlag.windowThumbnails.stage, .stable)
        XCTAssertTrue(FeatureFlag.commandTabSwitcher.defaultEnabled)
        XCTAssertEqual(FeatureFlag.commandTabSwitcher.stage, .stable)

        XCTAssertFalse(FeatureFlag.dockHoverPreview.defaultEnabled)
        XCTAssertEqual(FeatureFlag.dockHoverPreview.stage, .experimental)
        XCTAssertFalse(FeatureFlag.coloredStatusBarNetwork.defaultEnabled)
        XCTAssertEqual(FeatureFlag.coloredStatusBarNetwork.stage, .experimental)
        XCTAssertFalse(FeatureFlag.permissionGuideDemo.defaultEnabled)
        XCTAssertEqual(FeatureFlag.permissionGuideDemo.stage, .experimental)
    }

    func testStorageKeysUseFeatureFlagPrefix() {
        for flag in FeatureFlag.allCases {
            XCTAssertEqual(flag.storageKey, "featureFlag.\(flag.rawValue)")
            XCTAssertEqual(flag.id, flag.rawValue)
        }
    }

    func testLabsVisibilityGatesReleaseBuilds() {
        XCTAssertFalse(FeatureFlag.windowThumbnails.isVisibleInLabs(isDebugBuild: false, includeBetaUpdates: false))
        XCTAssertFalse(FeatureFlag.windowThumbnails.isVisibleInLabs(isDebugBuild: false, includeBetaUpdates: true))
        XCTAssertTrue(FeatureFlag.windowThumbnails.isVisibleInLabs(isDebugBuild: true, includeBetaUpdates: false))

        XCTAssertFalse(FeatureFlag.dockHoverPreview.isVisibleInLabs(isDebugBuild: false, includeBetaUpdates: false))
        XCTAssertTrue(FeatureFlag.dockHoverPreview.isVisibleInLabs(isDebugBuild: false, includeBetaUpdates: true))
        XCTAssertTrue(FeatureFlag.dockHoverPreview.isVisibleInLabs(isDebugBuild: true, includeBetaUpdates: false))
    }
}
