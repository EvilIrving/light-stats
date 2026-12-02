//
//  AXCommandQueue.swift
//  Light Stats
//

import Foundation

/// Serialises Accessibility calls.
///
/// Accessibility is effectively serial per application: two concurrent requests to the same app
/// block each other, and a blocked request that is waiting on a menu-bar press can hold the caller
/// for seconds. Every AX call therefore goes through one dedicated serial queue, which waits for an
/// in-flight write instead of racing it.
///
/// The drag pipeline and the placement engine share this queue, so a drag can never be starved by
/// a burst of window reads, and a window read can never interleave with a frame write.
nonisolated final class AXCommandQueue: @unchecked Sendable {

    struct Metrics: Sendable, Equatable {
        let commandCount: UInt64
        let slowCommandCount: UInt64
        let maxWaitMs: Double
        let maxExecMs: Double
        let pendingCount: Int
    }

    static let shared = AXCommandQueue()
    static let slowCommandThresholdMs: Double = 150

    private let queue = DispatchQueue(
        label: "com.lightstats.accessibility-commands",
        qos: .userInteractive
    )
    /// Identifies the queue so `sync` can refuse a nested call instead of deadlocking.
    private let key = DispatchSpecificKey<UInt8>()
    private let metricsLock = NSLock()
    private var commandCount: UInt64 = 0
    private var slowCommandCount: UInt64 = 0
    private var maxWaitMs: Double = 0
    private var maxExecMs: Double = 0
    private var pendingCount: Int = 0

    init() {
        queue.setSpecific(key: key, value: 1)
    }

    /// Runs `work` on the AX queue and waits for the result.
    ///
    /// Refuses to run when already on the queue: `DispatchQueue.sync` from within the same queue is
    /// an immediate deadlock, and a deadlock on the main thread that is holding the AX queue takes
    /// the whole app with it. The nested call runs inline instead, which is always safe because the
    /// queue is serial by construction.
    func sync<T>(_ work: () -> T) -> T {
        if DispatchQueue.getSpecific(key: key) != nil {
            return work()
        }
        let queuedAt = ProcessInfo.processInfo.systemUptime
        incrementPending()
        return queue.sync {
            let startedAt = ProcessInfo.processInfo.systemUptime
            let result = work()
            let finishedAt = ProcessInfo.processInfo.systemUptime
            recordTiming(
                queuedAt: queuedAt,
                startedAt: startedAt,
                finishedAt: finishedAt,
                mode: "sync"
            )
            return result
        }
    }

    /// Runs `work` on the AX queue without waiting. Used by the drag pipeline, whose event tap must
    /// return immediately.
    func async(_ work: @escaping () -> Void) {
        let queuedAt = ProcessInfo.processInfo.systemUptime
        incrementPending()
        queue.async { [weak self] in
            let startedAt = ProcessInfo.processInfo.systemUptime
            work()
            let finishedAt = ProcessInfo.processInfo.systemUptime
            self?.recordTiming(
                queuedAt: queuedAt,
                startedAt: startedAt,
                finishedAt: finishedAt,
                mode: "async"
            )
        }
    }

    /// Whether the caller is currently on the AX queue.
    var isOnQueue: Bool { DispatchQueue.getSpecific(key: key) != nil }

    func metricsSnapshot() -> Metrics {
        metricsLock.withLock {
            Metrics(
                commandCount: commandCount,
                slowCommandCount: slowCommandCount,
                maxWaitMs: maxWaitMs,
                maxExecMs: maxExecMs,
                pendingCount: pendingCount
            )
        }
    }

    private func incrementPending() {
        metricsLock.withLock { pendingCount += 1 }
    }

    private func recordTiming(
        queuedAt: TimeInterval,
        startedAt: TimeInterval,
        finishedAt: TimeInterval,
        mode: String
    ) {
        let waitMs = max(0, (startedAt - queuedAt) * 1_000)
        let execMs = max(0, (finishedAt - startedAt) * 1_000)
        let totalMs = waitMs + execMs
        let isSlow = totalMs >= Self.slowCommandThresholdMs

        metricsLock.withLock {
            pendingCount = max(0, pendingCount - 1)
            commandCount &+= 1
            if waitMs > maxWaitMs { maxWaitMs = waitMs }
            if execMs > maxExecMs { maxExecMs = execMs }
            if isSlow { slowCommandCount &+= 1 }
        }

        if isSlow {
            DiagnosticLogService.recordThrottled(
                level: .warning,
                category: "accessibility",
                action: "slowCommand",
                identity: mode,
                interval: 10,
                fields: [
                    "mode": .publicValue(mode),
                    "waitMs": .privateValue(.double(waitMs)),
                    "execMs": .privateValue(.double(execMs)),
                    "totalMs": .privateValue(.double(totalMs))
                ]
            )
        }
    }
}
