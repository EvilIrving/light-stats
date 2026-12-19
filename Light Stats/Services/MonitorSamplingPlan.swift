//
//  MonitorSamplingPlan.swift
//  Light Stats
//
//  Demand-driven collector schedule for SystemMonitor: when the popover is hidden,
//  only the sensors feeding visible menu-bar items, active runner drivers, enabled
//  health dimensions, or due trend/diagnostic buckets run.
//

import Foundation
import LightStatsCore

nonisolated struct MonitorSamplingPlan: Sendable, Equatable {
    static let openDiskRefreshInterval: TimeInterval = 10
    static let hiddenDiskRefreshInterval: TimeInterval = 60
    static let hiddenTemperatureRefreshInterval: TimeInterval = 6

    var collectTopProcesses: Bool
    var collectPerCoreCPU: Bool
    var collectGPU: Bool
    var collectDisk: Bool
    var collectDiskIO: Bool
    var collectCPUTemperature: Bool
    var collectFan: Bool
    var collectBattery: Bool
    var includeBatterySystemHealth: Bool
    var collectSleepBlockers: Bool
    var collectNetworkDetails: Bool
    var collectExitNode: Bool

    struct Inputs: Sendable {
        var popoverVisible: Bool
        var activePopoverTab: Int
        var isSelfMonitoring: Bool
        var diagnosticSampleDue: Bool
        var trendBucketDue: Bool
        var hasCompletedInitialHardwareProbe: Bool
        var hasFanHardware: Bool
        var hasBatteryHardware: Bool
        var showGPU: Bool
        var showDisk: Bool
        var showFan: Bool
        var showBattery: Bool
        var showHealth: Bool
        var statusBarRunnerEnabled: Bool
        var runnerDriverMetric: RunnerDriverMetric
        var healthToggles: HealthScoreService.DimensionToggles
        var exitNodeDetectionEnabled: Bool
        var secondsSinceLastTopProcessSample: TimeInterval
        var secondsSinceLastDiskSample: TimeInterval
        var secondsSinceLastTemperatureSample: TimeInterval
    }

    static func resolve(_ inputs: Inputs) -> MonitorSamplingPlan {
        let isOverviewVisible = inputs.popoverVisible && inputs.activePopoverTab == 0
        let initialProbe = !inputs.hasCompletedInitialHardwareProbe
        let fullCollection = isOverviewVisible || inputs.isSelfMonitoring
        let runnerNeedsComposite = inputs.statusBarRunnerEnabled && inputs.runnerDriverMetric == .composite
        let runnerNeedsGPU = inputs.statusBarRunnerEnabled && inputs.runnerDriverMetric == .gpu
        let needsHealthScore = fullCollection
            || inputs.popoverVisible
            || inputs.diagnosticSampleDue
            || inputs.showHealth
            || runnerNeedsComposite

        let collectTopProcesses = isOverviewVisible
            && inputs.secondsSinceLastTopProcessSample >= AppConfig.topProcessRefreshInterval

        let collectPerCoreCPU = fullCollection || initialProbe

        let collectGPU = fullCollection
            || initialProbe
            || inputs.diagnosticSampleDue
            || inputs.trendBucketDue
            || inputs.showGPU
            || runnerNeedsGPU
            || (needsHealthScore && inputs.healthToggles.gpu)

        let collectDisk: Bool
        if initialProbe || inputs.isSelfMonitoring {
            collectDisk = true
        } else if isOverviewVisible {
            collectDisk = inputs.secondsSinceLastDiskSample >= openDiskRefreshInterval
        } else if !inputs.popoverVisible && inputs.showDisk {
            collectDisk = inputs.secondsSinceLastDiskSample >= hiddenDiskRefreshInterval
        } else {
            collectDisk = false
        }

        let collectDiskIO = fullCollection
            || inputs.diagnosticSampleDue
            || (!inputs.hasBatteryHardware && needsHealthScore && inputs.healthToggles.power)

        let collectCPUTemperature: Bool
        if initialProbe || fullCollection || inputs.diagnosticSampleDue {
            collectCPUTemperature = true
        } else if needsHealthScore && inputs.healthToggles.temperature {
            collectCPUTemperature = inputs.secondsSinceLastTemperatureSample >= hiddenTemperatureRefreshInterval
        } else {
            collectCPUTemperature = false
        }

        let collectFan = initialProbe
            || (fullCollection && inputs.hasFanHardware)
            || (inputs.showFan && inputs.hasFanHardware)
            || (inputs.diagnosticSampleDue && inputs.hasFanHardware)

        let collectBattery = inputs.hasBatteryHardware && (
            initialProbe
                || fullCollection
                || inputs.showBattery
                || (needsHealthScore && inputs.healthToggles.power)
                || inputs.diagnosticSampleDue
        )

        let includeBatterySystemHealth = inputs.hasBatteryHardware && isOverviewVisible
        let collectSleepBlockers = isOverviewVisible || initialProbe
        let collectNetworkDetails = isOverviewVisible || initialProbe
        let collectExitNode = isOverviewVisible && inputs.exitNodeDetectionEnabled

        return MonitorSamplingPlan(
            collectTopProcesses: collectTopProcesses,
            collectPerCoreCPU: collectPerCoreCPU,
            collectGPU: collectGPU,
            collectDisk: collectDisk,
            collectDiskIO: collectDiskIO,
            collectCPUTemperature: collectCPUTemperature,
            collectFan: collectFan,
            collectBattery: collectBattery,
            includeBatterySystemHealth: includeBatterySystemHealth,
            collectSleepBlockers: collectSleepBlockers,
            collectNetworkDetails: collectNetworkDetails,
            collectExitNode: collectExitNode
        )
    }
}
