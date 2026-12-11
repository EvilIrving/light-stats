//
//  DiagnosticLogService.swift
//  Light Stats
//
//  App-owned structured diagnostics with privacy-aware fields, semantic
//  rate control, a single writer actor, bounded retention, and explicit flush.
//

import Foundation
import os

actor DiagnosticLogService {

    static let shared: DiagnosticLogService = {
        if ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil {
            let tempDir = FileManager.default.temporaryDirectory
                .appendingPathComponent("LightStatsTests-Diagnostics", isDirectory: true)
            return DiagnosticLogService(configuration: Configuration(
                directory: tempDir,
                retentionDays: 1,
                maximumBytes: 5 * 1_024 * 1_024
            ))
        }
        return DiagnosticLogService(configuration: .production)
    }()
    nonisolated static let sessionID = UUID().uuidString
    nonisolated static var diagnosticsDirectoryURL: URL { Configuration.production.directory }

    /// Retention/rate policy as reported to the user: a support package must be able to
    /// explain why it does not contain an earlier day, or why a sample is missing.
    nonisolated static func journalPolicyDescription() -> [String: Int] {
        [
            "retentionDays": Configuration.production.retentionDays,
            "maximumBytes": Int(clamping: Configuration.production.maximumBytes),
            "sampleIntervalSeconds": Int(defaultSampleInterval),
            "stateHeartbeatSeconds": Int(defaultStateHeartbeatInterval)
        ]
    }

    /// Default spacing for continuously changing metric samples.
    nonisolated static let defaultSampleInterval: TimeInterval = 45
    /// How often an unchanged state is re-recorded while it persists.
    nonisolated static let defaultStateHeartbeatInterval: TimeInterval = 6 * 60 * 60

    private static let systemLog = Logger(subsystem: AppLogger.subsystem, category: "Diagnostics")
    private static let buffer = DiagnosticRecordBuffer()
    private static let policy = DiagnosticJournalPolicy(
        sampleInterval: defaultSampleInterval,
        stateHeartbeatInterval: defaultStateHeartbeatInterval
    )
    private static let cleanupInterval: TimeInterval = 3600

    private let configuration: Configuration
    private let encoder: JSONEncoder
    private let fileManager: FileManager
    private let dayFormatter: DateFormatter
    private var directoryPrepared = false
    private var currentDay: String?
    private var currentHandle: FileHandle?
    private var lastCleanupAt: Date = .distantPast
    private var isClosed = false

    init(configuration: Configuration, fileManager: FileManager = .default) {
        self.configuration = configuration
        self.fileManager = fileManager
        encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        let formatter = DateFormatter()
        formatter.calendar = Calendar(identifier: .iso8601)
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "yyyy-MM-dd"
        dayFormatter = formatter
    }

    /// Test seam: reset sample, state-change, and heartbeat throttle state.
    nonisolated static func resetPolicyForTesting(
        sampleInterval: TimeInterval = defaultSampleInterval,
        stateHeartbeatInterval: TimeInterval = defaultStateHeartbeatInterval
    ) {
        policy.reset(sampleInterval: sampleInterval, stateHeartbeatInterval: stateHeartbeatInterval)
    }

    nonisolated static func record(
        level: Level = .info,
        category: String,
        action: String,
        fields: [String: Field] = [:],
        correlationID: String? = nil
    ) {
        enqueue(
            Record(
                timestamp: Date(),
                level: level,
                category: category,
                action: action,
                fields: fields,
                correlationID: correlationID
            ),
            kind: .important
        )
    }

    nonisolated static func shouldRecordSample(
        category: String,
        action: String,
        at date: Date = Date()
    ) -> Bool {
        policy.wouldAllowSample(category: category, action: action, at: date)
    }

    nonisolated static func recordSample(
        category: String,
        action: String,
        fields: [String: Field] = [:]
    ) {
        let now = Date()
        guard policy.allowsSample(category: category, action: action, at: now) else { return }
        enqueue(
            Record(
                timestamp: now,
                level: .info,
                category: category,
                action: action,
                fields: fields
            ),
            kind: .sample
        )
    }

    /// Writes the first observed state, every state change, and a sparse heartbeat while unchanged.
    nonisolated static func recordState(
        level: Level = .info,
        category: String,
        action: String,
        identity: String = "default",
        fingerprint: String? = nil,
        fields: [String: Field] = [:],
        correlationID: String? = nil
    ) {
        let now = Date()
        guard policy.allowsState(
            category: category,
            action: action,
            identity: identity,
            fingerprint: fingerprint ?? canonicalString(fields),
            at: now
        ) else { return }
        enqueue(
            Record(
                timestamp: now,
                level: level,
                category: category,
                action: action,
                fields: fields,
                correlationID: correlationID
            ),
            kind: .important
        )
    }

    /// Standard collector diagnostic. Missing data is explicit instead of collapsing into nil.
    nonisolated static func recordProbe(
        component: String,
        operation: String,
        identity: String? = nil,
        status: ProbeStatus,
        reasonCode: String,
        source: String,
        fields: [String: Field] = [:]
    ) {
        let now = Date()
        let fingerprint = "\(status.rawValue)|\(reasonCode)|\(source)"
        guard policy.allowsState(
            category: "probe",
            action: operation,
            identity: identity ?? component,
            fingerprint: fingerprint,
            at: now
        ) else { return }
        var payload = fields
        payload["component"] = .publicValue(component)
        payload["status"] = .publicValue(status.rawValue)
        payload["reasonCode"] = .publicValue(reasonCode)
        payload["source"] = .publicValue(source)
        let level: Level = switch status {
        case .success: .info
        case .degraded, .unavailable, .unsupported: .warning
        case .failure: .error
        }
        enqueue(
            Record(
                timestamp: now,
                level: level,
                category: "probe",
                action: operation,
                fields: payload
            ),
            kind: .important
        )
    }

    /// Repeated human-readable messages are useful, but identical copies are not.
    nonisolated static func recordRepeatedMessage(
        level: Level,
        category: String,
        message: String
    ) {
        recordState(
            level: level,
            category: category,
            action: "message",
            identity: message,
            fingerprint: message,
            fields: ["message": .privateValue(message)]
        )
    }

    /// High-frequency events of one kind are useful as a rate, not as a stream.
    /// The first occurrence writes immediately; afterwards at most one record per
    /// `interval` per identity, carrying how many identical occurrences it swallowed.
    /// No occurrence is ever severity-filtered — only duplicates are folded.
    nonisolated static func recordThrottled(
        level: Level = .info,
        category: String,
        action: String,
        identity: String,
        interval: TimeInterval,
        fields: [String: Field] = [:],
        correlationID: String? = nil
    ) {
        let now = Date()
        guard let suppressed = policy.throttledCount(
            category: category,
            action: action,
            identity: identity,
            interval: interval,
            at: now
        ) else { return }
        enqueue(
            Record(
                timestamp: now,
                level: level,
                category: category,
                action: action,
                fields: throttledFields(fields, suppressed: suppressed),
                correlationID: correlationID
            ),
            kind: .important
        )
    }

    /// Best-effort synchronous flush used on process termination so final lifecycle events reach disk.
    nonisolated static func flushSync(timeout: TimeInterval = 0.5) {
        let semaphore = DispatchSemaphore(value: 0)
        Task.detached(priority: .userInitiated) {
            await shared.flush()
            semaphore.signal()
        }
        _ = semaphore.wait(timeout: .now() + timeout)
    }

    nonisolated private static func enqueue(_ record: Record, kind: DiagnosticRecordBuffer.Kind) {
        guard buffer.enqueue(record, kind: kind) else { return }
        Task.detached(priority: .utility) { await shared.drain() }
    }

    /// Payload of a throttled record: the original fields plus how many identical
    /// occurrences were folded into this one.
    nonisolated static func throttledFields(
        _ fields: [String: Field],
        suppressed: Int
    ) -> [String: Field] {
        var payload = fields
        payload["suppressedCount"] = .publicValue(String(suppressed))
        return payload
    }

    nonisolated static func recordPrivate(
        level: Level = .info,
        category: String,
        action: String,
        fields: [String: String] = [:]
    ) {
        record(
            level: level,
            category: category,
            action: action,
            fields: fields.mapValues(Field.privateValue)
        )
    }

    nonisolated static func record(
        level: Level = .info,
        category: String,
        action: String,
        fields: [String: String]
    ) {
        recordPrivate(level: level, category: category, action: action, fields: fields)
    }

    func drain() {
        while let batch = Self.buffer.nextBatch() {
            appendBatch(batch)
        }
    }

    func append(_ record: Record) {
        appendBatch([record])
    }

    private func appendBatch(_ batch: [Record]) {
        guard !isClosed, !batch.isEmpty else { return }
        do {
            try prepareDirectory()
            var pendingData = Data()
            for rawRecord in batch {
                let record = rawRecord.withSanitizedFields()
                let day = dayFormatter.string(from: record.timestamp)
                let needsCleanup = record.timestamp.timeIntervalSince(lastCleanupAt) >= Self.cleanupInterval
                if currentDay != day || currentHandle == nil || needsCleanup {
                    if !pendingData.isEmpty {
                        try currentHandle?.write(contentsOf: pendingData)
                        pendingData.removeAll(keepingCapacity: true)
                    }
                    if needsCleanup {
                        try cleanUp(referenceDate: record.timestamp)
                    }
                    try rotateIfNeeded(for: day)
                }
                let encoded = try encoder.encode(record)
                pendingData.append(encoded)
                pendingData.append(0x0A)
            }
            if !pendingData.isEmpty {
                try currentHandle?.write(contentsOf: pendingData)
            }
        } catch {
            directoryPrepared = false
            Self.systemLog.error("Diagnostic write failed: \(error.localizedDescription, privacy: .public)")
        }
    }

    func flush() {
        drain()
        do {
            try currentHandle?.synchronize()
        } catch {
            Self.systemLog.error("Diagnostic flush failed: \(error.localizedDescription, privacy: .public)")
        }
    }

    func close() {
        guard !isClosed else { return }
        flush()
        try? currentHandle?.close()
        currentHandle = nil
        currentDay = nil
        isClosed = true
    }

    func cleanUp(referenceDate: Date = Date()) throws {
        try prepareDirectory()
        try closeCurrentFile()
        let expiration = referenceDate.addingTimeInterval(-Double(configuration.retentionDays) * 86_400)
        var filesRemovedByAge = 0
        var bytesRemovedByAge: UInt64 = 0
        for file in try diagnosticFiles() where file.modifiedAt < expiration {
            try fileManager.removeItem(at: file.url)
            filesRemovedByAge += 1
            bytesRemovedByAge += file.size
        }

        var retained = try diagnosticFiles().sorted { $0.modifiedAt < $1.modifiedAt }
        var totalBytes = retained.reduce(UInt64(0)) { $0 + $1.size }
        var filesRemovedBySize = 0
        var bytesRemovedBySize: UInt64 = 0
        while totalBytes > configuration.maximumBytes, let oldest = retained.first {
            try fileManager.removeItem(at: oldest.url)
            totalBytes = totalBytes >= oldest.size ? totalBytes - oldest.size : 0
            filesRemovedBySize += 1
            bytesRemovedBySize += oldest.size
            retained.removeFirst()
        }
        lastCleanupAt = referenceDate

        // A support report missing earlier days must be able to tell "retention deleted it"
        // apart from "the app was not running".
        guard filesRemovedByAge > 0 || filesRemovedBySize > 0 else { return }
        Self.record(
            category: "diagnostics",
            action: "cleaned",
            fields: [
                "retentionDays": .privateValue(.integer(Int64(configuration.retentionDays))),
                "maximumBytes": .privateValue(.unsignedInteger(configuration.maximumBytes)),
                "filesRemovedByAge": .privateValue(.integer(Int64(filesRemovedByAge))),
                "bytesRemovedByAge": .privateValue(.unsignedInteger(bytesRemovedByAge)),
                "filesRemovedBySize": .privateValue(.integer(Int64(filesRemovedBySize))),
                "bytesRemovedBySize": .privateValue(.unsignedInteger(bytesRemovedBySize)),
                "retainedFiles": .privateValue(.integer(Int64(retained.count))),
                "retainedBytes": .privateValue(.unsignedInteger(totalBytes))
            ]
        )
    }

    private func prepareDirectory() throws {
        guard !directoryPrepared else { return }
        try fileManager.createDirectory(
            at: configuration.directory,
            withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700]
        )
        try fileManager.setAttributes([.posixPermissions: 0o700], ofItemAtPath: configuration.directory.path)
        directoryPrepared = true
    }

    private func rotateIfNeeded(for day: String) throws {
        guard currentDay != day || currentHandle == nil else { return }
        try closeCurrentFile()
        let url = configuration.directory.appendingPathComponent("diagnostics-v3-\(day).jsonl")
        if !fileManager.fileExists(atPath: url.path) {
            guard fileManager.createFile(
                atPath: url.path,
                contents: nil,
                attributes: [.posixPermissions: 0o600]
            ) else {
                throw CocoaError(.fileWriteUnknown)
            }
        }
        try fileManager.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
        let handle = try FileHandle(forWritingTo: url)
        try handle.seekToEnd()
        currentHandle = handle
        currentDay = day
    }

    private func closeCurrentFile() throws {
        let handle = currentHandle
        currentHandle = nil
        currentDay = nil
        try handle?.synchronize()
        try handle?.close()
    }

    private func diagnosticFiles() throws -> [DiagnosticFile] {
        let urls = try fileManager.contentsOfDirectory(
            at: configuration.directory,
            includingPropertiesForKeys: [.contentModificationDateKey, .fileSizeKey, .isRegularFileKey],
            options: [.skipsHiddenFiles]
        )
        return try urls.compactMap { url in
            guard url.lastPathComponent.hasPrefix("diagnostics-"), url.pathExtension == "jsonl" else { return nil }
            let values = try url.resourceValues(forKeys: [.contentModificationDateKey, .fileSizeKey, .isRegularFileKey])
            guard values.isRegularFile == true else { return nil }
            return DiagnosticFile(
                url: url,
                modifiedAt: values.contentModificationDate ?? .distantPast,
                size: UInt64(max(values.fileSize ?? 0, 0))
            )
        }
    }

    nonisolated static func sanitized(_ fields: [String: Field]) -> [String: Field] {
        fields.mapValues { field in
            guard field.privacy != .secret else { return .secret }
            return Field(value: SensitiveLogFilter.sanitize(field.value), privacy: field.privacy)
        }
    }

    nonisolated private static func canonicalString(_ fields: [String: Field]) -> String {
        fields.keys.sorted().map { key in
            guard let field = fields[key] else { return key }
            return "\(key)=\(canonicalString(field.value))"
        }.joined(separator: "|")
    }

    nonisolated private static func canonicalString(_ value: Value) -> String {
        switch value {
        case .string(let value): return value
        case .integer(let value): return String(value)
        case .unsignedInteger(let value): return String(value)
        case .double(let value): return String(value)
        case .bool(let value): return String(value)
        case .array(let values): return values.map(canonicalString).joined(separator: ",")
        case .object(let values):
            return values.keys.sorted().map { key in
                "\(key):\(values[key].map(canonicalString) ?? "null")"
            }.joined(separator: ",")
        case .null: return "null"
        }
    }

    private struct DiagnosticFile {
        let url: URL
        let modifiedAt: Date
        let size: UInt64
    }
}
