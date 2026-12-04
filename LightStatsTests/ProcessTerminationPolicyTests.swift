//
//  ProcessTerminationPolicyTests.swift
//  Light Stats Tests
//

import AppKit
import Darwin
import XCTest
@testable import Light_Stats

final class ProcessTerminationPolicyTests: XCTestCase {

    private let identity = ProcessIdentity(pid: 4242, startSeconds: 1_000, startMicroseconds: 500)

    func testGracefulExitReturnsPromptlyWhenAppExits() async {
        var reads = 0
        var termSignals = 0
        var sleepCount = 0

        let outcome = await ProcessTerminationPolicy.requestGracefulExit(
            identity: identity,
            timeout: 2.0,
            pollInterval: 0.05,
            readIdentity: { _ in
                reads += 1
                // Initial check + first poll see alive; second poll sees process exited.
                return reads <= 2 ? self.identity : nil
            },
            requestAppTerminate: { true },
            sendTermSignal: { _ in
                termSignals += 1
                return true
            },
            sleep: { _ in sleepCount += 1 }
        )

        XCTAssertEqual(outcome, .exited)
        XCTAssertEqual(termSignals, 0, "AppKit 正常退出成功时不应补发 SIGTERM")
        XCTAssertEqual(sleepCount, 1, "进程退出后应立刻返回，不应空等整个超时")
    }

    func testGracefulExitFallsBackToSigTermWhenAppKitRefuses() async {
        var reads = 0
        var sentTerm = false

        let outcome = await ProcessTerminationPolicy.requestGracefulExit(
            identity: identity,
            timeout: 0.2,
            pollInterval: 0.05,
            readIdentity: { _ in
                reads += 1
                return sentTerm && reads >= 3 ? nil : self.identity
            },
            requestAppTerminate: { false },
            sendTermSignal: { target in
                XCTAssertEqual(target, self.identity)
                sentTerm = true
                return true
            },
            sleep: { _ in }
        )

        XCTAssertEqual(outcome, .exited)
        XCTAssertTrue(sentTerm)
    }

    func testGracefulExitTimesOutWithoutEscalatingToSigKill() async {
        var termSignals = 0
        var sleepCalls = 0

        let outcome = await ProcessTerminationPolicy.requestGracefulExit(
            identity: identity,
            timeout: 0.15,
            pollInterval: 0.05,
            readIdentity: { _ in self.identity },
            requestAppTerminate: { true },
            sendTermSignal: { _ in
                termSignals += 1
                return true
            },
            sleep: { _ in sleepCalls += 1 }
        )

        XCTAssertEqual(outcome, .timedOut, "超时未退出应交由弹窗询问用户，不得静默强杀")
        XCTAssertEqual(termSignals, 0)
        XCTAssertEqual(sleepCalls, 3)
    }

    func testGracefulExitBlocksOnInitialIdentityMismatch() async {
        let reused = ProcessIdentity(pid: 4242, startSeconds: 1_001, startMicroseconds: 500)
        var requested = false

        let outcome = await ProcessTerminationPolicy.requestGracefulExit(
            identity: identity,
            readIdentity: { _ in reused },
            requestAppTerminate: {
                requested = true
                return true
            },
            sendTermSignal: { _ in
                requested = true
                return true
            },
            sleep: { _ in }
        )

        XCTAssertEqual(outcome, .identityMismatch)
        XCTAssertFalse(requested, "PID 已被复用时不得发起退出或发信号")
    }

    func testGracefulExitTreatsMidPollPidReuseAsExited() async {
        let reused = ProcessIdentity(pid: 4242, startSeconds: 1_001, startMicroseconds: 500)
        var reads = 0

        let outcome = await ProcessTerminationPolicy.requestGracefulExit(
            identity: identity,
            timeout: 0.5,
            pollInterval: 0.05,
            readIdentity: { _ in
                reads += 1
                return reads == 1 ? self.identity : reused
            },
            requestAppTerminate: { true },
            sendTermSignal: { _ in true },
            sleep: { _ in }
        )

        XCTAssertEqual(outcome, .exited)
    }

    func testOrphanedChildEscalatesOnlyWhenIdentityPersists() async {
        var signals: [Int32] = []
        let killed = await ProcessTerminationPolicy.terminateOrphanedChild(
            identity: identity,
            timeout: 0.1,
            pollInterval: 0.05,
            readIdentity: { _ in self.identity },
            sendSignal: { sig, target in
                XCTAssertEqual(target, self.identity)
                signals.append(sig)
                return true
            },
            sleep: { _ in }
        )
        XCTAssertTrue(killed)
        XCTAssertEqual(signals, [SIGTERM, SIGKILL])

        var reusedSignals: [Int32] = []
        let reused = ProcessIdentity(pid: 4242, startSeconds: 1_002, startMicroseconds: 500)
        var reads = 0
        let stoppedOnReuse = await ProcessTerminationPolicy.terminateOrphanedChild(
            identity: identity,
            timeout: 0.1,
            pollInterval: 0.05,
            readIdentity: { _ in
                reads += 1
                return reads == 1 ? self.identity : reused
            },
            sendSignal: { sig, _ in
                reusedSignals.append(sig)
                return true
            },
            sleep: { _ in }
        )
        XCTAssertTrue(stoppedOnReuse)
        XCTAssertEqual(reusedSignals, [SIGTERM], "子进程 PID 被复用后不得继续发送 SIGKILL")
    }

    func testGracefulTimeoutCoversSlowElectronShutdowns() {
        XCTAssertGreaterThanOrEqual(
            ProcessTerminationPolicy.gracefulTimeout,
            5.0,
            "多进程 Electron 应用在内存吃紧时正常退出常见超过 2 秒，超时窗口过短会误报未响应"
        )
    }

    func testForceTerminateAppAsyncSucceedsEvenWhenChildAlreadyExited() async throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sleep")
        process.arguments = ["30"]
        try process.run()
        let pid = process.processIdentifier
        defer {
            if process.isRunning {
                kill(pid, SIGKILL)
                process.waitUntilExit()
            }
        }

        guard let mainIdentity = ProcessIdentityReader.read(pid) else {
            XCTFail("应能读取刚启动子进程的 ProcessIdentity")
            return
        }
        let deadChildIdentity = ProcessIdentity(pid: 999_991, startSeconds: 1, startMicroseconds: 1)
        let app = AppGroup(
            id: pid,
            name: "SleepProbe",
            icon: NSImage(),
            totalMemoryBytes: 0,
            processCount: 2,
            allPids: [pid, deadChildIdentity.pid],
            terminablePids: [pid, deadChildIdentity.pid],
            isTerminable: true,
            bundleIdentifier: nil,
            bundlePath: nil,
            execPath: "/bin/sleep",
            processIdentities: [
                pid: mainIdentity,
                deadChildIdentity.pid: deadChildIdentity
            ]
        )

        let success = await ProcessService.shared.forceTerminateAppAsync(app)
        process.waitUntilExit()

        XCTAssertTrue(success, "主进程强杀成功时，已提前退出的子进程不应把结果拉成失败")
        XCTAssertNil(ProcessIdentityReader.read(pid))
    }

    func testProcessIdentityReaderTreatsZombieProcessAsExited() throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/true")
        try process.run()
        let pid = process.processIdentifier
        defer {
            process.waitUntilExit()
        }

        // `/usr/bin/true` 立刻退出；在 waitUntilExit 回收前内核仍保留僵尸表项（SZOMB），
        // ProcessIdentityReader.read 必须将其视为已退出，不能拖满退出轮询超时。
        let deadline = Date().addingTimeInterval(2.0)
        while ProcessIdentityReader.read(pid) != nil && Date() < deadline {
            Thread.sleep(forTimeInterval: 0.01)
        }
        XCTAssertNil(ProcessIdentityReader.read(pid))
    }

    func testProcessSamplerForceRefreshReturnsLiveSample() async {
        let sampler = ProcessSampler()
        let first = await sampler.sample()
        let forced = await sampler.sample(forceRefresh: true)
        XCTAssertTrue(first.contains { $0.pid == getpid() })
        XCTAssertTrue(forced.contains { $0.pid == getpid() })
    }
}
