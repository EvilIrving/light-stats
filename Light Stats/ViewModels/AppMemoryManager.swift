//
//  AppMemoryManager.swift
//  Light Stats
//
//  Created on 2024/12/24.
//

import Foundation
import AppKit
import Combine
import Darwin

// MARK: - App Memory Manager

/// Manages user application information and memory usage
@MainActor
final class AppMemoryManager: ObservableObject {

    /// 进行中的终止请求。AppDelegate 用它判断面板失焦时，焦点是否被「正在被关闭的目标应用」
    /// 合法截走（例如弹确认框并置前）。这属于正常情况，与无理由失焦区分开。
    struct ActiveTermination {
        let appName: String
        let bundleIdentifier: String?
        let pid: pid_t
        let forced: Bool
    }

    struct PinnedBatchResult {
        let requested: Int
        let failedApps: [AppGroup]
    }

    private var activeTerminations: [pid_t: ActiveTermination] = [:]

    var activeTermination: ActiveTermination? {
        activeTerminations.values.first
    }

    func activeTermination(matchingBundleIdentifier bundleId: String?, pid: pid_t) -> ActiveTermination? {
        if let exact = activeTerminations[pid] {
            return exact
        }
        if let bundleId, !bundleId.isEmpty,
           let byBundle = activeTerminations.values.first(where: { $0.bundleIdentifier == bundleId }) {
            return byBundle
        }
        return activeTerminations.values.first
    }

    @Published var runningApps: [AppGroup] = []
    /// Currently running members of the pinned batch-quit group (may be empty).
    @Published var pinnedRunningApps: [AppGroup] = []
    @Published var totalMemoryUsed: UInt64 = 0
    @Published var totalMemory: UInt64 = 0
    @Published var appCount: Int = 0
    @Published private(set) var sampleRevision: UInt64 = 0
    @Published private(set) var hasCompletedSampleInSession = false

    // Detailed memory info
    @Published var detailedMemory: MemoryInfo.DetailedInfo?
    @Published var memoryPressure: MemoryPressureLevel = .normal

    private(set) var isPopoverVisible = false
    private(set) var activePopoverTab = 0
    var isActivelyPolling: Bool { timer != nil }

    var pinnedTotalMemoryBytes: UInt64 {
        CleanupPinnedGroupPolicy.totalMemoryBytes(pinnedMembers: pinnedRunningApps)
    }

    var totalTerminableAppCount: Int {
        runningApps.filter(\.isTerminable).count + pinnedRunningApps.filter(\.isTerminable).count
    }

    // 存储所有 top 进程信息，用于子进程查询
    private var allTopProcesses: [TopProcessInfo] = []
    private var topProcessByPid: [pid_t: TopProcessInfo] = [:]

    private var timer: Timer?
    private var monitorInterval: TimeInterval = AppConfig.appMemoryRefreshInterval
    private var isMonitoring = false
    private var isUpdating = false
    private var needsAnotherUpdate = false
    private var needsFreshSample = false
    private var activeUpdateTask: Task<Void, Never>?
    private var updateGeneration = 0

    static let shared = AppMemoryManager()

    /// ProcessService 实例
    private let processService: ProcessServiceProtocol

    /// Installed launchd jobs, for the background processes that carry no application bundle.
    private let launchdJobRegistry: LaunchdJobRegistry

    private let runningApplicationsProvider: (() -> [RunningApplicationSnapshot])?

    /// 默认图标（缓存）
    private lazy var defaultAppIcon: NSImage = {
        NSImage(systemSymbolName: "app", accessibilityDescription: nil) ?? NSImage()
    }()

    private lazy var defaultGearIcon: NSImage = {
        NSImage(systemSymbolName: "gearshape", accessibilityDescription: nil) ?? NSImage()
    }()

    init(
        processService: ProcessServiceProtocol? = nil,
        runningApplicationsProvider: (() -> [RunningApplicationSnapshot])? = nil
    ) {
        self.processService = processService ?? ProcessService.shared
        self.launchdJobRegistry = LaunchdJobRegistry.shared
        self.runningApplicationsProvider = runningApplicationsProvider
        totalMemory = ProcessInfo.processInfo.physicalMemory
    }

    func setPopoverVisible(_ visible: Bool, interval: TimeInterval? = nil) {
        let visibilityChanged = isPopoverVisible != visible
        isPopoverVisible = visible
        if let interval {
            monitorInterval = interval
        }
        reconcileMonitoringState(triggerImmediateSample: visible && visibilityChanged)
    }

    func setActivePopoverTab(_ tab: Int, interval: TimeInterval? = nil) {
        let tabChanged = activePopoverTab != tab
        activePopoverTab = tab
        if let interval {
            monitorInterval = interval
        }
        reconcileMonitoringState(triggerImmediateSample: tab == 1 && tabChanged)
    }

    func startMonitoring(interval: TimeInterval? = nil) {
        let refreshInterval = interval ?? monitorInterval
        let shouldRestartTimer = timer == nil || abs(refreshInterval - monitorInterval) > 0.001

        if !isMonitoring {
            isMonitoring = true
            monitorInterval = refreshInterval
            scheduleTimer(interval: refreshInterval)
            queueUpdate()
            return
        }

        if shouldRestartTimer {
            monitorInterval = refreshInterval
            scheduleTimer(interval: refreshInterval)
        }
    }

    func stopMonitoring() {
        isPopoverVisible = false
        purgePopoverState()
    }

    func purgePopoverState() {
        guard !isPopoverVisible else { return }
        stopActivePolling(cancelInFlightSample: true)
        hasCompletedSampleInSession = false
        allTopProcesses.removeAll(keepingCapacity: false)
        topProcessByPid.removeAll(keepingCapacity: false)
        runningApps.removeAll(keepingCapacity: false)
        pinnedRunningApps.removeAll(keepingCapacity: false)
        detailedMemory = nil
        appCount = 0
        installedOwnerCache.removeAll(keepingCapacity: false)
        iconCache.removeAll(keepingCapacity: false)
        launchdJobRegistry.clearCache()
        Task.detached(priority: .utility) {
            await ProcessSampler.shared.clearCache()
            _ = malloc_zone_pressure_relief(nil, 0)
        }
    }

    private func reconcileMonitoringState(triggerImmediateSample: Bool) {
        guard isPopoverVisible else {
            stopActivePolling(cancelInFlightSample: true)
            return
        }
        if activePopoverTab == 1 {
            let wasPolling = isMonitoring && timer != nil
            if !wasPolling {
                isMonitoring = true
                scheduleTimer(interval: monitorInterval)
            }
            if !wasPolling || triggerImmediateSample || !hasCompletedSampleInSession {
                queueUpdate()
            }
        } else {
            stopActivePolling(cancelInFlightSample: false)
            if !hasCompletedSampleInSession {
                queueUpdate()
            }
        }
    }

    private func stopActivePolling(cancelInFlightSample: Bool) {
        isMonitoring = false
        timer?.invalidate()
        timer = nil
        if cancelInFlightSample {
            updateGeneration += 1
            activeUpdateTask?.cancel()
            activeUpdateTask = nil
            isUpdating = false
            needsAnotherUpdate = false
            needsFreshSample = false
        }
    }

    func updateRunningApps(forceRefresh: Bool = false) async {
        queueUpdate(forceRefresh: forceRefresh)
        await activeUpdateTask?.value
    }

    private func scheduleTimer(interval: TimeInterval) {
        timer?.invalidate()
        let scheduled = Timer.scheduledTimer(withTimeInterval: interval, repeats: true) { [weak self] _ in
            guard let self else { return }
            MainActor.assumeIsolated {
                self.queueUpdate()
            }
        }
        scheduled.tolerance = interval * 0.1
        timer = scheduled
    }

    private func queueUpdate(forceRefresh: Bool = false) {
        needsAnotherUpdate = true
        if forceRefresh {
            needsFreshSample = true
        }

        guard activeUpdateTask == nil else { return }
        updateGeneration += 1
        let generation = updateGeneration
        activeUpdateTask = Task { @MainActor [weak self] in
            guard let self else { return }
            await self.runUpdateLoop()
            guard self.updateGeneration == generation else { return }
            self.activeUpdateTask = nil
        }
    }

    private func runUpdateLoop() async {
        while needsAnotherUpdate && !Task.isCancelled {
            needsAnotherUpdate = false
            let forceRefresh = needsFreshSample
            needsFreshSample = false
            isUpdating = true
            await updateRunningAppsInternal(forceRefresh: forceRefresh)
            guard !Task.isCancelled else { return }
            isUpdating = false
        }
    }

    private func updateRunningAppsInternal(forceRefresh: Bool) async {
        let topProcesses = await processService.getTopMemoryProcesses(count: 0, forceRefresh: forceRefresh)
        guard !Task.isCancelled else { return }

        let guiSnapshots = captureRunningApplicationSnapshots()
        let cachedIconsBox = UncheckedSendableBox(value: iconCache)
        let cachedOwnersBox = UncheckedSendableBox(value: installedOwnerCache)
        let fallbackIconBox = UncheckedSendableBox(value: defaultAppIcon)
        let registry = launchdJobRegistry

        let prepared = await Task.detached(priority: .userInitiated) {
            CleanupAssetPreparer.prepare(
                guiSnapshots: guiSnapshots,
                topProcesses: topProcesses,
                cachedIcons: cachedIconsBox.value,
                cachedOwners: cachedOwnersBox.value,
                defaultAppIcon: fallbackIconBox.value,
                registry: registry
            )
        }.value
        guard !Task.isCancelled else { return }

        iconCache = prepared.updatedIcons
        installedOwnerCache = prepared.updatedOwners
        let built = buildAppGroups(
            preparedCandidates: prepared.candidates,
            topProcesses: topProcesses,
            labelsByPid: prepared.labelsByPid
        )
        let detailedInfo = prepared.detailedInfo

        runningApps = built.apps
        pinnedRunningApps = built.pinnedMembers
        allTopProcesses = topProcesses
        topProcessByPid = Dictionary(
            topProcesses.map { ($0.pid, $0) },
            uniquingKeysWith: { first, _ in first }
        )
        sampleRevision &+= 1
        hasCompletedSampleInSession = true
        appCount = built.apps.count + built.pinnedMembers.count
        detailedMemory = detailedInfo
        totalMemoryUsed = detailedInfo.used
        memoryPressure = detailedInfo.pressureLevel
        DiagnosticLogService.recordSample(
            category: "processMemory",
            action: "collected",
            fields: [
                "appCount": .privateValue(.integer(Int64(appCount))),
                "totalBytes": .privateValue(.unsignedInteger(detailedInfo.total)),
                "usedBytes": .privateValue(.unsignedInteger(detailedInfo.used)),
                "usagePercent": .privateValue(.double(detailedInfo.usagePercent)),
                "compressedBytes": .privateValue(.unsignedInteger(detailedInfo.compressed)),
                "pressure": .privateValue(.string(String(describing: detailedInfo.pressureLevel))),
                "swapUsedBytes": .privateValue(.unsignedInteger(detailedInfo.swapUsed))
            ]
        )
    }

    // MARK: - App Control

    /// Terminate an app group
    func terminateApp(_ app: AppGroup) -> Bool {
        activeTerminations[app.id] = Self.makeActiveTermination(app, forced: false)
        defer { activeTerminations.removeValue(forKey: app.id) }
        recordTerminationRequested(app, forced: false)
        let success = processService.terminateApp(app)
        recordTermination(app, forced: false, success: success)
        return success
    }

    /// Force terminate an app group
    func forceTerminateApp(_ app: AppGroup) -> Bool {
        activeTerminations[app.id] = Self.makeActiveTermination(app, forced: true)
        defer { activeTerminations.removeValue(forKey: app.id) }
        recordTerminationRequested(app, forced: true)
        let success = processService.forceTerminateApp(app)
        recordTermination(app, forced: true, success: success)
        return success
    }

    /// Force terminate an app group, wait briefly for kernel reap, then force-refresh the list.
    func forceTerminateAppAsync(_ app: AppGroup) async -> Bool {
        let startedAt = Date()
        activeTerminations[app.id] = Self.makeActiveTermination(app, forced: true)
        defer { activeTerminations.removeValue(forKey: app.id) }
        recordTerminationRequested(app, forced: true)
        let success = await processService.forceTerminateAppAsync(app)
        recordTermination(
            app,
            forced: true,
            success: success,
            durationMilliseconds: Int(Date().timeIntervalSince(startedAt) * 1_000)
        )
        await updateRunningApps(forceRefresh: true)
        return success
    }

    /// Async graceful terminate (never escalates main app to SIGKILL automatically).
    func terminateAppAsync(_ app: AppGroup, refresh: Bool = true) async -> Bool {
        let startedAt = Date()
        activeTerminations[app.id] = Self.makeActiveTermination(app, forced: false)
        defer { activeTerminations.removeValue(forKey: app.id) }
        recordTerminationRequested(app, forced: false)
        let success = await processService.terminateAppAsync(app)
        recordTermination(
            app,
            forced: false,
            success: success,
            durationMilliseconds: Int(Date().timeIntervalSince(startedAt) * 1_000)
        )
        if (success || !isAppAlive(app)) && refresh {
            await updateRunningApps(forceRefresh: true)
        }
        return success
    }

    // MARK: - Pinned batch-quit group

    func pinApp(_ app: AppGroup) {
        guard CleanupPinnedGroupPolicy.canPin(app),
              let key = CleanupPinnedGroupPolicy.memberKey(for: app) else { return }
        let result = CleanupPinnedGroupPolicy.inserting(key, into: SettingsManager.shared.cleanupPinnedApps)
        guard result.changed else { return }
        SettingsManager.shared.cleanupPinnedApps = result.keys
        applyPinnedPartition(pinnedKeys: Set(result.keys))
    }

    func unpinApp(_ app: AppGroup) {
        guard let key = CleanupPinnedGroupPolicy.memberKey(for: app) else { return }
        let result = CleanupPinnedGroupPolicy.removing(key, from: SettingsManager.shared.cleanupPinnedApps)
        guard result.changed else { return }
        SettingsManager.shared.cleanupPinnedApps = result.keys
        applyPinnedPartition(pinnedKeys: Set(result.keys))
    }

    func acceptPinnedDrop(payload: String) -> Bool {
        let candidates = runningApps + pinnedRunningApps
        guard let key = CleanupPinnedGroupPolicy.validatedDropKey(payload, among: candidates),
              let app = candidates.first(where: { CleanupPinnedGroupPolicy.memberKey(for: $0) == key })
        else { return false }
        pinApp(app)
        return true
    }

    /// Concurrent batch quit for the pinned group. One fresh sample at the end.
    func terminatePinnedAppsAsync() async -> PinnedBatchResult {
        let plan = CleanupPinnedGroupPolicy.batchTerminationPlan(from: pinnedRunningApps)
        guard !plan.isEmpty else { return PinnedBatchResult(requested: 0, failedApps: []) }
        DiagnosticLogService.record(
            category: "process",
            action: "pinnedBatchRequested",
            fields: ["count": String(plan.count)]
        )
        let tasks: [(AppGroup, Task<Bool, Never>)] = plan.map { app in
            (app, Task { @MainActor in
                await self.terminateAppAsync(app, refresh: false)
            })
        }
        var failedApps: [AppGroup] = []
        for (app, task) in tasks {
            let success = await task.value
            if !success {
                failedApps.append(app)
            }
        }
        await updateRunningApps(forceRefresh: true)
        DiagnosticLogService.record(
            level: failedApps.isEmpty ? .info : .error,
            category: "process",
            action: "pinnedBatchCompleted",
            fields: [
                "requested": String(plan.count),
                "failed": String(failedApps.count)
            ]
        )
        return PinnedBatchResult(requested: plan.count, failedApps: failedApps)
    }

    /// Check if a process is still running
    func isProcessAlive(_ pid: pid_t) -> Bool {
        processService.isProcessAlive(pid)
    }

    /// Check if the sampled app group's main process (same identity, not a reused PID) is still running.
    func isAppAlive(_ app: AppGroup) -> Bool {
        processService.isAppAlive(app)
    }

    /// Every sampled member of an app group, the owning process first.
    ///
    /// The expanded list is the group's own detail, so it must include the process the row's
    /// count and close button refer to; excluding it left the list one short of the count.
    /// - Parameter app: The app group
    /// - Returns: Array of TopProcessInfo for the group's members
    func hasExpandableMembers(for app: AppGroup) -> Bool {
        guard app.allPids.count > 1 else { return false }
        var matched = 0
        for pid in app.allPids where topProcessByPid[pid] != nil {
            matched += 1
            if matched > 1 { return true }
        }
        return false
    }

    func groupMembers(for app: AppGroup) -> [TopProcessInfo] {
        let members = app.allPids.compactMap { topProcessByPid[$0] }
        return ChildProcessDisplayPolicy.orderedMembers(members, ownerPID: app.id)
    }

    private var installedOwnerCache: [String: BackgroundOwnerPolicy.Owner?] = [:]
    private var iconCache: [String: NSImage] = [:]
}

nonisolated private struct UncheckedSendableBox<Value>: @unchecked Sendable {
    let value: Value
}

private extension AppMemoryManager {

    func applyPinnedPartition(pinnedKeys: Set<String>) {
        let split = CleanupPinnedGroupPolicy.repartition(
            top: runningApps,
            pinnedMembers: pinnedRunningApps,
            pinnedKeys: pinnedKeys
        )
        runningApps = split.top
        pinnedRunningApps = split.pinnedMembers
    }

    static func makeActiveTermination(_ app: AppGroup, forced: Bool) -> ActiveTermination {
        ActiveTermination(
            appName: app.name,
            bundleIdentifier: app.bundleIdentifier,
            pid: app.id,
            forced: forced
        )
    }

    func recordTerminationRequested(_ app: AppGroup, forced: Bool) {
        DiagnosticLogService.record(
            category: "process",
            action: "terminationRequested",
            fields: [
                "name": app.name,
                "pid": String(app.id),
                "bundleIdentifier": app.bundleIdentifier ?? "none",
                "processCount": String(app.processCount),
                "forced": String(forced),
                "frontmostBundleIdentifier": NSWorkspace.shared.frontmostApplication?.bundleIdentifier ?? "none",
                "lightStatsActive": String(NSApp.isActive)
            ]
        )
    }

    func recordTermination(
        _ app: AppGroup,
        forced: Bool,
        success: Bool,
        durationMilliseconds: Int? = nil
    ) {
        var fields = [
            "name": app.name,
            "pid": String(app.id),
            "bundleIdentifier": app.bundleIdentifier ?? "none",
            "forced": String(forced),
            "success": String(success)
        ]
        if let durationMilliseconds {
            fields["durationMilliseconds"] = String(durationMilliseconds)
        }
        DiagnosticLogService.record(
            level: success ? .info : .error,
            category: "process",
            action: "terminationCompleted",
            fields: fields
        )
    }

    func captureRunningApplicationSnapshots() -> [RunningApplicationSnapshot] {
        if let runningApplicationsProvider {
            return runningApplicationsProvider()
        }
        return NSWorkspace.shared.runningApplications.compactMap { app in
            let policy = app.activationPolicy
            guard policy == .regular || policy == .accessory else { return nil }
            let pid = app.processIdentifier
            guard pid > 0 else { return nil }
            let rawLocalized = app.localizedName
            let resolvedName = rawLocalized ?? processService.getProcessName(for: pid) ?? "Unknown"
            return RunningApplicationSnapshot(
                pid: pid,
                name: resolvedName,
                rawLocalizedName: rawLocalized,
                bundlePath: app.bundleURL?.path,
                executablePath: app.executableURL?.path,
                bundleIdentifier: app.bundleIdentifier,
                isRegularActivation: policy == .regular
            )
        }
    }

    func buildAppGroups(
        preparedCandidates: [PreparedMonitoredCandidate],
        topProcesses: [TopProcessInfo],
        labelsByPid: [pid_t: String]
    ) -> (apps: [AppGroup], pinnedMembers: [AppGroup]) {
        let monitoredApps = preparedCandidates.map { item in
            MonitoredAppCandidate(
                pid: item.pid,
                name: item.name,
                icon: item.icon,
                bundleIdentifier: item.canonicalBundleInfo.bundleId,
                bundlePath: item.canonicalBundleInfo.bundlePath,
                execPath: item.canonicalBundleInfo.execPath,
                bundleInfo: item.canonicalBundleInfo,
                activationPolicy: item.isRegularActivation ? .regular : .accessory
            )
        }
        var monitoredByKey: [String: MonitoredAppCandidate] = [:]
        var monitoredByPid: [pid_t: String] = [:]
        var monitoredByBundleId: [String: String] = [:]
        var monitoredByBundlePath: [String: String] = [:]

        for candidate in monitoredApps {
            let key = candidate.groupKey
            if let existing = monitoredByKey[key] {
                monitoredByKey[key] = preferredMonitoredCandidate(existing, candidate)
            } else {
                monitoredByKey[key] = candidate
            }
            monitoredByPid[candidate.pid] = key
            if let bundleId = candidate.bundleInfo.bundleId, monitoredByBundleId[bundleId] == nil {
                monitoredByBundleId[bundleId] = key
            }
            if let bundlePath = candidate.bundleInfo.bundlePath, monitoredByBundlePath[bundlePath] == nil {
                monitoredByBundlePath[bundlePath] = key
            }
        }

        var accumulators: [String: AppGroupAccumulator] = [:]
        var backgroundProcesses: [TopProcessInfo] = []
        let pidToBundleInfo = Dictionary(topProcesses.map { ($0.pid, $0.bundleInfo) }, uniquingKeysWith: { first, _ in first })
        let parentByPid = Dictionary(topProcesses.map { ($0.pid, $0.parentPid) }, uniquingKeysWith: { first, _ in first })

        for process in topProcesses {
            let responsiblePid = process.responsiblePid
            let processBundleInfo = process.bundleInfo
            let responsibleBundleInfo = pidToBundleInfo[responsiblePid]

            if let resolution = ProcessAttributionPolicy.resolveGroup(
                for: process,
                responsiblePid: responsiblePid,
                processBundleInfo: processBundleInfo,
                responsibleBundleInfo: responsibleBundleInfo,
                monitoredByPid: monitoredByPid,
                monitoredByBundleId: monitoredByBundleId,
                monitoredByBundlePath: monitoredByBundlePath,
                parentByPid: parentByPid
            ) {
                let groupKey = resolution.groupKey
                if accumulators[groupKey] == nil, let candidate = monitoredByKey[groupKey] {
                    accumulators[groupKey] = AppGroupAccumulator(candidate: candidate)
                }
                accumulators[groupKey]?.add(process, attributionSource: resolution.source)
            } else if shouldShowProcess(
                processBundleInfo,
                processName: ChildProcessDisplayPolicy.executableName(forCommand: process.command)
            ) {
                backgroundProcesses.append(process)
            }
        }

        var backgroundAccumulator = BackgroundProcessAccumulator(defaultIcon: defaultGearIcon)
        let backgroundOwners = BackgroundOwnerPolicy.resolveOwners(
            for: backgroundProcesses,
            parentByPid: parentByPid
        ) { process in
            backgroundOwner(for: process, launchdLabel: labelsByPid[process.pid])
        }
        for process in backgroundProcesses {
            backgroundAccumulator.add(process, owner: backgroundOwners[process.pid])
        }

        var groups = accumulators.values.compactMap { $0.makeAppGroup() }
        if let backgroundGroup = backgroundAccumulator.makeAppGroup() {
            groups.append(backgroundGroup)
        }
        let sortedGroups = CleanupPinnedGroupPolicy.sortedGroups(groups)
        let pinnedKeys = Set(SettingsManager.shared.cleanupPinnedApps)
        let split = CleanupPinnedGroupPolicy.partition(sortedGroups, pinnedKeys: pinnedKeys)
        return (split.top, split.pinnedMembers)
    }

    func backgroundOwner(
        for process: TopProcessInfo,
        launchdLabel: String?
    ) -> BackgroundOwnerPolicy.Owner? {
        if let appOwner = BackgroundOwnerPolicy.owner(
            for: process,
            launchdLabel: launchdLabel,
            resolve: { installedOwnerCache[$0] ?? nil }
        ) {
            return appOwner
        }
        return BackgroundOwnerPolicy.launchdServiceOwner(forLabel: launchdLabel)
    }

    func preferredMonitoredCandidate(
        _ lhs: MonitoredAppCandidate,
        _ rhs: MonitoredAppCandidate
    ) -> MonitoredAppCandidate {
        let lhsScore = monitoredCandidateScore(lhs)
        let rhsScore = monitoredCandidateScore(rhs)
        if lhsScore == rhsScore {
            return lhs.pid <= rhs.pid ? lhs : rhs
        }
        return lhsScore > rhsScore ? lhs : rhs
    }

    func monitoredCandidateScore(_ candidate: MonitoredAppCandidate) -> Int {
        var score = 0
        switch candidate.activationPolicy {
        case .regular:
            score += 200
        case .accessory:
            score += 100
        default:
            break
        }
        if !isLikelyHelperCandidateName(candidate.name) {
            score += 40
        }
        if candidate.bundleInfo.bundleId != nil {
            score += 20
        }
        if candidate.bundleInfo.bundlePath != nil {
            score += 10
        }
        return score
    }

    func isLikelyHelperCandidateName(_ name: String) -> Bool {
        let lowerName = name.lowercased()
        let helperKeywords = ["helper", "renderer", "gpu", "plugin", "utility", "extension"]
        return helperKeywords.contains { lowerName.contains($0) }
    }
}
