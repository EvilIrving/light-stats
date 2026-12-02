//
//  PerformanceLogService.swift
//  Light Stats
//
//  Explicit, user-started product performance recording. This storage is
//  intentionally separate from diagnostic support logs and support reports.
//

import Foundation
import os

actor PerformanceLogService {
    private struct PendingRecord: Sendable {
        let timestamp: Date
        let sessionID: String
        let action: String
        let fields: [String: DiagnosticLogService.Field]
    }

    private struct Record: Codable, Sendable {
        let schemaVersion: Int
        let timestamp: Date
        let sessionID: String
        let action: String
        let fields: [String: DiagnosticLogService.Field]

        init(
            timestamp: Date,
            sessionID: String,
            action: String,
            fields: [String: DiagnosticLogService.Field]
        ) {
            schemaVersion = 1
            self.timestamp = timestamp
            self.sessionID = sessionID
            self.action = action
            self.fields = fields
        }
    }

    static let shared = PerformanceLogService()

    nonisolated static var recordingsDirectoryURL: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        return base.appendingPathComponent("Light Stats/Performance Recordings", isDirectory: true)
    }

    private static let logger = AppLogger(category: "PerformanceRecording", mirrorsToJournal: false)
    private static let retentionDays = 14
    private static let defaultMaximumBytes: UInt64 = 50 * 1_024 * 1_024

    private let encoder: JSONEncoder
    private let dayFormatter: DateFormatter
    private let directory: URL
    private let maximumBytes: UInt64
    nonisolated private let pendingRecords = OSAllocatedUnfairLock<[PendingRecord]>(initialState: [])
    private var directoryPrepared = false
    private var currentDay: String?
    private var currentHandle: FileHandle?

    init(
        directory: URL = PerformanceLogService.recordingsDirectoryURL,
        maximumBytes: UInt64 = PerformanceLogService.defaultMaximumBytes
    ) {
        self.directory = directory
        self.maximumBytes = maximumBytes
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

    nonisolated static func record(
        action: String,
        sessionID: String,
        fields: [String: DiagnosticLogService.Field]
    ) {
        shared.enqueue(action: action, sessionID: sessionID, fields: fields, timestamp: Date())
    }

    nonisolated static func flushSync(timeout: TimeInterval = 0.5) {
        shared.flushSync(timeout: timeout)
    }

    /// Synchronously buffers a record before scheduling background I/O so an immediate
    /// `flushSync()` cannot overtake pending `.utility` writes on app termination.
    nonisolated func enqueue(
        action: String,
        sessionID: String,
        fields: [String: DiagnosticLogService.Field],
        timestamp: Date = Date()
    ) {
        let entry = PendingRecord(
            timestamp: timestamp,
            sessionID: sessionID,
            action: action,
            fields: fields
        )
        let shouldSchedule = pendingRecords.withLock { queue -> Bool in
            queue.append(entry)
            return queue.count == 1
        }
        guard shouldSchedule else { return }
        Task.detached(priority: .utility) {
            await self.drainPending()
        }
    }

    nonisolated func flushSync(timeout: TimeInterval = 0.5) {
        let semaphore = DispatchSemaphore(value: 0)
        Task.detached(priority: .userInitiated) {
            await self.flush()
            semaphore.signal()
        }
        _ = semaphore.wait(timeout: .now() + timeout)
    }

    func append(
        action: String,
        sessionID: String,
        fields: [String: DiagnosticLogService.Field],
        timestamp: Date = Date()
    ) {
        drainPending()
        let record = Record(
            timestamp: timestamp,
            sessionID: sessionID,
            action: action,
            fields: DiagnosticLogService.sanitized(fields)
        )
        append(record)
    }

    func flush() {
        drainPending()
        do {
            try currentHandle?.synchronize()
        } catch {
            Self.logger.error("Performance recording flush failed: \(error.localizedDescription)")
        }
    }

    private func drainPending() {
        while true {
            let batch = pendingRecords.withLock { queue -> [PendingRecord] in
                guard !queue.isEmpty else { return [] }
                let drained = queue
                queue.removeAll(keepingCapacity: true)
                return drained
            }
            guard !batch.isEmpty else { return }
            for item in batch {
                let record = Record(
                    timestamp: item.timestamp,
                    sessionID: item.sessionID,
                    action: item.action,
                    fields: DiagnosticLogService.sanitized(item.fields)
                )
                append(record)
            }
        }
    }

    func close() {
        flush()
        let handle = currentHandle
        currentHandle = nil
        currentDay = nil
        try? handle?.close()
    }

    private func append(_ record: Record) {
        do {
            try prepareDirectory()
            try rotateIfNeeded(for: record.timestamp)
            var data = try encoder.encode(record)
            data.append(0x0A)
            try currentHandle?.write(contentsOf: data)
        } catch {
            directoryPrepared = false
            Self.logger.error("Performance recording write failed: \(error.localizedDescription)")
        }
    }

    private func prepareDirectory() throws {
        guard !directoryPrepared else { return }
        let fileManager = FileManager.default
        try fileManager.createDirectory(
            at: directory,
            withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700]
        )
        try fileManager.setAttributes([.posixPermissions: 0o700], ofItemAtPath: directory.path)
        directoryPrepared = true
    }

    private func rotateIfNeeded(for date: Date) throws {
        let day = dayFormatter.string(from: date)
        guard currentDay != day || currentHandle == nil else { return }
        let previous = currentHandle
        currentHandle = nil
        currentDay = nil
        try previous?.synchronize()
        try previous?.close()
        try cleanUp(referenceDate: date)

        let url = directory.appendingPathComponent("performance-v1-\(day).jsonl")
        if !FileManager.default.fileExists(atPath: url.path) {
            guard FileManager.default.createFile(
                atPath: url.path,
                contents: nil,
                attributes: [.posixPermissions: 0o600]
            ) else {
                throw CocoaError(.fileWriteUnknown)
            }
        }
        let handle = try FileHandle(forWritingTo: url)
        try handle.seekToEnd()
        currentHandle = handle
        currentDay = day
    }

    func cleanUp(referenceDate: Date = Date()) throws {
        let fileManager = FileManager.default
        let expiration = referenceDate.addingTimeInterval(-Double(Self.retentionDays) * 86_400)
        let urls = try fileManager.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: [.contentModificationDateKey, .fileSizeKey, .isRegularFileKey],
            options: [.skipsHiddenFiles]
        )
        var retained: [(url: URL, modifiedAt: Date, size: UInt64)] = []
        for url in urls where url.lastPathComponent.hasPrefix("performance-") {
            let values = try url.resourceValues(forKeys: [.contentModificationDateKey, .fileSizeKey, .isRegularFileKey])
            guard values.isRegularFile == true else { continue }
            let modifiedAt = values.contentModificationDate ?? .distantPast
            if modifiedAt < expiration {
                try fileManager.removeItem(at: url)
            } else {
                retained.append((url, modifiedAt, UInt64(max(values.fileSize ?? 0, 0))))
            }
        }
        retained.sort { $0.modifiedAt < $1.modifiedAt }
        var totalBytes = retained.reduce(UInt64(0)) { $0 + $1.size }
        while totalBytes > maximumBytes, let oldest = retained.first {
            try fileManager.removeItem(at: oldest.url)
            totalBytes = totalBytes >= oldest.size ? totalBytes - oldest.size : 0
            retained.removeFirst()
        }
    }
}
