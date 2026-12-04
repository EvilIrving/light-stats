//
//  ProcessService.swift
//  Light Stats
//
//  进程相关服务：原生进程采样、进程信息查询、进程控制
//

import Foundation
import AppKit

// MARK: - Responsibility Framework

/// Import the responsibility framework for process grouping
/// responsibility_get_pid_responsible_for_pid returns the PID of the "responsible" process
@_silgen_name("responsibility_get_pid_responsible_for_pid")
nonisolated func responsibility_get_pid_responsible_for_pid(_ pid: pid_t) -> pid_t

// MARK: - Process Service

/// 进程服务：提供进程信息查询、原生进程采样、进程控制功能
protocol ProcessServiceProtocol {
    func getBundleInfo(for pid: pid_t) -> ProcessBundleInfo
    func getProcessName(for pid: pid_t) -> String?
    func getTopMemoryProcesses(count: Int, forceRefresh: Bool) async -> [TopProcessInfo]
    func terminateApp(_ app: AppGroup) -> Bool
    func forceTerminateApp(_ app: AppGroup) -> Bool
    func forceTerminateAppAsync(_ app: AppGroup) async -> Bool
    func terminateAppAsync(_ app: AppGroup) async -> Bool
    func isProcessAlive(_ pid: pid_t) -> Bool
    func isAppAlive(_ app: AppGroup) -> Bool
}

extension ProcessServiceProtocol {
    func getTopMemoryProcesses(count: Int) async -> [TopProcessInfo] {
        await getTopMemoryProcesses(count: count, forceRefresh: false)
    }

    func isAppAlive(_ app: AppGroup) -> Bool {
        if let identity = app.processIdentities[app.id] {
            return ProcessIdentityReader.read(app.id) == identity
        }
        return isProcessAlive(app.id)
    }
}

final class ProcessService: ProcessServiceProtocol {

    static let shared = ProcessService()

    private init() {}

    // MARK: - Bundle Info Extraction

    /// 从进程 PID 获取 Bundle 信息
    /// - Parameter pid: 进程 PID
    /// - Returns: ProcessBundleInfo 包含可执行文件路径、Bundle 路径和 Bundle ID
    func getBundleInfo(for pid: pid_t) -> ProcessBundleInfo {
        var pathBuffer = [CChar](repeating: 0, count: Int(MAXPATHLEN))
        guard proc_pidpath(pid, &pathBuffer, UInt32(pathBuffer.count)) > 0 else {
            return ProcessBundleInfo(execPath: nil, bundlePath: nil, bundleId: nil)
        }
        return ProcessBundleResolver.resolve(String(cString: pathBuffer))
    }

    /// Get process name for a given PID
    func getProcessName(for pid: pid_t) -> String? {
        var pathBuffer = [CChar](repeating: 0, count: Int(MAXPATHLEN))
        let pathLength = proc_pidpath(pid, &pathBuffer, UInt32(pathBuffer.count))

        if pathLength > 0 {
            let path = String(cString: pathBuffer)
            return (path as NSString).lastPathComponent
        }

        // Fallback: try to get name from kinfo_proc
        var info = kinfo_proc()
        var size = MemoryLayout<kinfo_proc>.size
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, pid]

        if sysctl(&mib, u_int(mib.count), &info, &size, nil, 0) == 0 && size > 0 {
            let name = withUnsafePointer(to: &info.kp_proc.p_comm) {
                $0.withMemoryRebound(to: CChar.self, capacity: Int(MAXCOMLEN)) {
                    String(cString: $0)
                }
            }
            if !name.isEmpty {
                return name
            }
        }

        return nil
    }

    // MARK: - Native Sampling

    func getTopMemoryProcesses(count: Int, forceRefresh: Bool = false) async -> [TopProcessInfo] {
        let rows = await ProcessSampler.shared.sample(forceRefresh: forceRefresh).sorted {
            if $0.memoryBytes == $1.memoryBytes { return $0.pid < $1.pid }
            return ($0.memoryBytes ?? 0) > ($1.memoryBytes ?? 0)
        }
        return count > 0 ? Array(rows.prefix(count)) : rows
    }

    // MARK: - Process Control

    func isProcessAlive(_ pid: pid_t) -> Bool {
        guard pid > 0 else { return false }
        return kill(pid, 0) == 0 || errno == EPERM
    }

    func terminateAppAsync(_ app: AppGroup) async -> Bool {
        guard app.isTerminable, let identity = app.processIdentities[app.id] else { return false }

        let outcome = await ProcessTerminationPolicy.requestGracefulExit(
            identity: identity,
            requestAppTerminate: {
                guard let mainApp = NSRunningApplication(processIdentifier: identity.pid),
                      ProcessIdentityReader.read(identity.pid) == identity else { return false }
                return mainApp.terminate()
            }
        )

        guard outcome == .exited else { return false }
        await terminateSurvivingTerminableChildren(app)
        return true
    }

    func forceTerminateAppAsync(_ app: AppGroup) async -> Bool {
        guard app.isTerminable, let identity = app.processIdentities[app.id] else { return false }
        guard let verified = verifiedMainIdentity(app) else {
            _ = terminateChildrenWithForce(app)
            let current = ProcessIdentityReader.read(identity.pid)
            return current == nil || current != identity
        }
        guard ProcessSignalGuard.send(SIGKILL, to: verified) else {
            let current = ProcessIdentityReader.read(identity.pid)
            return current == nil || current != identity
        }
        _ = terminateChildrenWithForce(app)
        return await ProcessTerminationPolicy.waitForExit(identity: verified)
    }

    private func verifiedMainIdentity(_ app: AppGroup) -> ProcessIdentity? {
        guard app.isTerminable, let identity = app.processIdentities[app.id],
              ProcessIdentityReader.read(app.id) == identity else { return nil }
        return identity
    }

    private func terminateSurvivingTerminableChildren(_ app: AppGroup) async {
        let childIdentities: [ProcessIdentity] = app.terminablePids.compactMap { pid in
            guard pid != app.id, isProcessAlive(pid) else { return nil }
            return app.processIdentities[pid]
        }
        guard !childIdentities.isEmpty else { return }

        await withTaskGroup(of: Void.self) { group in
            for child in childIdentities {
                group.addTask {
                    guard !Task.isCancelled else { return }
                    _ = await ProcessTerminationPolicy.terminateOrphanedChild(identity: child)
                }
            }
        }
    }

    func terminateApp(_ app: AppGroup) -> Bool {
        guard let identity = verifiedMainIdentity(app),
              let mainApp = NSRunningApplication(processIdentifier: app.id),
              ProcessIdentityReader.read(app.id) == identity else { return false }
        return mainApp.terminate()
    }

    func forceTerminateApp(_ app: AppGroup) -> Bool {
        guard let identity = verifiedMainIdentity(app),
              ProcessSignalGuard.send(SIGKILL, to: identity) else { return false }
        return terminateChildrenWithForce(app)
    }

    @discardableResult
    private func terminateChildrenWithForce(_ app: AppGroup) -> Bool {
        var allSucceeded = true
        for pid in app.terminablePids where pid != app.id {
            guard isProcessAlive(pid), let child = app.processIdentities[pid] else { continue }
            guard ProcessSignalGuard.send(SIGKILL, to: child) else {
                // 子进程在发信号前已自行退出不算失败，只有同一身份仍存活才记失败。
                if ProcessIdentityReader.read(pid) == child {
                    allSucceeded = false
                }
                continue
            }
        }
        return allSucceeded
    }
}

import Darwin
