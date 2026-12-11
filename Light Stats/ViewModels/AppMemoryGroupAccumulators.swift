//
//  AppMemoryGroupAccumulators.swift
//  Light Stats
//
//  Value accumulators for AppMemoryManager's running-application and background
//  process grouping pass.
//

import AppKit
import Foundation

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
