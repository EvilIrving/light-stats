//
//  ProcessTerminationPolicy.swift
//  Light Stats
//
//  Pure graceful-quit and orphan-cleanup timing policy for Cleanup termination.
//  Main apps never escalate to SIGKILL automatically; force quit stays an explicit user action.
//

import Darwin
import Foundation

nonisolated enum ProcessTerminationPolicy {

    enum GracefulOutcome: Equatable, Sendable {
        case exited
        case timedOut
        case identityMismatch
        case failedToRequest
    }

    // Electron / Chromium 多进程应用（如飞书、Chrome、VS Code）收到 Quit AppleEvent 后
    // 会先返回 NSTerminateCancel 再异步清理通知和子进程，内存吃紧时正常退出常见耗时 2–4 秒。
    // 轮询间隔为 50ms，快速退出的应用仍会在退出后立即返回，不会空等超时。
    static let gracefulTimeout: TimeInterval = 5.0
    static let pollInterval: TimeInterval = 0.05
    static let childGracefulTimeout: TimeInterval = 0.4
    static let forceQuitReapTimeout: TimeInterval = 0.3
    static let forceQuitPollInterval: TimeInterval = 0.03

    /// Requests graceful quit (AppKit terminate, falling back to SIGTERM) and polls until exit.
    /// Never sends SIGKILL to the main app — a surviving app returns `.timedOut` so the UI can
    /// prompt the user before force-quitting.
    static func requestGracefulExit(
        identity: ProcessIdentity,
        timeout: TimeInterval = gracefulTimeout,
        pollInterval: TimeInterval = pollInterval,
        readIdentity: (pid_t) -> ProcessIdentity? = ProcessIdentityReader.read,
        requestAppTerminate: () -> Bool,
        sendTermSignal: (ProcessIdentity) -> Bool = { ProcessSignalGuard.send(SIGTERM, to: $0) },
        sleep: (TimeInterval) async throws -> Void = defaultSleep
    ) async -> GracefulOutcome {
        guard let initial = readIdentity(identity.pid) else {
            return .exited
        }
        guard initial == identity else {
            return .identityMismatch
        }

        if !requestAppTerminate() && !sendTermSignal(identity) {
            let afterFailure = readIdentity(identity.pid)
            return (afterFailure == nil || afterFailure != identity) ? .exited : .failedToRequest
        }

        let exited = await waitForExit(
            identity: identity,
            timeout: timeout,
            pollInterval: pollInterval,
            readIdentity: readIdentity,
            sleep: sleep
        )
        return exited ? .exited : .timedOut
    }

    /// Polls until the process with `identity` is no longer alive (or its PID was reused).
    static func waitForExit(
        identity: ProcessIdentity,
        timeout: TimeInterval = forceQuitReapTimeout,
        pollInterval: TimeInterval = forceQuitPollInterval,
        readIdentity: (pid_t) -> ProcessIdentity? = ProcessIdentityReader.read,
        sleep: (TimeInterval) async throws -> Void = defaultSleep
    ) async -> Bool {
        let step = max(pollInterval, 0.001)
        let maxChecks = max(1, Int((max(timeout, 0) / step).rounded(.up)))

        for _ in 0..<maxChecks {
            let current = readIdentity(identity.pid)
            if current == nil || current != identity {
                return true
            }
            do {
                try await sleep(step)
            } catch {
                return false
            }
        }

        let finalIdentity = readIdentity(identity.pid)
        return finalIdentity == nil || finalIdentity != identity
    }

    /// Cleans up a surviving terminable child after its owning app has already exited.
    /// Sends SIGTERM first, waits briefly, then escalates to SIGKILL only if the same identity persists.
    static func terminateOrphanedChild(
        identity: ProcessIdentity,
        timeout: TimeInterval = childGracefulTimeout,
        pollInterval: TimeInterval = pollInterval,
        readIdentity: (pid_t) -> ProcessIdentity? = ProcessIdentityReader.read,
        sendSignal: (Int32, ProcessIdentity) -> Bool = { ProcessSignalGuard.send($0, to: $1) },
        sleep: (TimeInterval) async throws -> Void = defaultSleep
    ) async -> Bool {
        guard let current = readIdentity(identity.pid) else { return true }
        guard current == identity else { return true }

        guard sendSignal(SIGTERM, identity) else {
            let afterFailure = readIdentity(identity.pid)
            return afterFailure == nil || afterFailure != identity
        }

        let exited = await waitForExit(
            identity: identity,
            timeout: timeout,
            pollInterval: pollInterval,
            readIdentity: readIdentity,
            sleep: sleep
        )
        if exited {
            return true
        }
        return sendSignal(SIGKILL, identity)
    }

    private static func defaultSleep(_ seconds: TimeInterval) async throws {
        try await Task.sleep(for: .milliseconds(Int((seconds * 1_000).rounded())))
    }
}
