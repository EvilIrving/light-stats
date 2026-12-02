//
//  ProcessTerminationPolicyTests.swift
//  Light Stats Tests
//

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

    func testProcessSamplerForceRefreshReturnsLiveSample() async {
        let sampler = ProcessSampler()
        let first = await sampler.sample()
        let forced = await sampler.sample(forceRefresh: true)
        XCTAssertTrue(first.contains { $0.pid == getpid() })
        XCTAssertTrue(forced.contains { $0.pid == getpid() })
    }
}
