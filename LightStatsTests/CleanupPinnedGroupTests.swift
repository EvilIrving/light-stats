//
//  CleanupPinnedGroupTests.swift
//  Light Stats Tests
//
//  Pure rules for the Cleanup pinned batch-quit group. No live processes.
//

import AppKit
import XCTest
@testable import Light_Stats

final class CleanupPinnedGroupTests: XCTestCase {

    private let icon = NSImage()

    func testMemberKeyPrefersBundleIdOverPath() {
        XCTAssertEqual(
            CleanupPinnedGroupPolicy.memberKey(
                bundleIdentifier: "com.example.app",
                bundlePath: "/Applications/Example.app"
            ),
            "com.example.app"
        )
    }

    func testMemberKeyFallsBackToBundlePath() {
        XCTAssertEqual(
            CleanupPinnedGroupPolicy.memberKey(
                bundleIdentifier: nil,
                bundlePath: "/Applications/Example.app"
            ),
            "/Applications/Example.app"
        )
        XCTAssertEqual(
            CleanupPinnedGroupPolicy.memberKey(
                bundleIdentifier: "",
                bundlePath: "/Applications/Example.app"
            ),
            "/Applications/Example.app"
        )
    }

    func testMemberKeyNilWhenNeitherPresent() {
        XCTAssertNil(CleanupPinnedGroupPolicy.memberKey(bundleIdentifier: nil, bundlePath: nil))
        XCTAssertNil(CleanupPinnedGroupPolicy.memberKey(bundleIdentifier: "", bundlePath: ""))
    }

    func testBackgroundAndNonTerminableRowsCannotPin() {
        let background = makeApp(
            id: AppGroup.backgroundGroupId,
            name: "Background",
            terminable: false,
            bundleId: nil
        )
        let pinnedStub = makeApp(
            id: AppGroup.pinnedGroupId,
            name: "Pinned",
            terminable: false,
            bundleId: "pinned"
        )
        let locked = makeApp(id: 42, name: "Locked", terminable: false, bundleId: "com.locked")
        XCTAssertFalse(CleanupPinnedGroupPolicy.canPin(background))
        XCTAssertFalse(CleanupPinnedGroupPolicy.canPin(pinnedStub))
        XCTAssertFalse(CleanupPinnedGroupPolicy.canPin(locked))
    }

    func testTerminableAppCanPin() {
        let app = makeApp(id: 7, name: "Safari", terminable: true, bundleId: "com.apple.Safari")
        XCTAssertTrue(CleanupPinnedGroupPolicy.canPin(app))
        XCTAssertEqual(CleanupPinnedGroupPolicy.memberKey(for: app), "com.apple.Safari")
    }

    func testDropPayloadMustMatchRunningEligibleApp() {
        let safari = makeApp(id: 1, name: "Safari", terminable: true, bundleId: "com.apple.Safari")
        let chrome = makeApp(id: 2, name: "Chrome", terminable: true, bundleId: "com.google.Chrome")
        XCTAssertEqual(
            CleanupPinnedGroupPolicy.validatedDropKey("com.apple.Safari", among: [safari, chrome]),
            "com.apple.Safari"
        )
        XCTAssertNil(
            CleanupPinnedGroupPolicy.validatedDropKey("com.missing.app", among: [safari, chrome]),
            "不属于当前运行列表的 payload 必须忽略"
        )
        XCTAssertNil(CleanupPinnedGroupPolicy.validatedDropKey("", among: [safari]))
    }

    func testInsertIsIdempotent() {
        let first = CleanupPinnedGroupPolicy.inserting("a", into: [])
        XCTAssertEqual(first.keys, ["a"])
        XCTAssertTrue(first.changed)
        let second = CleanupPinnedGroupPolicy.inserting("a", into: first.keys)
        XCTAssertEqual(second.keys, ["a"])
        XCTAssertFalse(second.changed, "重复入组是幂等 no-op")
    }

    func testPartitionMovesOnlyPinnedRunningMembers() {
        let safari = makeApp(id: 1, name: "Safari", terminable: true, bundleId: "com.apple.Safari")
        let mail = makeApp(id: 2, name: "Mail", terminable: true, bundleId: "com.apple.mail")
        let background = makeApp(
            id: AppGroup.backgroundGroupId,
            name: "Background",
            terminable: false,
            bundleId: nil
        )
        let (top, pinned) = CleanupPinnedGroupPolicy.partition(
            [safari, mail, background],
            pinnedKeys: ["com.apple.Safari", "com.not.running"]
        )
        XCTAssertEqual(top.map(\.id), [mail.id, AppGroup.backgroundGroupId])
        XCTAssertEqual(pinned.map(\.bundleIdentifier), ["com.apple.Safari"])
    }

    func testPartitionPreservesPinnedKeysForAppsNotCurrentlyRunning() {
        // "com.not.running" stays in the persisted key set (caller concern);
        // partition only reports currently running members.
        let mail = makeApp(id: 2, name: "Mail", terminable: true, bundleId: "com.apple.mail")
        let (_, pinned) = CleanupPinnedGroupPolicy.partition(
            [mail],
            pinnedKeys: ["com.apple.Safari", "com.apple.mail"]
        )
        XCTAssertEqual(pinned.map(\.bundleIdentifier), ["com.apple.mail"])
        XCTAssertEqual(
            CleanupPinnedGroupPolicy.runningMemberCount(pinnedMembers: pinned),
            1,
            "计数只统计当前在运行的分组成员"
        )
    }

    func testBatchPlanSkipsNonTerminableAndKeepsOrder() {
        let a = makeApp(id: 1, name: "A", terminable: true, bundleId: "a")
        let b = makeApp(id: 2, name: "B", terminable: false, bundleId: "b")
        let c = makeApp(id: 3, name: "C", terminable: true, bundleId: "c")
        let plan = CleanupPinnedGroupPolicy.batchTerminationPlan(from: [a, b, c])
        XCTAssertEqual(plan.map(\.id), [1, 3])
    }

    func testRepartitionPreservesExistingPinnedMembersWhenPinningSecondApp() {
        let safari = makeApp(id: 1, name: "Safari", terminable: true, bundleId: "com.apple.Safari", memory: 500)
        let chrome = makeApp(id: 2, name: "Chrome", terminable: true, bundleId: "com.google.Chrome", memory: 900)
        let mail = makeApp(id: 3, name: "Mail", terminable: true, bundleId: "com.apple.mail", memory: 200)

        let first = CleanupPinnedGroupPolicy.partition([chrome, safari, mail], pinnedKeys: ["com.apple.Safari"])
        let second = CleanupPinnedGroupPolicy.repartition(
            top: first.top,
            pinnedMembers: first.pinnedMembers,
            pinnedKeys: ["com.apple.Safari", "com.google.Chrome"]
        )

        XCTAssertEqual(second.top.map(\.bundleIdentifier), ["com.apple.mail"])
        XCTAssertEqual(
            second.pinnedMembers.map(\.bundleIdentifier),
            ["com.google.Chrome", "com.apple.Safari"],
            "追加固定第二个应用时，已固定的第一个应用不得丢失，且保持按内存降序"
        )
    }

    func testRepartitionRestoresUnpinnedAppInMemorySortedOrder() {
        let chrome = makeApp(id: 1, name: "Chrome", terminable: true, bundleId: "com.google.Chrome", memory: 900)
        let safari = makeApp(id: 2, name: "Safari", terminable: true, bundleId: "com.apple.Safari", memory: 500)
        let mail = makeApp(id: 3, name: "Mail", terminable: true, bundleId: "com.apple.mail", memory: 200)
        let background = makeApp(
            id: AppGroup.backgroundGroupId,
            name: "Background",
            terminable: false,
            bundleId: nil,
            memory: 2_000
        )

        let initial = CleanupPinnedGroupPolicy.partition(
            [chrome, safari, mail, background],
            pinnedKeys: ["com.google.Chrome", "com.apple.Safari"]
        )
        let afterUnpin = CleanupPinnedGroupPolicy.repartition(
            top: initial.top,
            pinnedMembers: initial.pinnedMembers,
            pinnedKeys: ["com.apple.Safari"]
        )

        XCTAssertEqual(
            afterUnpin.top.map(\.id),
            [chrome.id, mail.id, AppGroup.backgroundGroupId],
            "移出固定分组的应用应立即按内存降序回到运行列表，后台进程仍在末尾"
        )
        XCTAssertEqual(afterUnpin.pinnedMembers.map(\.bundleIdentifier), ["com.apple.Safari"])
    }

    func testTotalMemoryBytesSumsPinnedMembers() {
        let a = makeApp(id: 1, name: "A", terminable: true, bundleId: "a", memory: 400)
        let b = makeApp(id: 2, name: "B", terminable: true, bundleId: "b", memory: 600)
        XCTAssertEqual(CleanupPinnedGroupPolicy.totalMemoryBytes(pinnedMembers: [a, b]), 1_000)
        XCTAssertEqual(CleanupPinnedGroupPolicy.totalMemoryBytes(pinnedMembers: []), 0)
    }

    private func makeApp(
        id: pid_t,
        name: String,
        terminable: Bool,
        bundleId: String?,
        memory: UInt64 = 1_024
    ) -> AppGroup {
        AppGroup(
            id: id,
            name: name,
            icon: icon,
            totalMemoryBytes: memory,
            processCount: 1,
            allPids: id > 0 ? [id] : [],
            terminablePids: terminable && id > 0 ? [id] : [],
            isTerminable: terminable,
            bundleIdentifier: bundleId,
            bundlePath: bundleId.map { "/Applications/\($0).app" },
            execPath: nil
        )
    }
}
