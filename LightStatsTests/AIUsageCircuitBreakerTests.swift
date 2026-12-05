//
//  AIUsageCircuitBreakerTests.swift
//  LightStatsTests
//
//  验证 AI 额度采集的按提供商独立过期判断、退避熔断与自动恢复，防止单厂商异常拖累全量轮询，
//  同时确保本地/IDE 凭证刷新后不会永久锁死。
//

import Foundation
import XCTest
@testable import Light_Stats

final class AIUsageCircuitBreakerTests: XCTestCase {

    func testBrokenProviderDoesNotTriggerHealthyFreshProvider() {
        var policy = AIUsageCircuitBreakerPolicy()
        let t0 = Date(timeIntervalSince1970: 1_000)

        policy.recordSuccess(for: .claude, at: t0)
        let transition = policy.recordFailure(for: .deepseek, error: .credentialsMissing, at: t0)
        XCTAssertEqual(transition, .tripped)

        let t1 = t0.addingTimeInterval(20)
        XCTAssertFalse(
            policy.shouldRefresh(.claude, at: t1, staleThreshold: 60, trigger: .popoverOpen),
            "健康且未过期的提供商不应因其他提供商失败而被迫重拉"
        )
        XCTAssertFalse(
            policy.shouldRefresh(.deepseek, at: t1, staleThreshold: 60, trigger: .popoverOpen),
            "失败厂商在冷却窗口内不应在反复开面板时被重复请求"
        )

        let tStale = t0.addingTimeInterval(65)
        XCTAssertTrue(
            policy.shouldRefresh(.claude, at: tStale, staleThreshold: 60, trigger: .popoverOpen),
            "健康提供商过期后应独立刷新"
        )
    }

    func testLocalAndAuthErrorsBackOffWithoutPermanentLockout() {
        let authErrors: [AIUsageError] = [
            .credentialsMissing,
            .tokenExpired,
            .endpointNotFound
        ]
        let now = Date(timeIntervalSince1970: 2_000)

        for error in authErrors {
            var policy = AIUsageCircuitBreakerPolicy()
            let transition = policy.recordFailure(for: .claude, error: error, at: now)
            XCTAssertEqual(transition, .tripped, "\(error) 应记录首次熔断状态转换")

            XCTAssertFalse(policy.shouldRefresh(.claude, at: now.addingTimeInterval(30), staleThreshold: 60, trigger: .popoverOpen))
            XCTAssertTrue(
                policy.shouldRefresh(.claude, at: now.addingTimeInterval(61), staleThreshold: 60, trigger: .popoverOpen),
                "用户在终端刷新本地凭证后，超过短冷却打开面板应能自动恢复"
            )

            XCTAssertFalse(policy.shouldRefresh(.claude, at: now.addingTimeInterval(120), staleThreshold: 60, trigger: .timer))
            XCTAssertTrue(
                policy.shouldRefresh(.claude, at: now.addingTimeInterval(301), staleThreshold: 60, trigger: .timer),
                "后台定时器退避后仍应允许自动恢复探测"
            )
            XCTAssertTrue(policy.shouldRefresh(.claude, at: now, staleThreshold: 60, trigger: .manual))
        }
    }

    func testKeychainDeniedSuppressesBackgroundTimerButAllowsLaterPopoverRecovery() {
        var policy = AIUsageCircuitBreakerPolicy()
        let now = Date(timeIntervalSince1970: 3_000)

        XCTAssertEqual(policy.recordFailure(for: .cursor, error: .keychainAccessDenied, at: now), .tripped)
        XCTAssertFalse(
            policy.shouldRefresh(.cursor, at: now.addingTimeInterval(86_400), staleThreshold: 60, trigger: .timer),
            "用户拒绝钥匙串授权后，后台定时器不得反复弹系统授权框"
        )
        XCTAssertFalse(policy.shouldRefresh(.cursor, at: now.addingTimeInterval(120), staleThreshold: 60, trigger: .popoverOpen))
        XCTAssertTrue(
            policy.shouldRefresh(.cursor, at: now.addingTimeInterval(301), staleThreshold: 60, trigger: .popoverOpen),
            "用户后续主动打开面板且冷却结束后可重新尝试"
        )
        XCTAssertEqual(policy.recordSuccess(for: .cursor, at: now.addingTimeInterval(305)), .recovered)
        XCTAssertTrue(policy.shouldRefresh(.cursor, at: now.addingTimeInterval(400), staleThreshold: 60, trigger: .timer))
    }

    func testTransientFailuresBackOffThenRecover() {
        var policy = AIUsageCircuitBreakerPolicy()
        let t0 = Date(timeIntervalSince1970: 5_000)

        XCTAssertEqual(policy.recordFailure(for: .codex, error: .network, at: t0), .unchanged)
        XCTAssertFalse(policy.shouldRefresh(.codex, at: t0.addingTimeInterval(30), staleThreshold: 60, trigger: .popoverOpen))
        XCTAssertTrue(policy.shouldRefresh(.codex, at: t0.addingTimeInterval(61), staleThreshold: 60, trigger: .popoverOpen))

        let t1 = t0.addingTimeInterval(61)
        XCTAssertEqual(policy.recordFailure(for: .codex, error: .network, at: t1), .unchanged)
        XCTAssertFalse(policy.shouldRefresh(.codex, at: t1.addingTimeInterval(120), staleThreshold: 60, trigger: .timer))
        XCTAssertTrue(policy.shouldRefresh(.codex, at: t1.addingTimeInterval(181), staleThreshold: 60, trigger: .timer))

        let t2 = t1.addingTimeInterval(181)
        XCTAssertEqual(policy.recordFailure(for: .codex, error: .decoding, at: t2), .tripped, "连续三次瞬态失败应进入熔断态")
        XCTAssertEqual(policy.trippedProviders()[.codex], .decoding)
        XCTAssertFalse(policy.shouldRefresh(.codex, at: t2.addingTimeInterval(299), staleThreshold: 60, trigger: .timer))
        XCTAssertTrue(policy.shouldRefresh(.codex, at: t2.addingTimeInterval(301), staleThreshold: 60, trigger: .timer))

        let recovered = policy.recordSuccess(for: .codex, at: t2.addingTimeInterval(302))
        XCTAssertEqual(recovered, .recovered)
        XCTAssertTrue(policy.trippedProviders().isEmpty)
    }

    func testPruningDisabledProviderClearsTrippedState() {
        var policy = AIUsageCircuitBreakerPolicy()
        let now = Date(timeIntervalSince1970: 9_000)
        policy.recordFailure(for: .grok, error: .tokenExpired, at: now)
        XCTAssertTrue(policy.entry(for: .grok).isCircuitTripped)

        policy.prune(keeping: [.claude])
        XCTAssertFalse(policy.entry(for: .grok).isCircuitTripped)
        XCTAssertTrue(policy.shouldRefresh(.grok, at: now, staleThreshold: 60, trigger: .popoverOpen))
    }
}
