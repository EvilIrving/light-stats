//
//  AppMemoryGroupAccumulators.swift
//  Light Stats
//
//  Value accumulators for AppMemoryManager's running-application and background
//  process grouping pass.
//

import AppKit
import Foundation

nonisolated struct RunningApplicationSnapshot: Sendable {
    let pid: pid_t
    let name: String
    let rawLocalizedName: String?
    let bundlePath: String?
    let executablePath: String?
    let bundleIdentifier: String?
    let isRegularActivation: Bool
}

nonisolated struct PreparedMonitoredCandidate: @unchecked Sendable {
    let pid: pid_t
    let name: String
    let icon: NSImage
    let canonicalBundleInfo: ProcessBundleInfo
    let isRegularActivation: Bool
}

nonisolated struct PreparedCleanupAssets: @unchecked Sendable {
    let detailedInfo: MemoryInfo.DetailedInfo
    let candidates: [PreparedMonitoredCandidate]
    let labelsByPid: [pid_t: String]
    let updatedIcons: [String: NSImage]
    let updatedOwners: [String: BackgroundOwnerPolicy.Owner?]
}

nonisolated enum CleanupAssetPreparer {
    static func prepare(
        guiSnapshots: [RunningApplicationSnapshot],
        topProcesses: [TopProcessInfo],
        cachedIcons: [String: NSImage],
        cachedOwners: [String: BackgroundOwnerPolicy.Owner?],
        defaultAppIcon: NSImage,
        registry: LaunchdJobRegistry
    ) -> PreparedCleanupAssets {
        let launchdSnapshot = registry.snapshot()
        let detailedInfo = MemoryInfo.getDetailedMemoryInfo()
        var icons = cachedIcons
        var owners = cachedOwners

        let candidates: [PreparedMonitoredCandidate] = guiSnapshots.compactMap { app in
            let guiBundleInfo = ProcessBundleInfo(
                execPath: app.executablePath,
                bundlePath: app.bundlePath,
                bundleId: app.bundleIdentifier
            )
            guard shouldShowProcess(guiBundleInfo, processName: app.rawLocalizedName) else {
                return nil
            }
            let resolved = app.executablePath.map(ProcessBundleResolver.resolve) ?? guiBundleInfo
            let canonical = ProcessBundleInfo(
                execPath: resolved.execPath ?? app.executablePath,
                bundlePath: resolved.bundlePath ?? app.bundlePath,
                bundleId: resolved.bundleId ?? app.bundleIdentifier
            )
            let iconKey = canonical.bundlePath
                ?? canonical.bundleId
                ?? app.executablePath
                ?? "pid:\(app.pid)"
            let icon: NSImage
            if let cached = icons[iconKey] {
                icon = cached
            } else {
                let decoded = StandaloneBitmap.decodeBundleIcon(
                    bundlePath: canonical.bundlePath ?? app.bundlePath,
                    executablePath: canonical.execPath ?? app.executablePath,
                    pointSize: NSSize(width: 22, height: 22),
                    scale: 2
                ) ?? defaultAppIcon
                icons[iconKey] = decoded
                icon = decoded
            }
            return PreparedMonitoredCandidate(
                pid: app.pid,
                name: app.name,
                icon: icon,
                canonicalBundleInfo: canonical,
                isRegularActivation: app.isRegularActivation
            )
        }

        var labelsByPid: [pid_t: String] = [:]
        for process in topProcesses {
            let label = launchdSnapshot.label(
                forProgramPath: process.command,
                arguments: process.arguments
            )
            if let label {
                labelsByPid[process.pid] = label
            }
            for identifier in BackgroundOwnerPolicy.candidateIdentifiers(for: process, launchdLabel: label)
            where owners[identifier] == nil {
                owners[identifier] = .some(resolveInstalledOwner(for: identifier))
            }
        }

        return PreparedCleanupAssets(
            detailedInfo: detailedInfo,
            candidates: candidates,
            labelsByPid: labelsByPid,
            updatedIcons: icons,
            updatedOwners: owners
        )
    }

    private static func resolveInstalledOwner(for bundleIdentifier: String) -> BackgroundOwnerPolicy.Owner? {
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleIdentifier) else {
            return nil
        }
        let displayName = FileManager.default.displayName(atPath: url.path)
        let trimmedName = displayName.hasSuffix(".app")
            ? String(displayName.dropLast(4))
            : displayName
        return BackgroundOwnerPolicy.Owner(
            key: bundleIdentifier,
            name: trimmedName,
            bundlePath: url.path
        )
    }
}

struct MonitoredAppCandidate {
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

struct AppGroupAccumulator {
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
        let identities = Dictionary(
            sortedProcesses.map { ($0.pid, $0.identity) },
            uniquingKeysWith: { first, _ in first }
        )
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
            processIdentities: identities,
            unavailableMemoryCount: memory.unavailableCount
                + (sortedProcesses.contains { $0.pid == candidate.pid } ? 0 : 1)
        )
    }
}

struct BackgroundProcessAccumulator {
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

    private func ownerSections(from processes: [TopProcessInfo]) -> [BackgroundOwnerSection] {
        var membersByKey: [String: [TopProcessInfo]] = [:]
        var ownerByKey: [String: BackgroundOwnerPolicy.Owner] = [:]
        for process in processes {
            let owner = ownerByPid[process.pid]
            let key = owner?.key ?? BackgroundOwnerSection.unownedKey
            membersByKey[key, default: []].append(process)
            if let owner {
                ownerByKey[key] = owner
            }
        }
        return membersByKey.map { key, members in
            let memory = ProcessMemorySummary(members.map(\.memoryBytes))
            let owner = ownerByKey[key]
            let isUnowned = key == BackgroundOwnerSection.unownedKey
            let name = owner?.name ?? "cleanup.backgroundUnowned".localized
            let icon: ProcessIconToken
            if let bundlePath = owner?.bundlePath {
                icon = .appBundle(path: bundlePath)
            } else if !isUnowned {
                icon = ProcessIconCatalog.token(
                    executableName: name,
                    ownBundlePath: members.first?.bundleInfo.bundlePath
                )
            } else {
                icon = .systemSymbol(name: "gearshape")
            }
            return BackgroundOwnerSection(
                id: key,
                name: name,
                totalMemoryBytes: memory.knownBytes,
                pids: members.map(\.pid),
                unavailableMemoryCount: memory.unavailableCount,
                icon: icon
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
