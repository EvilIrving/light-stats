//
//  DiagnosticLogSupport.swift
//  Light Stats
//

import Foundation

nonisolated enum DiagnosticSequenceCounter {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var value: UInt64 = 0

    static func next() -> UInt64 {
        lock.lock()
        defer { lock.unlock() }
        value &+= 1
        return value
    }
}

/// Process-wide semantic rate control. Events are never severity-filtered.
/// Samples use a fixed cadence; states write on change plus a sparse heartbeat;
/// throttled events write the first occurrence plus at most one per interval.
/// All internal tables are bounded so dynamic message identities cannot leak memory.
nonisolated final class DiagnosticJournalPolicy: @unchecked Sendable {
    private let lock = NSLock()
    private var sampleInterval: TimeInterval
    private var stateHeartbeatInterval: TimeInterval
    private let maximumSampleEntries: Int
    private let maximumStateEntries: Int
    private let maximumThrottledEntries: Int
    private var lastSampleAt: [String: Date] = [:]
    private var lastStateAt: [String: Date] = [:]
    private var lastStateFingerprint: [String: String] = [:]
    private var lastThrottledAt: [String: Date] = [:]
    private var throttledSuppressed: [String: Int] = [:]

    init(
        sampleInterval: TimeInterval = DiagnosticLogService.defaultSampleInterval,
        stateHeartbeatInterval: TimeInterval = DiagnosticLogService.defaultStateHeartbeatInterval,
        maximumSampleEntries: Int = 128,
        maximumStateEntries: Int = 512,
        maximumThrottledEntries: Int = 256
    ) {
        self.sampleInterval = sampleInterval
        self.stateHeartbeatInterval = stateHeartbeatInterval
        self.maximumSampleEntries = max(maximumSampleEntries, 8)
        self.maximumStateEntries = max(maximumStateEntries, 8)
        self.maximumThrottledEntries = max(maximumThrottledEntries, 8)
    }

    var stateEntryCount: Int {
        lock.withLock { lastStateFingerprint.count }
    }

    func reset(
        sampleInterval: TimeInterval,
        stateHeartbeatInterval: TimeInterval = DiagnosticLogService.defaultStateHeartbeatInterval
    ) {
        lock.lock()
        self.sampleInterval = sampleInterval
        self.stateHeartbeatInterval = stateHeartbeatInterval
        lastSampleAt.removeAll()
        lastStateAt.removeAll()
        lastStateFingerprint.removeAll()
        lastThrottledAt.removeAll()
        throttledSuppressed.removeAll()
        lock.unlock()
    }

    func wouldAllowSample(category: String, action: String, at date: Date) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        let key = "\(category).\(action)"
        if let last = lastSampleAt[key], date.timeIntervalSince(last) < sampleInterval {
            return false
        }
        return true
    }

    func allowsSample(category: String, action: String, at date: Date) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        let key = "\(category).\(action)"
        if let last = lastSampleAt[key], date.timeIntervalSince(last) < sampleInterval {
            return false
        }
        if lastSampleAt[key] == nil, lastSampleAt.count >= maximumSampleEntries {
            evictOldest(from: &lastSampleAt, limit: maximumSampleEntries)
        }
        lastSampleAt[key] = date
        return true
    }

    func allowsState(
        category: String,
        action: String,
        identity: String,
        fingerprint: String,
        at date: Date
    ) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        let key = "\(category).\(action).\(identity)"
        if lastStateFingerprint[key] != fingerprint {
            if lastStateFingerprint[key] == nil, lastStateFingerprint.count >= maximumStateEntries {
                let evicted = evictOldest(from: &lastStateAt, limit: maximumStateEntries)
                for staleKey in evicted {
                    lastStateFingerprint.removeValue(forKey: staleKey)
                }
            }
            lastStateFingerprint[key] = fingerprint
            lastStateAt[key] = date
            return true
        }
        guard let last = lastStateAt[key], date.timeIntervalSince(last) < stateHeartbeatInterval else {
            lastStateAt[key] = date
            return true
        }
        return false
    }

    /// `nil` means "fold into the next record"; otherwise the returned count is how many
    /// identical occurrences were swallowed since the previous emitted record.
    func throttledCount(
        category: String,
        action: String,
        identity: String,
        interval: TimeInterval,
        at date: Date
    ) -> Int? {
        lock.lock()
        defer { lock.unlock() }
        let key = "\(category).\(action).\(identity)"
        let suppressed = throttledSuppressed[key] ?? 0
        if let last = lastThrottledAt[key], date.timeIntervalSince(last) < max(interval, 0) {
            throttledSuppressed[key] = suppressed + 1
            return nil
        }
        if lastThrottledAt[key] == nil, lastThrottledAt.count >= maximumThrottledEntries {
            let evicted = evictOldest(from: &lastThrottledAt, limit: maximumThrottledEntries)
            for staleKey in evicted {
                throttledSuppressed.removeValue(forKey: staleKey)
            }
        }
        lastThrottledAt[key] = date
        throttledSuppressed[key] = 0
        return suppressed
    }

    @discardableResult
    private func evictOldest(from timestamps: inout [String: Date], limit: Int) -> [String] {
        let removeCount = max(1, limit / 4)
        let oldest = timestamps.sorted { $0.value < $1.value }.prefix(removeCount).map(\.key)
        for key in oldest {
            timestamps.removeValue(forKey: key)
        }
        return oldest
    }
}

nonisolated final class DiagnosticRecordBuffer: @unchecked Sendable {
    private static let batchSize = 128
    private static let maximumSamples = 256
    private static let maximumImportantRecords = 2_048

    enum Kind {
        case important
        case sample
    }

    private let lock = NSLock()
    private var importantRecords: [DiagnosticLogService.Record] = []
    private var samples: [DiagnosticLogService.Record] = []
    private var coalescedSamples: [String: DiagnosticLogService.Record] = [:]
    private var coalescedCount = 0
    private var droppedImportantCount = 0
    private var workerRunning = false

    func enqueue(_ record: DiagnosticLogService.Record, kind: Kind) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        switch kind {
        case .sample:
            if samples.count < Self.maximumSamples {
                samples.append(record)
            } else {
                coalescedSamples["\(record.category).\(record.action)"] = record
                coalescedCount += 1
            }
        case .important:
            if importantRecords.count >= Self.maximumImportantRecords {
                importantRecords.removeFirst()
                droppedImportantCount += 1
            }
            importantRecords.append(record)
        }
        guard !workerRunning else { return false }
        workerRunning = true
        return true
    }

    func nextBatch() -> [DiagnosticLogService.Record]? {
        lock.lock()
        defer { lock.unlock() }
        appendBackpressureRecordIfNeeded()
        if importantRecords.isEmpty && samples.isEmpty && !coalescedSamples.isEmpty {
            samples.append(contentsOf: coalescedSamples.values.sorted { $0.category < $1.category })
            coalescedSamples.removeAll()
            importantRecords.append(DiagnosticLogService.Record(
                timestamp: Date(),
                level: .warning,
                category: "logging",
                action: "backpressure",
                fields: [
                    "coalescedSampleCount": .publicValue(String(coalescedCount))
                ]
            ))
            coalescedCount = 0
        }
        guard !importantRecords.isEmpty || !samples.isEmpty else {
            workerRunning = false
            return nil
        }
        var batch = Array(importantRecords.prefix(Self.batchSize))
        importantRecords.removeFirst(batch.count)
        let remaining = Self.batchSize - batch.count
        if remaining > 0 {
            let sampleBatch = Array(samples.prefix(remaining))
            samples.removeFirst(sampleBatch.count)
            batch.append(contentsOf: sampleBatch)
        }
        return batch
    }

    private func appendBackpressureRecordIfNeeded() {
        guard droppedImportantCount > 0 else { return }
        if importantRecords.count >= Self.maximumImportantRecords {
            importantRecords.removeFirst()
            droppedImportantCount += 1
        }
        importantRecords.append(DiagnosticLogService.Record(
            timestamp: Date(),
            level: .warning,
            category: "logging",
            action: "backpressure",
            fields: [
                "droppedImportantCount": .publicValue(String(droppedImportantCount))
            ]
        ))
        droppedImportantCount = 0
    }
}

nonisolated enum SensitiveLogFilter {
    private static let homeDirectory = NSHomeDirectory()
    private static let secretKeyNames = [
        "authorization", "api[_-]?key", "access[_-]?token", "refresh[_-]?token",
        "cookie", "session[_-]?token", "password", "client[_-]?secret"
    ].joined(separator: "|")

    private static let compiledRegexes: [NSRegularExpression] = {
        var rawPatterns = [
            "(?i)bearer\\s+[A-Za-z0-9._~+/-]+=*",
            "(?i)\\bsk-[A-Za-z0-9_-]{8,}\\b",
            "(?i)\\b[A-Z0-9._%+-]+@[A-Z0-9.-]+\\.[A-Z]{2,}\\b",
            "(?i)(\(secretKeyNames))[\\s:=\"']+[^\\s,;]+",
            "\\beyJ[A-Za-z0-9_-]{10,}\\.[A-Za-z0-9_-]{10,}\\.[A-Za-z0-9_-]{10,}\\b"
        ]
        let userName = NSUserName()
        if userName.count >= 3 {
            let escaped = NSRegularExpression.escapedPattern(for: userName)
            rawPatterns.append("\\b\(escaped)\\b")
        }
        return rawPatterns.compactMap { try? NSRegularExpression(pattern: $0) }
    }()

    static func sanitize(_ value: DiagnosticLogService.Value) -> DiagnosticLogService.Value {
        switch value {
        case .string(let string): return .string(sanitize(string))
        case .array(let values): return .array(values.map(sanitize))
        case .object(let values): return .object(values.mapValues(sanitize))
        case .integer, .unsignedInteger, .double, .bool, .null: return value
        }
    }

    private static func sanitize(_ value: String) -> String {
        var result = value.replacingOccurrences(of: homeDirectory, with: "~")
        for regex in compiledRegexes {
            let range = NSRange(result.startIndex..<result.endIndex, in: result)
            result = regex.stringByReplacingMatches(
                in: result,
                options: [],
                range: range,
                withTemplate: "<redacted>"
            )
        }
        return result
    }
}
