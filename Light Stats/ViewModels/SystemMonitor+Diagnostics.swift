//
//  SystemMonitor+Diagnostics.swift
//  Light Stats
//
//  Throttled diagnostic and self-monitoring recording for SystemMonitor.
//  Skips dictionary allocations on MainActor when neither a sample nor a
//  capability/probe state transition or heartbeat check is due.
//

import Foundation

struct DiagnosticCapabilityFingerprint: Equatable {
    var batteryAvailable: Bool
    var batteryCycleCountAvailable: Bool
    var batteryHealthAvailable: Bool
    var batteryPowerAvailable: Bool
    var batteryTemperatureAvailable: Bool
    var cpuTemperatureAvailable: Bool
    var fanAvailable: Bool
    var gpuAvailable: Bool
    var cpuCoreCount: Int
    var memoryAvailable: Bool
    var diskAvailable: Bool
    var primaryIPAvailable: Bool
}

extension SystemMonitor {

    func recordDiagnosticSnapshot(_ snapshot: SystemSnapshot, at now: Date) {
        let fingerprint = makeCapabilityFingerprint(snapshot)
        let capabilityChanged = fingerprint != lastCapabilityFingerprint
        let heartbeatCheckDue = now.timeIntervalSince(lastCapabilityHeartbeatCheckAt) >= 60

        if capabilityChanged || heartbeatCheckDue {
            lastCapabilityFingerprint = fingerprint
            lastCapabilityHeartbeatCheckAt = now
            recordCapabilityState(snapshot)
            recordCoreCollectorProbes(snapshot, coreCount: fingerprint.cpuCoreCount)
        }

        guard DiagnosticLogService.shouldRecordSample(
            category: "system",
            action: "collected",
            at: now
        ) else {
            return
        }

        typealias Value = DiagnosticLogService.Value
        typealias Field = DiagnosticLogService.Field
        func field(_ value: Value) -> Field { .privateValue(value) }
        func optionalDouble(_ value: Double?) -> Field { field(value.map(Value.double) ?? .null) }
        func optionalInteger(_ value: Int?) -> Field {
            field(value.map { .integer(Int64($0)) } ?? .null)
        }

        let healthBreakdown = Value.object(snapshot.health.breakdown.mapValues(Value.double))
        var fields: [String: Field] = [:]
        fields.reserveCapacity(32)
        fields["cpu.totalPercent"] = field(.double(snapshot.cpuUsage))
        fields["load.1m"] = field(.double(snapshot.loadAverage.load1))
        fields["gpu.percent"] = optionalDouble(snapshot.gpuUsage)
        fields["memory.pressure"] = field(.string(String(describing: snapshot.memoryPressure)))
        fields["memory.swapUsedBytes"] = field(.unsignedInteger(snapshot.swapUsed))
        fields["memory.swapActivityMBs"] = field(.double(snapshot.swapActivityMBs))
        fields["disk.readMBs"] = field(.double(snapshot.diskIO.readMBs))
        fields["disk.writeMBs"] = field(.double(snapshot.diskIO.writeMBs))
        fields["network.uploadBytesPerSecond"] = field(.double(snapshot.networkUpload))
        fields["network.downloadBytesPerSecond"] = field(.double(snapshot.networkDownload))
        fields["temperature.cpuCelsius"] = optionalDouble(snapshot.cpuTemperature)
        fields["temperature.thermalState"] = field(.string(snapshot.thermalState))
        fields["fan.rpm"] = optionalInteger(snapshot.fanSpeed)
        fields["battery.state"] = field(.string(String(describing: snapshot.battery.state)))
        fields["battery.percent"] = field(.double(snapshot.battery.percent))
        fields["battery.cycleCount"] = optionalInteger(snapshot.battery.cycleCount)
        fields["battery.healthPercent"] = optionalInteger(snapshot.battery.healthPercent)
        fields["battery.conditionOK"] = field(snapshot.battery.conditionOK.map(Value.bool) ?? .null)
        fields["battery.powerWatts"] = optionalDouble(snapshot.battery.powerWatts)
        fields["battery.temperatureCelsius"] = optionalDouble(snapshot.battery.temperature)
        fields["health.score"] = field(.integer(Int64(snapshot.health.score)))
        fields["health.breakdown"] = field(healthBreakdown)
        for (key, value) in capabilityFields(snapshot) {
            fields[key] = value
        }
        DiagnosticLogService.recordSample(category: "system", action: "collected", fields: fields)
    }

    func recordSelfMonitoringSnapshot(_ snapshot: SystemSnapshot) {
        guard let sample = snapshot.selfMonitoring,
              let sessionID = snapshot.selfMonitoringSessionID else { return }
        typealias Value = DiagnosticLogService.Value
        typealias Field = DiagnosticLogService.Field
        func field(_ value: Value) -> Field { .privateValue(value) }
        func optionalDouble(_ value: Double?) -> Field { field(value.map(Value.double) ?? .null) }
        func optionalInteger(_ value: Int?) -> Field {
            field(value.map { .integer(Int64($0)) } ?? .null)
        }

        var fields: [String: Field] = [:]
        fields.reserveCapacity(36)
        fields["session.id"] = .privateValue(sessionID)
        fields["app.cpu.percent"] = optionalDouble(sample.cpuPercent)
        fields["app.cpu.userSeconds"] = field(.double(sample.cpuUserSeconds))
        fields["app.cpu.systemSeconds"] = field(.double(sample.cpuSystemSeconds))
        fields["app.memory.physicalFootprintBytes"] = field(.unsignedInteger(sample.physicalFootprintBytes))
        fields["app.memory.peakPhysicalFootprintBytes"] = field(.unsignedInteger(sample.peakPhysicalFootprintBytes))
        fields["app.memory.residentBytes"] = field(.unsignedInteger(sample.residentBytes))
        fields["app.memory.wiredBytes"] = field(.unsignedInteger(sample.wiredBytes))
        fields["app.threadCount"] = optionalInteger(sample.threadCount)
        fields["app.wakeups.idle"] = field(.unsignedInteger(sample.idleWakeups))
        fields["app.wakeups.interrupt"] = field(.unsignedInteger(sample.interruptWakeups))
        fields["app.pageIns"] = field(.unsignedInteger(sample.pageIns))
        fields["app.disk.readBytes"] = field(.unsignedInteger(sample.diskBytesRead))
        fields["app.disk.writtenBytes"] = field(.unsignedInteger(sample.diskBytesWritten))
        fields["system.cpu.totalPercent"] = field(.double(snapshot.cpuUsage))
        fields["system.cpu.userPercent"] = field(.double(snapshot.cpuUserUsage))
        fields["system.cpu.systemPercent"] = field(.double(snapshot.cpuSystemUsage))
        fields["system.load.1m"] = field(.double(snapshot.loadAverage.load1))
        fields["system.load.5m"] = field(.double(snapshot.loadAverage.load5))
        fields["system.load.15m"] = field(.double(snapshot.loadAverage.load15))
        fields["system.gpu.percent"] = optionalDouble(snapshot.gpuUsage)
        fields["system.memory.usedBytes"] = field(.unsignedInteger(snapshot.memoryUsed))
        fields["system.memory.totalBytes"] = field(.unsignedInteger(snapshot.memoryTotal))
        fields["system.memory.usagePercent"] = field(.double(snapshot.memoryUsage))
        fields["system.memory.pressure"] = field(.string(String(describing: snapshot.memoryPressure)))
        fields["system.memory.swapUsedBytes"] = field(.unsignedInteger(snapshot.swapUsed))
        fields["system.memory.swapActivityMBs"] = field(.double(snapshot.swapActivityMBs))
        fields["system.disk.readMBs"] = field(.double(snapshot.diskIO.readMBs))
        fields["system.disk.writeMBs"] = field(.double(snapshot.diskIO.writeMBs))
        fields["system.network.uploadBytesPerSecond"] = field(.double(snapshot.networkUpload))
        fields["system.network.downloadBytesPerSecond"] = field(.double(snapshot.networkDownload))
        fields["system.temperature.cpuCelsius"] = optionalDouble(snapshot.cpuTemperature)
        fields["system.temperature.thermalState"] = field(.string(snapshot.thermalState))
        fields["system.fan.rpm"] = optionalInteger(snapshot.fanSpeed)
        fields["system.health.score"] = field(.integer(Int64(snapshot.health.score)))
        PerformanceLogService.record(
            action: "sampled",
            sessionID: sessionID,
            fields: fields
        )
    }

    private func makeCapabilityFingerprint(_ snapshot: SystemSnapshot) -> DiagnosticCapabilityFingerprint {
        let battery = snapshot.battery
        let resolvedCoreCount = snapshot.coreUsages.isEmpty
            ? snapshot.coreTopology.totalCores
            : snapshot.coreUsages.count
        return DiagnosticCapabilityFingerprint(
            batteryAvailable: battery.state != .noBattery,
            batteryCycleCountAvailable: battery.cycleCount != nil,
            batteryHealthAvailable: battery.healthPercent != nil,
            batteryPowerAvailable: battery.powerWatts != nil,
            batteryTemperatureAvailable: battery.temperature != nil,
            cpuTemperatureAvailable: snapshot.cpuTemperature != nil,
            fanAvailable: snapshot.fanSpeed != nil,
            gpuAvailable: snapshot.gpuUsage != nil,
            cpuCoreCount: resolvedCoreCount,
            memoryAvailable: snapshot.memoryTotal > 0,
            diskAvailable: snapshot.diskTotal > 0,
            primaryIPAvailable: snapshot.primaryIP != nil
        )
    }

    private func capabilityFields(_ snapshot: SystemSnapshot) -> [String: DiagnosticLogService.Field] {
        let battery = snapshot.battery
        return [
            "battery.available": .privateValue(.bool(battery.state != .noBattery)),
            "battery.cycleCount.available": .privateValue(.bool(battery.cycleCount != nil)),
            "battery.health.available": .privateValue(.bool(battery.healthPercent != nil)),
            "battery.power.available": .privateValue(.bool(battery.powerWatts != nil)),
            "battery.temperature.available": .privateValue(.bool(battery.temperature != nil)),
            "cpuTemperature.available": .privateValue(.bool(snapshot.cpuTemperature != nil)),
            "fan.available": .privateValue(.bool(snapshot.fanSpeed != nil)),
            "gpu.available": .privateValue(.bool(snapshot.gpuUsage != nil))
        ]
    }

    private func recordCapabilityState(_ snapshot: SystemSnapshot) {
        DiagnosticLogService.recordState(
            category: "system",
            action: "capabilitiesChanged",
            fields: capabilityFields(snapshot)
        )
    }

    private func recordCoreCollectorProbes(_ snapshot: SystemSnapshot, coreCount: Int) {
        DiagnosticLogService.recordProbe(
            component: "CPUInfo",
            operation: "cpuStatistics",
            status: coreCount == 0 ? .unavailable : .success,
            reasonCode: coreCount == 0 ? "emptyPerCoreResult" : "hostStatisticsRead",
            source: "Mach/host_statistics",
            fields: ["coreCount": .privateValue(.integer(Int64(coreCount)))]
        )
        DiagnosticLogService.recordProbe(
            component: "MemoryInfo",
            operation: "memoryStatistics",
            status: snapshot.memoryTotal == 0 ? .unavailable : .success,
            reasonCode: snapshot.memoryTotal == 0 ? "zeroTotalMemory" : "hostStatisticsRead",
            source: "Mach/host_statistics64"
        )
        DiagnosticLogService.recordProbe(
            component: "DiskInfo",
            operation: "diskCapacity",
            status: snapshot.diskTotal == 0 ? .unavailable : .success,
            reasonCode: snapshot.diskTotal == 0 ? "zeroVolumeCapacity" : "volumeValuesRead",
            source: "Foundation/URLResourceValues"
        )
        DiagnosticLogService.recordProbe(
            component: "NetworkInfo",
            operation: "primaryInterface",
            status: snapshot.primaryIP == nil ? .unavailable : .success,
            reasonCode: snapshot.primaryIP == nil ? "noEligibleIPv4Interface" : "interfaceSelected",
            source: "Darwin/getifaddrs"
        )
    }
}
