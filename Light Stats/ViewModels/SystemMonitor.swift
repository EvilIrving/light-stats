//
//  SystemMonitor.swift
//  Light Stats
//
//  Created on 2024/12/24.
//

import Combine
import Foundation
import LightStatsCore

struct SystemSnapshot {
    let cpuUsage: Double
    let cpuUserUsage: Double
    let cpuSystemUsage: Double
    let coreUsages: [Double]
    let coreTopology: CoreTopology
    let loadAverage: LoadAverage
    /// nil 表示本轮未采集进程榜（弹窗关闭或未到节流间隔），应保留上一次的值。
    let topCPUProcesses: [TopProcess]?
    let gpuUsage: Double?
    let memoryUsage: Double
    let memoryUsed: UInt64
    let memoryTotal: UInt64
    let memoryPressure: MemoryPressureLevel
    let swapUsed: UInt64
    let swapActivityMBs: Double
    let diskUsed: UInt64
    let diskTotal: UInt64
    let diskAvailable: UInt64
    let networkUpload: Double
    let networkDownload: Double
    let cpuTemperature: Double?
    let thermalState: String
    let fanSpeed: Int?
    /// Derived from the fan probe reason — false only when SMC has no fan keys.
    let hasFanHardware: Bool
    /// Internal-battery hardware fact — false on desktop Macs with no battery.
    let hasBatteryHardware: Bool
    let health: HealthScore
    let battery: BatteryInfo
    let sleepBlockers: [SleepBlocker]
    let diskIO: DiskIOStats
    let proxyConfig: ProxyConfig
    let primaryIP: String?
    let exitNode: ExitNode?
    let route: NetworkRoute
    let selfMonitoring: SelfMonitoringSample?
    let selfMonitoringSessionID: String?
}

/// 一个持久化时间桶。常规指标取桶内平均值，网络取峰值，避免漏掉短突发流量。
private struct MetricTrendAccumulator {
    let startedAt: Date
    private var lastSample: MetricTrendSample
    private var weightedDuration: TimeInterval = 0
    private var cpuWeightedTotal: Double = 0
    private var memoryWeightedTotal: Double = 0
    private var gpuWeightedTotal: Double = 0
    private var loadWeightedTotal: Double = 0
    private var networkUpPeak: Double
    private var networkDownPeak: Double

    init(sample: MetricTrendSample) {
        startedAt = sample.timestamp
        lastSample = sample
        networkUpPeak = sample.networkUp
        networkDownPeak = sample.networkDown
    }

    mutating func add(_ sample: MetricTrendSample) {
        let duration = sample.timestamp.timeIntervalSince(lastSample.timestamp)
        if duration > 0 {
            cpuWeightedTotal += (lastSample.cpu + sample.cpu) * 0.5 * duration
            memoryWeightedTotal += (lastSample.memory + sample.memory) * 0.5 * duration
            gpuWeightedTotal += (lastSample.gpu + sample.gpu) * 0.5 * duration
            loadWeightedTotal += (lastSample.load + sample.load) * 0.5 * duration
            weightedDuration += duration
        }
        lastSample = sample
        networkUpPeak = max(networkUpPeak, sample.networkUp)
        networkDownPeak = max(networkDownPeak, sample.networkDown)
    }

    func aggregatedSample(endingAt requestedEnd: Date? = nil) -> MetricTrendSample {
        let bucketEnd = startedAt.addingTimeInterval(MetricTrendStore.sampleInterval)
        let requestedEnd = requestedEnd ?? lastSample.timestamp
        let end = min(max(requestedEnd, lastSample.timestamp), bucketEnd)
        let trailingDuration = end.timeIntervalSince(lastSample.timestamp)
        let totalDuration = weightedDuration + trailingDuration
        let cpuTotal = cpuWeightedTotal + lastSample.cpu * trailingDuration
        let memoryTotal = memoryWeightedTotal + lastSample.memory * trailingDuration
        let gpuTotal = gpuWeightedTotal + lastSample.gpu * trailingDuration
        let loadTotal = loadWeightedTotal + lastSample.load * trailingDuration

        return MetricTrendSample(
            timestamp: startedAt,
            cpu: totalDuration > 0 ? cpuTotal / totalDuration : lastSample.cpu,
            memory: totalDuration > 0 ? memoryTotal / totalDuration : lastSample.memory,
            gpu: totalDuration > 0 ? gpuTotal / totalDuration : lastSample.gpu,
            load: totalDuration > 0 ? loadTotal / totalDuration : lastSample.load,
            networkUp: networkUpPeak,
            networkDown: networkDownPeak
        )
    }
}

private actor MonitorSampler {
    private var cpuInfo: CPUInfo?
    private var networkInfo: NetworkInfo?
    private let exitNodeService = ExitNodeService()
    private let powerService = PowerService()
    private let diskIOService = DiskIOService()
    private let pageRateService = PageRateService()
    private lazy var selfMonitoringService = SelfMonitoringService()
    private var previousHealth: HealthScore?

    private var cachedCoreUsages: [Double] = []
    private var cachedDiskInfo = DiskInfo.Info(total: 0, used: 0, available: 0)
    private var cachedDiskIO: DiskIOStats = .zero
    private var cachedGPUUsage: Double?
    private var cachedCPUTemperature: Double?
    private var cachedFanSpeed: Int?
    private var cachedHasFanHardware = true
    private var cachedBattery: BatteryInfo = .noBattery
    private var cachedSleepBlockers: [SleepBlocker] = []
    private var cachedProxyConfig: ProxyConfig = .none
    private var cachedPrimaryIP: String?
    private var cachedExitNode: ExitNode?

    private func getCPUInfo() -> CPUInfo {
        if let cpuInfo {
            return cpuInfo
        }
        let info = CPUInfo()
        info.warmup()
        cpuInfo = info
        return info
    }

    private func getNetworkInfo() -> NetworkInfo {
        if let networkInfo {
            return networkInfo
        }
        let info = NetworkInfo()
        networkInfo = info
        return info
    }

    func collect(
        plan: MonitorSamplingPlan,
        topProcessCount: Int,
        exitDetectionEnabled: Bool,
        exitProvider: ExitNodeProvider,
        exitCacheTTL: TimeInterval,
        healthToggles: HealthScoreService.DimensionToggles,
        selfMonitoringSessionID: String?
    ) async -> SystemSnapshot {
        let cpuInfo = getCPUInfo()
        let networkInfo = getNetworkInfo()

        async let topProcesses: [TopProcess]? = plan.collectTopProcesses
            ? ProcessStats.getTopCPUProcesses(count: topProcessCount)
            : nil
        async let exitNodeResult: ExitNode? = plan.collectExitNode
            ? exitNodeService.fetch(provider: exitProvider, cacheTTL: exitCacheTTL)
            : nil
        async let batteryResult: BatteryInfo? = plan.collectBattery
            ? powerService.current(includeSystemHealth: plan.includeBatterySystemHealth)
            : nil

        let cpuUsage = cpuInfo.getCPUUsage()
        let loadAverage = CPUInfo.getLoadAverage()
        let coreTopology = cpuInfo.getCoreTopology()
        let detailedMemory = MemoryInfo.getDetailedMemoryInfo()
        let networkStats = networkInfo.getNetworkStats()
        let swapActivityMBs = pageRateService.sample()
        refreshCachedSensors(plan: plan, cpuInfo: cpuInfo, networkInfo: networkInfo)

        if !exitDetectionEnabled {
            cachedExitNode = nil
        } else if let fetchedExitNode = await exitNodeResult {
            cachedExitNode = fetchedExitNode
        }

        let hasBatteryHardware = BatteryHardwarePolicy.shouldShowSurfaces(
            hasInternalBattery: DeviceCapabilities.hasBatteryHardware
        )
        if !hasBatteryHardware {
            cachedBattery = .noBattery
        } else if let freshBattery = await batteryResult {
            cachedBattery = freshBattery
        }

        let route = classifyRoute(proxy: cachedProxyConfig, exit: cachedExitNode)
        let thermalState = ProcessInfo.processInfo.thermalState
        let health = computeSmoothedHealth(
            cpuTotal: cpuUsage.total,
            detailedMemory: detailedMemory,
            swapActivityMBs: swapActivityMBs,
            load1: loadAverage.load1,
            coreCount: coreTopology.totalCores,
            thermalState: thermalState,
            toggles: healthToggles
        )
        let selfMonitoring: SelfMonitoringSample? = if let selfMonitoringSessionID {
            await selfMonitoringService.sample(sessionID: selfMonitoringSessionID)
        } else {
            nil
        }

        return SystemSnapshot(
            cpuUsage: cpuUsage.total,
            cpuUserUsage: cpuUsage.user,
            cpuSystemUsage: cpuUsage.system,
            coreUsages: cachedCoreUsages,
            coreTopology: coreTopology,
            loadAverage: loadAverage,
            topCPUProcesses: await topProcesses,
            gpuUsage: cachedGPUUsage,
            memoryUsage: detailedMemory.usagePercent,
            memoryUsed: detailedMemory.used,
            memoryTotal: detailedMemory.total,
            memoryPressure: detailedMemory.pressureLevel,
            swapUsed: detailedMemory.swapUsed,
            swapActivityMBs: swapActivityMBs,
            diskUsed: cachedDiskInfo.used,
            diskTotal: cachedDiskInfo.total,
            diskAvailable: cachedDiskInfo.available,
            networkUpload: networkStats.uploadSpeed,
            networkDownload: networkStats.downloadSpeed,
            cpuTemperature: cachedCPUTemperature,
            thermalState: String(describing: thermalState),
            fanSpeed: cachedFanSpeed,
            hasFanHardware: cachedHasFanHardware,
            hasBatteryHardware: hasBatteryHardware,
            health: health,
            battery: cachedBattery,
            sleepBlockers: cachedSleepBlockers,
            diskIO: cachedDiskIO,
            proxyConfig: cachedProxyConfig,
            primaryIP: cachedPrimaryIP,
            exitNode: cachedExitNode,
            route: route,
            selfMonitoring: selfMonitoring,
            selfMonitoringSessionID: selfMonitoringSessionID
        )
    }

    private func refreshCachedSensors(
        plan: MonitorSamplingPlan,
        cpuInfo: CPUInfo,
        networkInfo: NetworkInfo
    ) {
        if plan.collectPerCoreCPU {
            cachedCoreUsages = cpuInfo.getPerCoreUsage()
        }
        if plan.collectDisk {
            cachedDiskInfo = DiskInfo.getDiskInfo()
        }
        if plan.collectGPU {
            cachedGPUUsage = GPUInfo.getGPUUsage()
        }
        if plan.collectCPUTemperature {
            cachedCPUTemperature = SMCInfo.getCPUTemperature()
        }
        if plan.collectFan {
            let fanProbe = SMCInfo.getFanProbe()
            cachedFanSpeed = fanProbe.rpm
            cachedHasFanHardware = FanHardwarePolicy.shouldShowSurfaces(reasonCode: fanProbe.reasonCode)
        }
        if plan.collectDiskIO {
            cachedDiskIO = diskIOService.sample()
        }
        if plan.collectSleepBlockers {
            cachedSleepBlockers = SleepAssertionService.currentBlockers()
        }
        if plan.collectNetworkDetails {
            cachedProxyConfig = ProxyDetector.shared.currentProxyConfig()
            cachedPrimaryIP = networkInfo.primaryInterface()?.ip
        }
    }

    private func computeSmoothedHealth(
        cpuTotal: Double,
        detailedMemory: MemoryInfo.DetailedInfo,
        swapActivityMBs: Double,
        load1: Double,
        coreCount: Int,
        thermalState: ProcessInfo.ThermalState,
        toggles: HealthScoreService.DimensionToggles
    ) -> HealthScore {
        let rawHealth = HealthScoreService.compute(
            cpu: cpuTotal,
            memoryPressure: detailedMemory.pressureLevel,
            swapActivityMBs: swapActivityMBs,
            load1: load1,
            coreCount: coreCount,
            temp: cachedCPUTemperature,
            thermalState: thermalState,
            gpu: cachedGPUUsage,
            batteryState: cachedBattery.state,
            batteryPercent: cachedBattery.percent,
            diskIO: cachedDiskIO.readMBs + cachedDiskIO.writeMBs,
            toggles: toggles
        )
        let health = HealthScoreService.smooth(current: rawHealth, previous: previousHealth)
        previousHealth = health
        return health
    }
}

/// Main class for monitoring system statistics
@MainActor
final class SystemMonitor: ObservableObject {

    // MARK: - Panel Readout Properties (published atomically while popover is visible)

    var cpuUsage: Double = 0
    var cpuUserUsage: Double = 0
    var cpuSystemUsage: Double = 0
    var coreUsages: [Double] = []
    var coreTopology: CoreTopology = .unknown
    var loadAverage: LoadAverage = .zero
    var topCPUProcesses: [TopProcess] = []
    var gpuUsage: Double?
    var memoryUsage: Double = 0
    var memoryUsed: UInt64 = 0
    var memoryTotal: UInt64 = 0
    var diskUsed: UInt64 = 0
    var diskTotal: UInt64 = 0
    var diskAvailable: UInt64 = 0
    var networkUpload: Double = 0
    var networkDownload: Double = 0
    var cpuTemperature: Double?
    var fanSpeed: Int?
    /// Optimistic until the first probe; only `noFanKeys` flips this to false.
    private(set) var hasFanHardware = true
    /// Hardware fact from IOPS internal-battery presence; false on battery-less Macs.
    private(set) var hasBatteryHardware = DeviceCapabilities.hasBatteryHardware
    var health: HealthScore = .perfect

    /// 各指标最近一段时间的取值序列，供弹窗 sparkline 折线读取（只读）。
    private(set) var trends: MetricTrends = .empty

    var battery: BatteryInfo = .noBattery
    var sleepBlockers: [SleepBlocker] = []
    var diskIO: DiskIOStats = .zero
    var proxyConfig: ProxyConfig = .none
    var primaryIP: String?
    var exitNode: ExitNode?
    var route: NetworkRoute = .unknown

    let visibility = PopoverVisibilityState()
    let hardwareCapabilities = HardwareCapabilitiesState()

    var lastCapabilityFingerprint: DiagnosticCapabilityFingerprint?
    var lastCapabilityHeartbeatCheckAt: Date = .distantPast

    private let statusBarSubject = CurrentValueSubject<StatusBarSnapshot, Never>(.initial)
    var statusBarMetricsPublisher: AnyPublisher<StatusBarSnapshot, Never> {
        statusBarSubject.eraseToAnyPublisher()
    }
    var currentStatusBarSnapshot: StatusBarSnapshot {
        statusBarSubject.value
    }

    // MARK: - Private Properties

    private var timer: Timer?
    private let sampler = MonitorSampler()
    private let trendStore = MetricTrendStore()
    private var updateTask: Task<Void, Never>?
    private var trendRestoreTask: Task<Void, Never>?
    private var updateGeneration: UInt = 0
    private var pendingUpdate = false
    private var latestSnapshot: SystemSnapshot?
    private var hasUnpublishedPanelSnapshot = false
    private var hasCompletedInitialHardwareProbe = false

    private var trendSamples: [MetricTrendSample] = []
    private var trendAccumulator: MetricTrendAccumulator?
    private var lastTrendWriteAt: Date?
    private var hasRestoredTrendHistory = false

    private(set) var popoverVisible = false
    private(set) var activePopoverTab = 0
    private var lastTopProcessSampleAt: Date = .distantPast
    private var lastDiskSampleAt: Date = .distantPast
    private var lastTemperatureSampleAt: Date = .distantPast

    // MARK: - Singleton

    static let shared = SystemMonitor()

    private init() {}

    // MARK: - Public Methods

    func startMonitoring(interval: TimeInterval = 2.0) {
        stopMonitoring()

        if !hasRestoredTrendHistory {
            restoreTrendHistory()
        }
        requestUpdate()

        let scheduled = Timer.scheduledTimer(withTimeInterval: interval, repeats: true) { [weak self] _ in
            guard let self else { return }
            MainActor.assumeIsolated {
                self.requestUpdate()
            }
        }
        scheduled.tolerance = interval * 0.1
        timer = scheduled
    }

    func stopMonitoring() {
        timer?.invalidate()
        timer = nil
        updateGeneration &+= 1
        updateTask?.cancel()
        updateTask = nil
        trendRestoreTask?.cancel()
        trendRestoreTask = nil
        pendingUpdate = false
    }

    func setPopoverVisible(_ visible: Bool) {
        guard popoverVisible != visible else { return }
        popoverVisible = visible
        visibility.isVisible = visible
        if visible {
            syncPublishedSnapshotIfNeeded()
            lastTopProcessSampleAt = .distantPast
            lastDiskSampleAt = .distantPast
            lastTemperatureSampleAt = .distantPast
            requestUpdate()
        }
    }

    func setActivePopoverTab(_ tab: Int) {
        guard activePopoverTab != tab else { return }
        activePopoverTab = tab
        if popoverVisible, tab == 0 {
            lastTopProcessSampleAt = .distantPast
            lastDiskSampleAt = .distantPast
            requestUpdate()
        }
    }

    func clearPopoverOnlyState() {
        guard !popoverVisible else { return }
        topCPUProcesses.removeAll(keepingCapacity: false)
        sleepBlockers.removeAll(keepingCapacity: false)
        trends = .empty
        hasUnpublishedPanelSnapshot = latestSnapshot != nil
    }

    func syncPublishedSnapshotIfNeeded() {
        guard hasUnpublishedPanelSnapshot, let snapshot = latestSnapshot else { return }
        publishPanelState(from: snapshot)
    }

    // MARK: - Private Methods

    private func requestUpdate() {
        pendingUpdate = true

        guard updateTask == nil else { return }
        let generation = updateGeneration
        updateTask = Task { @MainActor [weak self] in
            guard let self else { return }

            while self.pendingUpdate && !Task.isCancelled {
                self.pendingUpdate = false
                let settings = SettingsManager.shared
                let now = Date()
                let sessionID = PerformanceRecordingManager.shared.sessionIDForCapture(at: now)
                let diagnosticDue = DiagnosticLogService.shouldRecordSample(
                    category: "system",
                    action: "collected",
                    at: now
                )
                let trendBucketDue = self.trendAccumulator.map {
                    now.timeIntervalSince($0.startedAt) >= MetricTrendStore.sampleInterval
                } ?? true

                let plan = MonitorSamplingPlan.resolve(
                    MonitorSamplingPlan.Inputs(
                        popoverVisible: self.popoverVisible,
                        activePopoverTab: self.activePopoverTab,
                        isSelfMonitoring: sessionID != nil,
                        diagnosticSampleDue: diagnosticDue,
                        trendBucketDue: trendBucketDue,
                        hasCompletedInitialHardwareProbe: self.hasCompletedInitialHardwareProbe,
                        hasFanHardware: self.hasFanHardware,
                        hasBatteryHardware: self.hasBatteryHardware,
                        showGPU: settings.showGPU,
                        showDisk: settings.showDisk,
                        showFan: settings.showFan,
                        showBattery: settings.showBattery,
                        showHealth: settings.showHealth,
                        statusBarRunnerEnabled: settings.statusBarRunnerEnabled,
                        runnerDriverMetric: settings.statusBarRunner.driverMetric,
                        healthToggles: settings.healthDimensionToggles,
                        exitNodeDetectionEnabled: settings.exitNodeDetectionEnabled,
                        secondsSinceLastTopProcessSample: now.timeIntervalSince(self.lastTopProcessSampleAt),
                        secondsSinceLastDiskSample: now.timeIntervalSince(self.lastDiskSampleAt),
                        secondsSinceLastTemperatureSample: now.timeIntervalSince(self.lastTemperatureSampleAt)
                    )
                )
                if plan.collectTopProcesses {
                    self.lastTopProcessSampleAt = now
                }
                if plan.collectDisk {
                    self.lastDiskSampleAt = now
                }
                if plan.collectCPUTemperature {
                    self.lastTemperatureSampleAt = now
                }

                let snapshot = await self.sampler.collect(
                    plan: plan,
                    topProcessCount: AppConfig.topCPUProcessCount,
                    exitDetectionEnabled: settings.exitNodeDetectionEnabled,
                    exitProvider: settings.exitNodeProvider,
                    exitCacheTTL: AppConfig.exitNodeCacheTTL,
                    healthToggles: settings.healthDimensionToggles,
                    selfMonitoringSessionID: sessionID
                )
                guard !Task.isCancelled else { break }
                self.hasCompletedInitialHardwareProbe = true
                await self.applySnapshot(snapshot, at: now)
            }

            guard self.updateGeneration == generation else { return }
            self.updateTask = nil
        }
    }

    private func applySnapshot(_ snapshot: SystemSnapshot, at now: Date) async {
        latestSnapshot = snapshot
        hasFanHardware = snapshot.hasFanHardware
        hasBatteryHardware = snapshot.hasBatteryHardware
        if hardwareCapabilities.hasFanHardware != snapshot.hasFanHardware {
            hardwareCapabilities.hasFanHardware = snapshot.hasFanHardware
        }
        if hardwareCapabilities.hasBatteryHardware != snapshot.hasBatteryHardware {
            hardwareCapabilities.hasBatteryHardware = snapshot.hasBatteryHardware
        }

        statusBarSubject.send(StatusBarSnapshot(
            cpu: snapshot.cpuUsage,
            gpu: snapshot.gpuUsage,
            memory: snapshot.memoryUsage,
            disk: snapshot.diskAvailable,
            upload: snapshot.networkUpload,
            download: snapshot.networkDownload,
            fan: snapshot.fanSpeed,
            battery: snapshot.battery,
            health: snapshot.health,
            hasFanHardware: snapshot.hasFanHardware,
            hasBatteryHardware: snapshot.hasBatteryHardware
        ))

        await pushTrends(snapshot, at: now, publishToViews: false)

        if popoverVisible {
            publishPanelState(from: snapshot)
        } else {
            hasUnpublishedPanelSnapshot = true
        }

        recordDiagnosticSnapshot(snapshot, at: now)
        recordSelfMonitoringSnapshot(snapshot)
    }

    private func publishPanelState(from snapshot: SystemSnapshot) {
        objectWillChange.send()
        cpuUsage = snapshot.cpuUsage
        cpuUserUsage = snapshot.cpuUserUsage
        cpuSystemUsage = snapshot.cpuSystemUsage
        if !snapshot.coreUsages.isEmpty {
            coreUsages = snapshot.coreUsages
        }
        coreTopology = snapshot.coreTopology
        loadAverage = snapshot.loadAverage
        if let topProcesses = snapshot.topCPUProcesses {
            topCPUProcesses = topProcesses
        }
        gpuUsage = snapshot.gpuUsage
        memoryUsage = snapshot.memoryUsage
        memoryUsed = snapshot.memoryUsed
        memoryTotal = snapshot.memoryTotal
        diskUsed = snapshot.diskUsed
        diskTotal = snapshot.diskTotal
        diskAvailable = snapshot.diskAvailable
        networkUpload = snapshot.networkUpload
        networkDownload = snapshot.networkDownload
        cpuTemperature = snapshot.cpuTemperature
        fanSpeed = snapshot.fanSpeed
        hasFanHardware = snapshot.hasFanHardware
        hasBatteryHardware = snapshot.hasBatteryHardware
        health = snapshot.health
        battery = snapshot.battery
        sleepBlockers = snapshot.sleepBlockers
        diskIO = snapshot.diskIO
        proxyConfig = snapshot.proxyConfig
        primaryIP = snapshot.primaryIP
        exitNode = snapshot.exitNode
        route = snapshot.route
        trends = makeMetricTrends()
        hasUnpublishedPanelSnapshot = false
    }

    private func restoreTrendHistory() {
        trendRestoreTask = Task { @MainActor [weak self] in
            guard let self else { return }
            let samples = await trendStore.load()
            guard !Task.isCancelled else { return }
            applyRestoredTrends(samples)
            hasRestoredTrendHistory = true
            trendRestoreTask = nil
        }
    }

    private func applyRestoredTrends(_ samples: [MetricTrendSample]) {
        if trendSamples.isEmpty {
            trendSamples = samples
        } else {
            let earliestLive = trendSamples.first?.timestamp ?? .distantFuture
            let historical = samples.filter { $0.timestamp < earliestLive }
            trendSamples = historical + trendSamples
            trimTrendSampleCount()
        }
        if popoverVisible {
            objectWillChange.send()
            trends = makeMetricTrends()
        } else {
            hasUnpublishedPanelSnapshot = true
        }
    }

    private func pushTrends(_ snapshot: SystemSnapshot, at date: Date, publishToViews: Bool = true) async {
        let sample = MetricTrendSample(
            timestamp: date,
            cpu: snapshot.cpuUsage,
            memory: snapshot.memoryUsage,
            gpu: snapshot.gpuUsage ?? 0,
            load: loadUsagePercent(snapshot),
            networkUp: snapshot.networkUpload,
            networkDown: snapshot.networkDownload
        )
        pruneTrendSamples(referenceDate: date)

        guard var accumulator = trendAccumulator else {
            startTrendBucket(with: sample)
            if publishToViews { publishTrends() }
            lastTrendWriteAt = date
            return
        }

        if date.timeIntervalSince(accumulator.startedAt) >= MetricTrendStore.sampleInterval {
            let bucketEnd = accumulator.startedAt.addingTimeInterval(MetricTrendStore.sampleInterval)
            let completedSample = accumulator.aggregatedSample(endingAt: bucketEnd)
            let cutoff = date.addingTimeInterval(-MetricTrendStore.retention)
            let retainsCompletedSample = completedSample.timestamp >= cutoff
            if retainsCompletedSample {
                updateLiveTrendPoint(completedSample)
            }
            startTrendBucket(with: sample)
            if publishToViews { publishTrends() }
            lastTrendWriteAt = date
            let batch = retainsCompletedSample ? [completedSample, sample] : [sample]
            Task.detached(priority: .utility) { [trendStore] in
                await trendStore.saveBatch(batch, referenceDate: date)
            }
        } else {
            accumulator.add(sample)
            trendAccumulator = accumulator
            let aggregatedSample = accumulator.aggregatedSample()
            updateLiveTrendPoint(aggregatedSample)
            if publishToViews { publishTrends() }
        }
    }

    func flushPendingTrendBucket(timeout: TimeInterval = 0.5) {
        guard let accumulator = trendAccumulator else { return }
        let sample = accumulator.aggregatedSample()
        let now = Date()
        let semaphore = DispatchSemaphore(value: 0)
        Task.detached(priority: .userInitiated) { [trendStore] in
            await trendStore.save(sample, referenceDate: now)
            semaphore.signal()
        }
        _ = semaphore.wait(timeout: .now() + timeout)
    }

    private func startTrendBucket(with sample: MetricTrendSample) {
        trendAccumulator = MetricTrendAccumulator(sample: sample)
        trendSamples.append(sample)
        trimTrendSampleCount()
    }

    private func updateLiveTrendPoint(_ sample: MetricTrendSample) {
        if trendSamples.count < 2 {
            trendSamples.append(sample)
        } else {
            trendSamples[trendSamples.count - 1] = sample
        }
        trimTrendSampleCount()
    }

    private func pruneTrendSamples(referenceDate: Date) {
        let cutoff = referenceDate.addingTimeInterval(-MetricTrendStore.retention)
        trendSamples.removeAll { $0.timestamp < cutoff || $0.timestamp > referenceDate }
        trimTrendSampleCount()
    }

    private func trimTrendSampleCount() {
        let excess = trendSamples.count - MetricTrendStore.maximumSampleCount
        guard excess > 0 else { return }
        trendSamples.removeFirst(excess)
    }

    private func publishTrends() {
        trends = makeMetricTrends()
    }

    private func makeMetricTrends() -> MetricTrends {
        MetricTrends(
            cpu: trendSamples.map(\.cpu),
            memory: trendSamples.map(\.memory),
            gpu: trendSamples.map(\.gpu),
            load: trendSamples.map(\.load),
            networkUp: trendSamples.map(\.networkUp),
            networkDown: trendSamples.map(\.networkDown)
        )
    }

    private func loadUsagePercent(_ snapshot: SystemSnapshot) -> Double {
        let coreCount = snapshot.coreTopology.totalCores > 0
            ? snapshot.coreTopology.totalCores
            : max(snapshot.coreUsages.count, 1)
        return min(100, max(0, snapshot.loadAverage.load1 / Double(coreCount) * 100))
    }
}
