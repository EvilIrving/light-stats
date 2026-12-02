//
//  AppGroup.swift
//  Light Stats
//
//  Created on 2024/12/24.
//

import Foundation
import AppKit

// MARK: - Top Process Info

/// One identity-checked native process sample. Unavailable footprint is not RSS or zero.
nonisolated struct TopProcessInfo: Sendable {
    let pid: pid_t
    let parentPid: pid_t
    let command: String
    let memoryBytes: UInt64?
    let identity: ProcessIdentity
    let bundleInfo: ProcessBundleInfo
    let responsiblePid: pid_t
    let arguments: [String]

    init(
        pid: pid_t,
        parentPid: pid_t,
        command: String,
        memoryBytes: UInt64?,
        identity: ProcessIdentity,
        bundleInfo: ProcessBundleInfo,
        responsiblePid: pid_t,
        arguments: [String] = []
    ) {
        self.pid = pid
        self.parentPid = parentPid
        self.command = command
        self.memoryBytes = memoryBytes
        self.identity = identity
        self.bundleInfo = bundleInfo
        self.responsiblePid = responsiblePid
        self.arguments = arguments
    }
}

nonisolated enum ProcessAttributionSource: Sendable {
    case owningApp
    case responsibility
    case bundle
    case parentProcess

    var canTerminateWithApp: Bool {
        switch self {
        case .owningApp, .responsibility, .bundle:
            return true
        case .parentProcess:
            return false
        }
    }
}

// MARK: - Process Bundle Info

/// Bundle information extracted from process path
nonisolated struct ProcessBundleInfo: Sendable {
    let execPath: String?       // 可执行文件完整路径
    let bundlePath: String?     // .app bundle 路径
    let bundleId: String?       // Bundle Identifier

    /// 是否在 .app bundle 内
    var isInAppBundle: Bool {
        bundlePath != nil
    }

    /// 是否为 Apple 应用
    var isAppleApp: Bool {
        bundleId?.hasPrefix("com.apple.") == true
    }

    /// 是否为系统路径（/System/、/usr/、/bin/、/sbin/、/Library/Apple/、/Library/Developer/ 等）
    var isSystemPath: Bool {
        guard let path = execPath else { return false }
        return path.hasPrefix("/System/") ||
               path.hasPrefix("/usr/") ||
               path.hasPrefix("/bin/") ||
               path.hasPrefix("/sbin/") ||
               path.hasPrefix("/Library/Apple/") ||
               path.hasPrefix("/Library/Developer/")
    }

    /// 判断是否为系统应用
    /// 系统应用 = 系统路径 或 (/Applications/ 下的 Apple 应用)
    var isSystemApp: Bool {
        if isSystemPath {
            return true
        }
        if let path = bundlePath, path.hasPrefix("/Applications/"), isAppleApp {
            return true
        }
        return false
    }
}

// MARK: - App Group

/// Represents a merged application group (main process + child processes)
struct AppGroup: Identifiable {
    static let backgroundGroupId: pid_t = -1
    /// Cleanup「固定分组」伪分组：常驻在列表末尾，成员按 bundle id 持久化。
    static let pinnedGroupId: pid_t = -2

    let id: pid_t  // Main process PID
    let name: String
    let icon: NSImage
    let totalMemoryBytes: UInt64
    let processCount: Int
    let allPids: [pid_t]  // All attributed process PIDs (for display)
    let terminablePids: [pid_t]  // PIDs safe to terminate with the owning app
    let isTerminable: Bool
    let bundleIdentifier: String?
    let bundlePath: String?       // .app bundle 路径
    let execPath: String?         // 可执行文件路径
    var processIdentities: [pid_t: ProcessIdentity] = [:]
    var unavailableMemoryCount: Int = 0
    /// Background rows only: members grouped by the installed application behind them.
    var ownerSections: [BackgroundOwnerSection] = []

    /// Display name: shows process count if multiple processes
    var displayName: String {
        processCount > 1 ? "\(name) (\(processCount))" : name
    }

    var memoryFormatted: String {
        guard unavailableMemoryCount < processCount else { return "—" }
        let prefix = unavailableMemoryCount > 0 ? "≥ " : ""
        return prefix + ByteFormatter.format(totalMemoryBytes)
    }

    /// 是否为 Apple 应用
    var isAppleApp: Bool {
        bundleIdentifier?.hasPrefix("com.apple.") == true
    }

    /// 是否为系统路径
    var isSystemPath: Bool {
        guard let path = execPath else { return false }
        return path.hasPrefix("/System/") ||
               path.hasPrefix("/usr/") ||
               path.hasPrefix("/bin/") ||
               path.hasPrefix("/sbin/") ||
               path.hasPrefix("/Library/Apple/") ||
               path.hasPrefix("/Library/Developer/")
    }

    /// 是否为系统应用
    var isSystemApp: Bool {
        if isSystemPath {
            return true
        }
        if let path = bundlePath, path.hasPrefix("/Applications/"), isAppleApp {
            return true
        }
        return false
    }
}

// MARK: - Legacy Alias (for compatibility)

typealias RunningApp = AppGroup
