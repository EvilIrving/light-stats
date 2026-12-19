//
//  ProcessStats.swift
//  Light Stats
//
//  Created on 2024/12/24.
//

import Foundation

// MARK: - Top Process Info

nonisolated struct TopProcess: Identifiable, Sendable {
    let id = UUID()
    let pid: Int32?
    let name: String
    let cpuPercent: Double
    let memPercent: Double
    let icon: ProcessIconToken

    init(
        pid: Int32? = nil,
        name: String,
        cpuPercent: Double,
        memPercent: Double,
        icon: ProcessIconToken = .systemSymbol(name: "gearshape")
    ) {
        self.pid = pid
        self.name = name
        self.cpuPercent = cpuPercent
        self.memPercent = memPercent
        self.icon = icon
    }

    var cpuDisplayString: String {
        String(format: "%.1f%%", cpuPercent)
    }
}
