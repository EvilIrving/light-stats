//
//  AXCommandQueuePriorityTests.swift
//  LightStatsTests
//
//  验证 AXCommandQueue 单串行队列上的交互优先调度、跨波休眠不阻塞交互调用，
//  以及 ScreenGeometryProvider 后台线程 O(1) 缓存读取。
//

import CoreGraphics
import Foundation
import XCTest
@testable import Light_Stats

final class AXCommandQueuePriorityTests: XCTestCase {

    func testInteractiveJobsPreemptQueuedBackgroundJobsOnSingleSerialQueue() {
        let queue = AXCommandQueue()
        let gate = DispatchSemaphore(value: 0)
        let allDone = expectation(description: "all queued jobs finished")
        allDone.expectedFulfillmentCount = 4

        let lock = NSLock()
        var order: [String] = []
        func record(_ tag: String) {
            lock.withLock { order.append(tag) }
            allDone.fulfill()
        }

        queue.async(priority: .background, label: "blocker") {
            gate.wait()
        }
        queue.async(priority: .background, label: "bg1") { record("bg1") }
        queue.async(priority: .background, label: "bg2") { record("bg2") }
        queue.async(priority: .interactive, label: "int1") { record("int1") }
        queue.async(priority: .interactive, label: "int2") { record("int2") }

        gate.signal()
        wait(for: [allDone], timeout: 3.0)

        XCTAssertEqual(order, ["int1", "int2", "bg1", "bg2"], "交互操作必须在后台批量枚举前出队执行")
    }

    func testInteractiveSyncPreemptsQueuedBackgroundWorkAndAllowsReentrancy() {
        let queue = AXCommandQueue()
        let gate = DispatchSemaphore(value: 0)
        let bgStarted = DispatchSemaphore(value: 0)
        let bgDone = expectation(description: "background work finished")

        let lock = NSLock()
        var order: [String] = []

        queue.async(priority: .background, label: "holder") {
            bgStarted.signal()
            gate.wait()
        }
        bgStarted.wait()

        queue.async(priority: .background, label: "bg-queued") {
            lock.withLock { order.append("bg") }
            bgDone.fulfill()
        }

        let syncResultQueue = DispatchQueue.global(qos: .userInteractive)
        let syncReady = DispatchSemaphore(value: 0)
        var value = 0
        syncResultQueue.async {
            value = queue.sync(priority: .interactive, label: "interactive-sync") {
                lock.withLock { order.append("sync-outer") }
                return queue.sync(priority: .interactive, label: "interactive-nested") {
                    lock.withLock { order.append("sync-inner") }
                    return 99
                }
            }
            syncReady.signal()
        }

        Thread.sleep(forTimeInterval: 0.02)
        gate.signal()
        XCTAssertEqual(syncReady.wait(timeout: .now() + 2.0), .success)
        wait(for: [bgDone], timeout: 2.0)

        XCTAssertEqual(value, 99)
        XCTAssertEqual(order, ["sync-outer", "sync-inner", "bg"])
    }

    func testOffQueueSleepBetweenWavesDoesNotBlockInteractiveCommands() {
        let queue = AXCommandQueue()
        let wave1Done = DispatchSemaphore(value: 0)
        let wave2Done = expectation(description: "wave2 finished")

        DispatchQueue.global(qos: .userInteractive).async {
            queue.sync(label: "wave1") { _ = 1 }
            wave1Done.signal()
            usleep(90_000)
            queue.sync(label: "wave2") { _ = 2 }
            wave2Done.fulfill()
        }

        XCTAssertEqual(wave1Done.wait(timeout: .now() + 2.0), .success)

        let started = ProcessInfo.processInfo.systemUptime
        let quick = queue.sync(priority: .interactive, label: "drag-resolve") { 7 }
        let elapsedMs = (ProcessInfo.processInfo.systemUptime - started) * 1_000

        XCTAssertEqual(quick, 7)
        XCTAssertLessThan(elapsedMs, 30.0, "90ms 稳定等待已移出 AXCommandQueue，期间交互调用不应被阻塞")
        wait(for: [wave2Done], timeout: 2.0)
    }

    func testScreenGeometryCacheReadsAreFastOffMainThread() async {
        await MainActor.run {
            ScreenGeometryProvider.refreshOnMainActor()
        }

        let elapsedMs: Double = await Task.detached(priority: .userInitiated) {
            let started = ProcessInfo.processInfo.systemUptime
            for i in 0..<2_000 {
                _ = ScreenGeometryProvider.screen(containing: CGPoint(x: CGFloat(i % 800), y: 200))
            }
            return (ProcessInfo.processInfo.systemUptime - started) * 1_000
        }.value

        XCTAssertLessThan(elapsedMs, 50.0, "2000 次后台线程屏幕查询应纯走内存快照，无 NSScreen IPC 开销")
    }

    func testHighConcurrencyMixedPrioritySyncReturnsAllValues() {
        let queue = AXCommandQueue()
        let total = 200
        let group = DispatchGroup()
        let lock = NSLock()
        var results: [Int] = []
        results.reserveCapacity(total)

        for index in 0..<total {
            group.enter()
            let priority: AXCommandQueue.Priority = index.isMultiple(of: 3) ? .interactive : .background
            DispatchQueue.global(qos: .userInitiated).async {
                let value = queue.sync(priority: priority, label: "stress") { index * 2 }
                lock.withLock { results.append(value) }
                group.leave()
            }
        }

        XCTAssertEqual(group.wait(timeout: .now() + 5.0), .success)
        XCTAssertEqual(results.count, total)
        XCTAssertEqual(Set(results), Set((0..<total).map { $0 * 2 }))
    }

    func testDiagnosticLogSharedWritesToTemporaryDirectoryDuringXCTest() async throws {
        let marker = "test-isolation-\(UUID().uuidString)"
        DiagnosticLogService.record(category: "testIsolation", action: marker, fields: ["marker": marker])
        await DiagnosticLogService.shared.flush()

        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("LightStatsTests-Diagnostics", isDirectory: true)
        let tempFiles = (try? FileManager.default.contentsOfDirectory(
            at: tempDir,
            includingPropertiesForKeys: nil
        )) ?? []
        let foundInTemp = tempFiles.contains { url in
            guard let text = try? String(contentsOf: url, encoding: .utf8) else { return false }
            return text.contains(marker)
        }
        XCTAssertTrue(foundInTemp, "测试期间 DiagnosticLogService.shared 必须写入临时目录")

        let prodFiles = (try? FileManager.default.contentsOfDirectory(
            at: DiagnosticLogService.diagnosticsDirectoryURL,
            includingPropertiesForKeys: nil
        )) ?? []
        let foundInProd = prodFiles.contains { url in
            guard let text = try? String(contentsOf: url, encoding: .utf8) else { return false }
            return text.contains(marker)
        }
        XCTAssertFalse(foundInProd, "测试日志不得写入用户生产 Diagnostics 目录")
    }
}
