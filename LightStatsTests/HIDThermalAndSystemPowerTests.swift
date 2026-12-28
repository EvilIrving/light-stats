import Foundation
import XCTest
@testable import Light_Stats

final class HIDThermalAndSystemPowerTests: XCTestCase {

    func testM5ProThermalFixtureAcceptsDieSensorsAndRejectsCalibrationAndPeripheralChannels() {
        var fixture: [HIDThermalSensorPolicy.Reading] = (1...14).map { index in
            HIDThermalSensorPolicy.Reading(
                productName: "PMU tdie\(index)",
                celsius: 35.0 + Double(index) * 0.25
            )
        }
        fixture.append(contentsOf: [
            HIDThermalSensorPolicy.Reading(productName: "pACC MTR Temp Sensor0", celsius: 39.4),
            HIDThermalSensorPolicy.Reading(productName: "eACC MTR Temp Sensor0", celsius: 36.8),
            HIDThermalSensorPolicy.Reading(productName: "  SOC MTR Temp Sensor1 ", celsius: 38.2),
            HIDThermalSensorPolicy.Reading(productName: "CPU MTR Temp Sensor0", celsius: 40.1),
            HIDThermalSensorPolicy.Reading(productName: "PMU tcal", celsius: 51.8),
            HIDThermalSensorPolicy.Reading(productName: "PMU tdev7", celsius: -9199.4),
            HIDThermalSensorPolicy.Reading(productName: "PMU tdev1", celsius: 37.5),
            HIDThermalSensorPolicy.Reading(productName: "NAND CH0 temp", celsius: 33.0),
            HIDThermalSensorPolicy.Reading(productName: "gas gauge battery", celsius: 32.6),
            HIDThermalSensorPolicy.Reading(productName: "als-temp", celsius: -1.0),
            HIDThermalSensorPolicy.Reading(productName: "als-temp", celsius: 29.0),
            HIDThermalSensorPolicy.Reading(productName: "", celsius: 40.0)
        ])

        let accepted = HIDThermalSensorPolicy.acceptedDieTemperatures(from: fixture)

        XCTAssertEqual(accepted.count, 18)
        XCTAssertFalse(accepted.contains { abs($0 - 51.8) < 0.001 }, "PMU tcal fixed calibration channel must be rejected")
        XCTAssertFalse(accepted.contains { abs($0 - 33.0) < 0.001 }, "NAND temperature must be rejected")
        XCTAssertFalse(accepted.contains { abs($0 - 32.6) < 0.001 }, "Battery gas gauge temperature must be rejected")
    }

    func testDieSensorTemperatureRangeBoundariesRejectNonFiniteAndOutOfBoundsReadings() {
        let readings: [HIDThermalSensorPolicy.Reading] = [
            HIDThermalSensorPolicy.Reading(productName: "PMU tdie1", celsius: 5.0),
            HIDThermalSensorPolicy.Reading(productName: "PMU tdie2", celsius: 5.01),
            HIDThermalSensorPolicy.Reading(productName: "PMU tdie3", celsius: 114.99),
            HIDThermalSensorPolicy.Reading(productName: "PMU tdie4", celsius: 115.0),
            HIDThermalSensorPolicy.Reading(productName: "PMU tdie5", celsius: -20.0),
            HIDThermalSensorPolicy.Reading(productName: "PMU tdie6", celsius: 150.0),
            HIDThermalSensorPolicy.Reading(productName: "PMU tdie7", celsius: .nan),
            HIDThermalSensorPolicy.Reading(productName: "PMU tdie8", celsius: .infinity)
        ]

        let accepted = HIDThermalSensorPolicy.acceptedDieTemperatures(from: readings)

        XCTAssertEqual(accepted.count, 2)
        XCTAssertEqual(accepted[0], 5.01, accuracy: 0.0001)
        XCTAssertEqual(accepted[1], 114.99, accuracy: 0.0001)
    }

    func testLiveCPUTemperatureProbeReturnsPlausibleReadingOnAppleSiliconHost() async throws {
        let probe = await Task.detached(priority: .userInitiated) {
            SMCInfo.getCPUTemperatureProbe()
        }.value

        if probe.reasonCode == SMCInfo.TemperatureReason.connectionUnavailable,
           Self.isVirtualizedOrCIHost() {
            throw XCTSkip("Virtualized or CI host has no physical SMC/HID thermal sensors")
        }

        let validReasons: Set<String> = [
            SMCInfo.TemperatureReason.keysRead,
            SMCInfo.TemperatureReason.hidThermalRead,
            SMCInfo.TemperatureReason.usingCachedValue
        ]
        XCTAssertTrue(
            validReasons.contains(probe.reasonCode),
            "Unexpected temperature probe reasonCode: \(probe.reasonCode)"
        )
        let celsius = try? XCTUnwrap(probe.celsius)
        XCTAssertNotNil(celsius)
        if let celsius {
            XCTAssertGreaterThan(celsius, 15.0)
            XCTAssertLessThan(celsius, 110.0)
        }
        if !probe.usedCachedValue {
            XCTAssertGreaterThan(probe.acceptedKeyCount, 0)
        }
    }

    private static func isVirtualizedOrCIHost() -> Bool {
        if ProcessInfo.processInfo.environment["CI"] != nil {
            return true
        }
        var value: Int32 = 0
        var size = MemoryLayout<Int32>.size
        if sysctlbyname("kern.hv_vmm_present", &value, &size, nil, 0) == 0, value == 1 {
            return true
        }
        return false
    }

    func testPluggedIn80PercentHoldUsesSystemLoadInsteadOfZeroBatteryAmperage() {
        let properties: [String: Any] = [
            "Voltage": NSNumber(value: 12_141),
            "InstantAmperage": NSNumber(value: 0),
            "PowerTelemetryData": [
                "SystemLoad": NSNumber(value: 20_026),
                "BatteryPower": NSNumber(value: 0)
            ]
        ]

        let watts = PowerService.resolvePowerWatts(properties: properties, smcSystemWatts: 18.5)

        XCTAssertNotNil(watts)
        XCTAssertEqual(watts ?? 0, 20.026, accuracy: 0.0001)
    }

    func testPluggedInHoldFallsBackToSystemPowerInWhenSystemLoadIsZero() {
        let properties: [String: Any] = [
            "Voltage": NSNumber(value: 12_141),
            "InstantAmperage": NSNumber(value: 0),
            "PowerTelemetryData": [
                "SystemLoad": NSNumber(value: 0),
                "SystemPowerIn": NSNumber(value: 18_450)
            ]
        ]

        let watts = PowerService.resolvePowerWatts(properties: properties)

        XCTAssertNotNil(watts)
        XCTAssertEqual(watts ?? 0, 18.45, accuracy: 0.0001)
    }

    func testPluggedInHoldFallsBackToSMCSystemWattsWhenBatteryAndTelemetryReportZero() {
        let properties: [String: Any] = [
            "Voltage": NSNumber(value: 12_141),
            "InstantAmperage": NSNumber(value: 0),
            "PowerTelemetryData": [
                "SystemLoad": NSNumber(value: 0),
                "SystemPowerIn": NSNumber(value: 0),
                "BatteryPower": NSNumber(value: 0)
            ]
        ]

        let watts = PowerService.resolvePowerWatts(properties: properties, smcSystemWatts: 16.8)

        XCTAssertNotNil(watts)
        XCTAssertEqual(watts ?? 0, 16.8, accuracy: 0.0001)
    }

    func testDischargingWithTwosComplementNegativeInstantAmperageComputesCellWatts() {
        let twoComplementAmperage = UInt64(bitPattern: -1_584)
        let properties: [String: Any] = [
            "Voltage": NSNumber(value: 12_141),
            "InstantAmperage": NSNumber(value: twoComplementAmperage)
        ]

        let watts = PowerService.resolvePowerWatts(properties: properties)

        let expected = 1_584.0 * 12_141.0 / 1_000_000.0
        XCTAssertNotNil(watts)
        XCTAssertEqual(watts ?? 0, expected, accuracy: 0.0001)
    }

    func testTelemetryBatteryPowerResolvesTwosComplementDischargeWhenCellCurrentMissing() {
        let twoComplementMilliwatts = UInt64(bitPattern: -14_250)
        let properties: [String: Any] = [
            "PowerTelemetryData": [
                "BatteryPower": NSNumber(value: twoComplementMilliwatts)
            ]
        ]

        let watts = PowerService.resolvePowerWatts(properties: properties)

        XCTAssertNotNil(watts)
        XCTAssertEqual(watts ?? 0, 14.25, accuracy: 0.0001)
    }

    func testZeroMissingAndOutOfRangePowerInputsReturnNil() {
        XCTAssertNil(PowerService.resolvePowerWatts(properties: [:]))

        let allZero: [String: Any] = [
            "Voltage": NSNumber(value: 12_141),
            "InstantAmperage": NSNumber(value: 0),
            "PowerTelemetryData": [
                "SystemLoad": NSNumber(value: 0),
                "SystemPowerIn": NSNumber(value: 0),
                "BatteryPower": NSNumber(value: 0)
            ]
        ]
        XCTAssertNil(PowerService.resolvePowerWatts(properties: allZero, smcSystemWatts: 0.0))
        XCTAssertNil(PowerService.resolvePowerWatts(properties: allZero, smcSystemWatts: 0.5))
        XCTAssertNil(PowerService.resolvePowerWatts(properties: allZero, smcSystemWatts: 250.0))
        XCTAssertNil(PowerService.resolvePowerWatts(properties: allZero, smcSystemWatts: .nan))

        let corruptAmperage: [String: Any] = [
            "Voltage": NSNumber(value: 12_141),
            "InstantAmperage": NSNumber(value: UInt64(bitPattern: Int64.min)),
            "PowerTelemetryData": [
                "SystemLoad": NSNumber(value: 250_000)
            ]
        ]
        XCTAssertNil(PowerService.resolvePowerWatts(properties: corruptAmperage))
    }
}
