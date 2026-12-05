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
/// Interactive commands (drag, snap, focus, minimize) always drain ahead of background enumeration
/// on the same serial executor, so a background inventory pass can never starve user input.
nonisolated final class AXCommandQueue: @unchecked Sendable {

    enum Priority: Sendable {
        case interactive
        case background

        var diagnosticName: String {
            switch self {
            case .interactive: return "interactive"
            case .background: return "background"
            }
        }
    }

    struct Metrics: Sendable, Equatable {
        let commandCount: UInt64
        let slowCommandCount: UInt64
        let maxWaitMs: Double
        let maxExecMs: Double
        let pendingCount: Int
    }

    private struct PendingJob {
        let priority: Priority
        let label: StaticString
        let mode: String
        let queuedAt: TimeInterval
        let run: () -> Void
        let onComplete: (() -> Void)?
    }

    private struct JobFIFO {
        private var storage: [PendingJob?] = []
        private var head = 0

        mutating func enqueue(_ job: PendingJob) {
            storage.append(job)
        }

        mutating func dequeue() -> PendingJob? {
            guard head < storage.count, let job = storage[head] else { return nil }
            storage[head] = nil
            head += 1
            if head >= storage.count {
                storage.removeAll(keepingCapacity: true)
                head = 0
            } else if head >= 32, head * 2 >= storage.count {
                storage.removeFirst(head)
                head = 0
            }
            return job
        }
    }

    private enum DrainStep {
        case empty
        case completed((() -> Void)?)
    }

    static let shared = AXCommandQueue()
    static let slowCommandThresholdMs: Double = 150

    private let queue = DispatchQueue(
        label: "com.lightstats.accessibility-commands",
        qos: .userInteractive
    )
    /// Identifies the queue so `sync` can refuse a nested call instead of deadlocking.
    private let key = DispatchSpecificKey<UInt8>()
    private let stateLock = NSLock()
    private var interactivePending = JobFIFO()
    private var backgroundPending = JobFIFO()
    private var isDrainScheduled = false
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
    /// Refuses to enqueue when already on the queue: blocking the serial executor on itself would
    /// deadlock immediately, so a nested call runs inline instead, which is always safe because
    /// the executor is serial by construction.
    func sync<T>(
        priority: Priority = .interactive,
        label: StaticString = #function,
        _ work: () -> T
    ) -> T {
        if isOnQueue {
            return work()
        }
        let semaphore = DispatchSemaphore(value: 0)
        var output: T?
        withoutActuallyEscaping(work) { escapableWork in
            enqueue(
                priority: priority,
                label: label,
                mode: "sync",
                run: { output = escapableWork() },
                onComplete: { semaphore.signal() }
            )
            semaphore.wait()
        }
        guard let value = output else {
            preconditionFailure("AXCommandQueue.sync returned without executing work")
        }
        return value
    }

    /// Runs `work` on the AX queue without waiting. Used by the drag pipeline, whose event tap must
    /// return immediately.
    func async(
        priority: Priority = .interactive,
        label: StaticString = #function,
        _ work: @escaping () -> Void
    ) {
        enqueue(
            priority: priority,
            label: label,
            mode: "async",
            run: work,
            onComplete: nil
        )
    }

    /// Whether the caller is currently on the AX queue.
    var isOnQueue: Bool { DispatchQueue.getSpecific(key: key) != nil }

    func metricsSnapshot() -> Metrics {
        stateLock.withLock {
            Metrics(
                commandCount: commandCount,
                slowCommandCount: slowCommandCount,
                maxWaitMs: maxWaitMs,
                maxExecMs: maxExecMs,
                pendingCount: pendingCount
            )
        }
    }

    private func enqueue(
        priority: Priority,
        label: StaticString,
        mode: String,
        run: @escaping () -> Void,
        onComplete: (() -> Void)?
    ) {
        let queuedAt = ProcessInfo.processInfo.systemUptime
        let shouldScheduleDrain: Bool = stateLock.withLock {
            let job = PendingJob(
                priority: priority,
                label: label,
                mode: mode,
                queuedAt: queuedAt,
                run: run,
                onComplete: onComplete
            )
            switch priority {
            case .interactive:
                interactivePending.enqueue(job)
            case .background:
                backgroundPending.enqueue(job)
            }
            pendingCount += 1
            guard !isDrainScheduled else { return false }
            isDrainScheduled = true
            return true
        }
        if shouldScheduleDrain {
            queue.async {
                self.drain()
            }
        }
    }

    private func drain() {
        while true {
            switch runNextJob() {
            case .empty:
                return
            case .completed(let onComplete):
                onComplete?()
            }
        }
    }

    /// Runs one queued job and drops its closure before returning `onComplete`, so a `sync` caller
    /// waiting inside `withoutActuallyEscaping` never wakes while the job closure is still retained.
    @inline(never)
    private func runNextJob() -> DrainStep {
        guard let job = dequeueNextJob() else { return .empty }
        let startedAt = ProcessInfo.processInfo.systemUptime
        job.run()
        let finishedAt = ProcessInfo.processInfo.systemUptime
        recordTiming(
            queuedAt: job.queuedAt,
            startedAt: startedAt,
            finishedAt: finishedAt,
            mode: job.mode,
            priority: job.priority,
            label: job.label
        )
        return .completed(job.onComplete)
    }

    private func dequeueNextJob() -> PendingJob? {
        stateLock.withLock {
            if let job = interactivePending.dequeue() {
                return job
            }
            if let job = backgroundPending.dequeue() {
                return job
            }
            isDrainScheduled = false
            return nil
        }
    }

    private func recordTiming(
        queuedAt: TimeInterval,
        startedAt: TimeInterval,
        finishedAt: TimeInterval,
        mode: String,
        priority: Priority,
        label: StaticString
    ) {
        let waitMs = max(0, (startedAt - queuedAt) * 1_000)
        let execMs = max(0, (finishedAt - startedAt) * 1_000)
        let totalMs = waitMs + execMs
        let isSlow = totalMs >= Self.slowCommandThresholdMs

        stateLock.withLock {
            pendingCount = max(0, pendingCount - 1)
            commandCount &+= 1
            if waitMs > maxWaitMs { maxWaitMs = waitMs }
            if execMs > maxExecMs { maxExecMs = execMs }
            if isSlow { slowCommandCount &+= 1 }
        }

        if isSlow {
            let labelName = String(describing: label)
            let priorityName = priority.diagnosticName
            DiagnosticLogService.recordThrottled(
                level: .warning,
                category: "accessibility",
                action: "slowCommand",
                identity: "\(mode)|\(priorityName)|\(labelName)",
                interval: 10,
                fields: [
                    "mode": .publicValue(mode),
                    "label": .publicValue(labelName),
                    "priority": .publicValue(priorityName),
                    "waitMs": .privateValue(.double(waitMs)),
                    "execMs": .privateValue(.double(execMs)),
                    "totalMs": .privateValue(.double(totalMs))
                ]
            )
        }
    }
}
