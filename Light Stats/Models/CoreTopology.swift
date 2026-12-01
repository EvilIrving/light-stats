//
//  CoreTopology.swift
//  Light Stats
//

import Foundation

/// Represents P-core and E-core counts on Apple Silicon
nonisolated struct CoreTopology: Sendable {
    let performanceCores: Int
    let efficiencyCores: Int
    let totalCores: Int

    var displayLabel: String {
        if performanceCores > 0 && efficiencyCores > 0 {
            return "\(performanceCores)P+\(efficiencyCores)E"
        } else if performanceCores > 0 {
            return "\(performanceCores)P"
        } else {
            return "\(totalCores)\("core.suffix".localized)"
        }
    }

    static let unknown = CoreTopology(performanceCores: 0, efficiencyCores: 0, totalCores: 0)
}

/// System load average (1, 5, 15 minutes)
nonisolated struct LoadAverage: Sendable {
    let load1: Double
    let load5: Double
    let load15: Double

    var displayString: String {
        String(format: "%.1f / %.1f / %.1f", load1, load5, load15)
    }

    func perCoreDisplayString(coreCount: Int) -> String {
        String(format: "%.1f", load1 / Double(max(coreCount, 1)))
    }

    static let zero = LoadAverage(load1: 0, load5: 0, load15: 0)
}
