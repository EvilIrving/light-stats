import XCTest
@testable import LightStatsCore

final class LightStatsCoreTests: XCTestCase {
    func testMemoryUsagePolicySubtractsPurgeableAndClampsToTotal() {
        XCTAssertEqual(
            MemoryUsagePolicy.usedBytes(
                total: 100,
                anonymous: 40,
                purgeable: 10,
                wired: 20,
                compressed: 15
            ),
            65
        )
        XCTAssertEqual(
            MemoryUsagePolicy.usedBytes(
                total: 50,
                anonymous: 40,
                purgeable: 5,
                wired: 20,
                compressed: 20
            ),
            50
        )
    }

    func testBatteryHardwarePolicyReflectsInternalBatteryPresence() {
        XCTAssertTrue(BatteryHardwarePolicy.shouldShowSurfaces(hasInternalBattery: true))
        XCTAssertFalse(BatteryHardwarePolicy.shouldShowSurfaces(hasInternalBattery: false))
    }

    func testFanRotationPolicyClampsAndHandlesMissingRPM() {
        XCTAssertEqual(FanRotationPolicy.revolutionsPerSecond(rpm: nil), 0)
        XCTAssertEqual(FanRotationPolicy.revolutionsPerSecond(rpm: 0), 0)
        XCTAssertEqual(FanRotationPolicy.revolutionsPerSecond(rpm: -10), 0)
        XCTAssertEqual(FanRotationPolicy.revolutionsPerSecond(rpm: 2_500), 1.5, accuracy: 0.0001)
        XCTAssertEqual(FanRotationPolicy.revolutionsPerSecond(rpm: 9_000), FanRotationPolicy.maxRevolutionsPerSecond)
    }

    func testAppConfigExposesExpectedPositiveIntervals() {
        XCTAssertGreaterThan(AppConfig.topCPUProcessCount, 0)
        XCTAssertGreaterThan(AppConfig.aiUsageRefreshInterval, 0)
    }
}
