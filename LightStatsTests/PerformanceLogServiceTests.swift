//
//  PerformanceLogServiceTests.swift
//  LightStatsTests
//

import Foundation
import XCTest
@testable import Light_Stats

final class PerformanceLogServiceTests: XCTestCase {
    func testPerformanceRecordUsesIndependentSchemaAndSanitizesFields() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let service = PerformanceLogService(directory: directory)

        await service.append(
            action: "sampled",
            sessionID: "session-test",
            fields: ["path": .privateValue("\(NSHomeDirectory())/secret")],
            timestamp: Date(timeIntervalSince1970: 1_700_000_000)
        )
        await service.close()

        let file = try XCTUnwrap(
            FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil).first
        )
        let object = try XCTUnwrap(
            JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: Any]
        )
        XCTAssertEqual(object["schemaVersion"] as? Int, 1)
        XCTAssertEqual(object["sessionID"] as? String, "session-test")
        XCTAssertNil(object["category"], "Performance records must not masquerade as diagnostic events")

        let fields = try XCTUnwrap(object["fields"] as? [String: Any])
        let path = try XCTUnwrap(fields["path"] as? [String: Any])
        XCTAssertEqual(path["value"] as? String, "~/secret")
    }

    func testCleanupEnforcesMaximumBytesCap() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)

        let older = directory.appendingPathComponent("performance-v1-2026-01-01.jsonl")
        let newer = directory.appendingPathComponent("performance-v1-2026-01-02.jsonl")
        FileManager.default.createFile(atPath: older.path, contents: Data(repeating: 1, count: 80))
        FileManager.default.createFile(atPath: newer.path, contents: Data(repeating: 2, count: 80))
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        try FileManager.default.setAttributes([.modificationDate: now.addingTimeInterval(-100)], ofItemAtPath: older.path)
        try FileManager.default.setAttributes([.modificationDate: now], ofItemAtPath: newer.path)

        let service = PerformanceLogService(directory: directory, maximumBytes: 100)
        try await service.cleanUp(referenceDate: now)

        XCTAssertFalse(FileManager.default.fileExists(atPath: older.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: newer.path))
    }

    func testFlushSyncDrainsPendingEnqueuedRecordsDeterministically() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let service = PerformanceLogService(directory: directory)
        let now = Date(timeIntervalSince1970: 1_700_000_000)

        for index in 0..<5 {
            service.enqueue(
                action: "sampled",
                sessionID: "session-flush",
                fields: ["index": .privateValue(.integer(Int64(index)))],
                timestamp: now.addingTimeInterval(TimeInterval(index))
            )
        }
        service.flushSync(timeout: 2.0)

        let file = try XCTUnwrap(
            FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil).first
        )
        let lines = try String(contentsOf: file, encoding: .utf8)
            .split(separator: "\n")
        XCTAssertEqual(lines.count, 5)
    }
}
