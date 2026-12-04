//
//  AppMemoryManager.swift
//  Light Stats
//
//  Created on 2024/12/24.
//

import Foundation
import AppKit
import Combine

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

    // Detailed memory info
    @Published var detailedMemory: MemoryInfo.DetailedInfo?
    @Published var memoryPressure: MemoryPressureLevel = .normal

    var pinnedTotalMemoryBytes: UInt64 {
        CleanupPinnedGroupPolicy.totalMemoryBytes(pinnedMembers: pinnedRunningApps)
    }

    var totalTerminableAppCount: Int {
        runningApps.filter(\.isTerminable).count + pinnedRunningApps.filter(\.isTerminable).count
    }

    // 存储所有 top 进程信息，用于子进程查询
    private var allTopProcesses: [TopProcessInfo] = []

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

    /// 默认图标（缓存）
    private lazy var defaultAppIcon: NSImage = {
        NSImage(systemSymbolName: "app", accessibilityDescription: nil) ?? NSImage()
    }()

    private lazy var defaultGearIcon: NSImage = {
        NSImage(systemSymbolName: "gearshape", accessibilityDescription: nil) ?? NSImage()
    }()

    private init(processService: ProcessServiceProtocol? = nil) {
        self.processService = processService ?? ProcessService.shared
        self.launchdJobRegistry = LaunchdJobRegistry.shared
        totalMemory = ProcessInfo.processInfo.physicalMemory
    }

    func startMonitoring(interval: TimeInterval? = nil) {
        let refreshInterval = interval ?? AppConfig.appMemoryRefreshInterval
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
        isMonitoring = false
        timer?.invalidate()
        timer = nil
        updateGeneration += 1
        activeUpdateTask?.cancel()
        activeUpdateTask = nil
        isUpdating = false
        needsAnotherUpdate = false
        needsFreshSample = false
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
        // Step 1: Collect process memory, launchd job table, and detailed memory off MainActor.
        let topProcesses = await processService.getTopMemoryProcesses(count: 0, forceRefresh: forceRefresh)
        guard !Task.isCancelled else { return }

        let registry = launchdJobRegistry
        let (launchdSnapshot, detailedInfo) = await Task.detached(priority: .userInitiated) {
            (registry.snapshot(), MemoryInfo.getDetailedMemoryInfo())
        }.value
        guard !Task.isCancelled else { return }

        // Step 2: Get running GUI apps for icons and bundle identifiers
        let workspace = NSWorkspace.shared
        let guiApps = workspace.runningApplications

        let built = buildAppGroups(
            guiApps: guiApps,
            topProcesses: topProcesses,
            launchdSnapshot: launchdSnapshot
        )

        runningApps = built.apps
        pinnedRunningApps = built.pinnedMembers
        allTopProcesses = topProcesses
        sampleRevision &+= 1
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

    private func applyPinnedPartition(pinnedKeys: Set<String>) {
        let split = CleanupPinnedGroupPolicy.repartition(
            top: runningApps,
            pinnedMembers: pinnedRunningApps,
            pinnedKeys: pinnedKeys
        )
        runningApps = split.top
        pinnedRunningApps = split.pinnedMembers
    }

    private static func makeActiveTermination(_ app: AppGroup, forced: Bool) -> ActiveTermination {
        ActiveTermination(
            appName: app.name,
            bundleIdentifier: app.bundleIdentifier,
            pid: app.id,
            forced: forced
        )
    }

    private func recordTerminationRequested(_ app: AppGroup, forced: Bool) {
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

    private func recordTermination(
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
    func groupMembers(for app: AppGroup) -> [TopProcessInfo] {
        let pidSet = Set(app.allPids)
        let members = allTopProcesses.filter { pidSet.contains($0.pid) }
        return ChildProcessDisplayPolicy.orderedMembers(members, ownerPID: app.id)
    }

    private var installedOwnerCache: [String: BackgroundOwnerPolicy.Owner?] = [:]
}

private extension AppMemoryManager {

    func buildAppGroups(
        guiApps: [NSRunningApplication],
        topProcesses: [TopProcessInfo],
        launchdSnapshot: LaunchdJobRegistry.Snapshot
    ) -> (apps: [AppGroup], pinnedMembers: [AppGroup]) {
        let monitoredApps = buildMonitoredAppCandidates(from: guiApps)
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
            backgroundOwner(for: process, launchdSnapshot: launchdSnapshot)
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

    /// The installed application or launchd service behind a process that no running application claims.
    ///
    /// A background process is attributed through installed applications first (bundle id or launchd
    /// job label), then falls back to the launchd service name when a plist owns a non-bundled daemon.
    func backgroundOwner(
        for process: TopProcessInfo,
        launchdSnapshot: LaunchdJobRegistry.Snapshot
    ) -> BackgroundOwnerPolicy.Owner? {
        let label = launchdSnapshot.label(forProgramPath: process.command, arguments: process.arguments)
        if let appOwner = BackgroundOwnerPolicy.owner(
            for: process,
            launchdLabel: label,
            resolve: installedAppOwner(for:)
        ) {
            return appOwner
        }
        return BackgroundOwnerPolicy.launchdServiceOwner(forLabel: label)
    }

    func installedAppOwner(for bundleIdentifier: String) -> BackgroundOwnerPolicy.Owner? {
        if let cached = installedOwnerCache[bundleIdentifier] {
            return cached
        }
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleIdentifier) else {
            installedOwnerCache[bundleIdentifier] = .some(nil)
            return nil
        }
        let name = FileManager.default.displayName(atPath: url.path)
        let owner = BackgroundOwnerPolicy.Owner(
            key: bundleIdentifier,
            name: name.hasSuffix(".app") ? String(name.dropLast(4)) : name
        )
        installedOwnerCache[bundleIdentifier] = owner
        return owner
    }

    func buildMonitoredAppCandidates(from guiApps: [NSRunningApplication]) -> [MonitoredAppCandidate] {
        guiApps.compactMap { app in
            guard app.activationPolicy == .regular || app.activationPolicy == .accessory else { return nil }
            let pid = app.processIdentifier
            guard pid > 0 else { return nil }

            let guiBundlePath = app.bundleURL?.path
            let guiExecPath = app.executableURL?.path
            let guiBundleId = app.bundleIdentifier
            let guiBundleInfo = ProcessBundleInfo(execPath: guiExecPath, bundlePath: guiBundlePath, bundleId: guiBundleId)
            guard shouldShowProcess(guiBundleInfo, processName: app.localizedName) else { return nil }

            // Canonicalize helper/accessory processes to the root app bundle whenever possible.
            let resolvedBundleInfo = guiExecPath.map(ProcessBundleResolver.resolve) ?? guiBundleInfo
            let canonicalBundleInfo = ProcessBundleInfo(
                execPath: resolvedBundleInfo.execPath ?? guiExecPath,
                bundlePath: resolvedBundleInfo.bundlePath ?? guiBundlePath,
                bundleId: resolvedBundleInfo.bundleId ?? guiBundleId
            )

            return MonitoredAppCandidate(
                pid: pid,
                name: app.localizedName ?? processService.getProcessName(for: pid) ?? "Unknown",
                icon: app.icon ?? defaultAppIcon,
                bundleIdentifier: canonicalBundleInfo.bundleId,
                bundlePath: canonicalBundleInfo.bundlePath,
                execPath: canonicalBundleInfo.execPath,
                bundleInfo: canonicalBundleInfo,
                activationPolicy: app.activationPolicy
            )
        }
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

private struct MonitoredAppCandidate {
    let pid: pid_t
    let name: String
    let icon: NSImage
    let bundleIdentifier: String?
    let bundlePath: String?
    let execPath: String?
    let bundleInfo: ProcessBundleInfo
    let activationPolicy: NSApplication.ActivationPolicy

    var groupKey: String {
        if let bundleId = bundleInfo.bundleId, !bundleId.isEmpty {
            return "bundle:\(bundleId)"
        }
        if let bundlePath = bundleInfo.bundlePath, !bundlePath.isEmpty {
            return "path:\(bundlePath)"
        }
        return "app:\(pid)"
    }
}

private struct AppGroupAccumulator {
    private let candidate: MonitoredAppCandidate
    private(set) var assignedProcesses: [TopProcessInfo] = []
    private var pidSet: Set<pid_t>
    private var terminablePidSet: Set<pid_t>

    init(candidate: MonitoredAppCandidate) {
        self.candidate = candidate
        self.pidSet = [candidate.pid]
        self.terminablePidSet = [candidate.pid]
    }

    mutating func add(_ process: TopProcessInfo, attributionSource: ProcessAttributionSource) {
        assignedProcesses.append(process)
        pidSet.insert(process.pid)
        if attributionSource.canTerminateWithApp {
            terminablePidSet.insert(process.pid)
        }
    }

    func makeAppGroup() -> AppGroup? {
        let sortedProcesses = assignedProcesses.sorted { lhs, rhs in
            if lhs.memoryBytes == rhs.memoryBytes {
                return lhs.pid < rhs.pid
            }
            return (lhs.memoryBytes ?? 0) > (rhs.memoryBytes ?? 0)
        }
        let memory = ProcessMemorySummary(sortedProcesses.map(\.memoryBytes))

        let allPids = pidSet.sorted()
        let terminablePids = terminablePidSet.sorted()
        return AppGroup(
            id: candidate.pid,
            name: candidate.name,
            icon: candidate.icon,
            totalMemoryBytes: memory.knownBytes,
            processCount: allPids.count,
            allPids: allPids,
            terminablePids: terminablePids,
            isTerminable: sortedProcesses.contains { $0.identity.pid == candidate.pid },
            bundleIdentifier: candidate.bundleIdentifier,
            bundlePath: candidate.bundlePath,
            execPath: candidate.execPath,
            processIdentities: Dictionary(sortedProcesses.map { ($0.pid, $0.identity) }, uniquingKeysWith: { first, _ in first }),
            unavailableMemoryCount: memory.unavailableCount
                + (sortedProcesses.contains { $0.pid == candidate.pid } ? 0 : 1)
        )
    }
}

private struct BackgroundProcessAccumulator {
    private let defaultIcon: NSImage
    private var processes: [TopProcessInfo] = []
    private var ownerByPid: [pid_t: BackgroundOwnerPolicy.Owner] = [:]

    init(defaultIcon: NSImage) {
        self.defaultIcon = defaultIcon
    }

    mutating func add(_ process: TopProcessInfo, owner: BackgroundOwnerPolicy.Owner?) {
        processes.append(process)
        if let owner {
            ownerByPid[process.pid] = owner
        }
    }

    func makeAppGroup() -> AppGroup? {
        guard !processes.isEmpty else { return nil }
        let sortedProcesses = processes.sorted { lhs, rhs in
            if lhs.memoryBytes == rhs.memoryBytes {
                return lhs.pid < rhs.pid
            }
            return (lhs.memoryBytes ?? 0) > (rhs.memoryBytes ?? 0)
        }
        let allPids = sortedProcesses.map(\.pid)
        let memory = ProcessMemorySummary(sortedProcesses.map(\.memoryBytes))

        return AppGroup(
            id: AppGroup.backgroundGroupId,
            name: "cleanup.backgroundProcesses".localized,
            icon: defaultIcon,
            totalMemoryBytes: memory.knownBytes,
            processCount: allPids.count,
            allPids: allPids,
            terminablePids: [],
            isTerminable: false,
            bundleIdentifier: nil,
            bundlePath: nil,
            execPath: nil,
            unavailableMemoryCount: memory.unavailableCount,
            ownerSections: ownerSections(from: sortedProcesses)
        )
    }

    /// One section per owner, then everything nothing installed owns. This stays inside the single
    /// background row: a section is a label for the processes, not another closable application.
    private func ownerSections(from processes: [TopProcessInfo]) -> [BackgroundOwnerSection] {
        var membersByKey: [String: [TopProcessInfo]] = [:]
        var nameByKey: [String: String] = [:]
        for process in processes {
            let owner = ownerByPid[process.pid]
            let key = owner?.key ?? BackgroundOwnerSection.unownedKey
            membersByKey[key, default: []].append(process)
            if let owner {
                nameByKey[key] = owner.name
            }
        }
        return membersByKey.map { key, members in
            let memory = ProcessMemorySummary(members.map(\.memoryBytes))
            return BackgroundOwnerSection(
                id: key,
                name: nameByKey[key] ?? "cleanup.backgroundUnowned".localized,
                totalMemoryBytes: memory.knownBytes,
                pids: members.map(\.pid),
                unavailableMemoryCount: memory.unavailableCount
            )
        }
        .sorted { lhs, rhs in
            if lhs.isUnowned != rhs.isUnowned {
                return rhs.isUnowned
            }
            if lhs.totalMemoryBytes == rhs.totalMemoryBytes {
                return lhs.name.localizedCaseInsensitiveCompare(rhs.name) == .orderedAscending
            }
            return lhs.totalMemoryBytes > rhs.totalMemoryBytes
        }
    }
}
