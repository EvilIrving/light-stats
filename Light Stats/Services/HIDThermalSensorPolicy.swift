import Foundation

nonisolated enum HIDThermalSensorPolicy {

    struct Reading: Sendable, Equatable {
        let productName: String
        let celsius: Double
    }

    private static let acceptedDiePrefixes: [String] = [
        "pmu tdie",
        "pacc mtr temp sensor",
        "eacc mtr temp sensor",
        "soc mtr temp sensor",
        "cpu mtr temp sensor"
    ]

    static func isDieTemperatureSensor(productName: String) -> Bool {
        let normalized = productName
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
        guard !normalized.isEmpty else { return false }
        return acceptedDiePrefixes.contains { normalized.hasPrefix($0) }
    }

    static func acceptedDieTemperatures(from readings: [Reading]) -> [Double] {
        var accepted: [Double] = []
        accepted.reserveCapacity(readings.count)
        for reading in readings where isDieTemperatureSensor(productName: reading.productName) {
            if reading.celsius.isFinite, reading.celsius > 5.0, reading.celsius < 115.0 {
                accepted.append(reading.celsius)
            }
        }
        return accepted
    }
}
