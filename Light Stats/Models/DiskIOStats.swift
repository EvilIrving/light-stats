//
//  DiskIOStats.swift
//  Light Stats
//

import Foundation

/// 磁盘读/写速率（MB/s）。差值法采集，见 `DiskIOService`。
nonisolated struct DiskIOStats: Sendable, Equatable {
    var readMBs: Double
    var writeMBs: Double

    static let zero = DiskIOStats(readMBs: 0, writeMBs: 0)
}
