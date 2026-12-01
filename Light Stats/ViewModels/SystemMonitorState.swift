//
//  SystemMonitorState.swift
//  Light Stats
//

import Combine
import Foundation

/// Atomic status-bar readout delivered once per sampling tick.
nonisolated struct StatusBarSnapshot: Sendable, Equatable {
    var cpu: Double
    var gpu: Double?
    var memory: Double
    var disk: UInt64
    var upload: Double
    var download: Double
    var fan: Int?
    var battery: BatteryInfo
    var health: HealthScore
    var hasFanHardware: Bool
    var hasBatteryHardware: Bool

    static let initial = StatusBarSnapshot(
        cpu: 0,
        gpu: nil,
        memory: 0,
        disk: 0,
        upload: 0,
        download: 0,
        fan: nil,
        battery: .noBattery,
        health: .perfect,
        hasFanHardware: true,
        hasBatteryHardware: DeviceCapabilities.hasBatteryHardware
    )
}

/// Low-frequency visibility state for views that only need to know whether the panel is open.
@MainActor
final class PopoverVisibilityState: ObservableObject {
    @Published var isVisible = false
}

/// Static/rarely-changing hardware capability flags so Settings pages do not observe per-tick polls.
@MainActor
final class HardwareCapabilitiesState: ObservableObject {
    @Published var hasFanHardware = true
    @Published var hasBatteryHardware = DeviceCapabilities.hasBatteryHardware
}
