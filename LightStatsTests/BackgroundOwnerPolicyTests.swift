import XCTest
@testable import Light_Stats

final class BackgroundOwnerPolicyTests: XCTestCase {

    private func process(
        pid: pid_t = 100,
        command: String,
        bundlePath: String? = nil,
        bundleId: String? = nil
    ) -> TopProcessInfo {
        TopProcessInfo(
            pid: pid,
            parentPid: 1,
            command: command,
            memoryBytes: 64,
            identity: ProcessIdentity(pid: pid, startSeconds: 1, startMicroseconds: 0),
            bundleInfo: ProcessBundleInfo(execPath: command, bundlePath: bundlePath, bundleId: bundleId),
            responsiblePid: -1
        )
    }

    // MARK: - Candidate identifiers

    func testJobRoleSuffixIsRemovedSoTheProductIdentifierRemains() {
        XCTAssertEqual(
            BackgroundOwnerPolicy.strippingJobSuffixes("com.netease.uuremote.daemon"),
            ["com.netease.uuremote.daemon", "com.netease.uuremote"],
            "A privileged helper's label names its role; the product is the label without that role"
        )
        XCTAssertEqual(
            BackgroundOwnerPolicy.strippingJobSuffixes("cain.com.chargelimiter.daemon"),
            ["cain.com.chargelimiter.daemon", "cain.com.chargelimiter"]
        )
    }

    func testAProductIdentifierIsNotShortenedFurther() {
        XCTAssertEqual(
            BackgroundOwnerPolicy.strippingJobSuffixes("com.netease.uuremote"),
            ["com.netease.uuremote"],
            "Stripping must stop at the first component that is not a job role, or a vendor prefix could name the wrong application"
        )
    }

    func testRepeatedJobRolesAreEachRemoved() {
        XCTAssertEqual(
            BackgroundOwnerPolicy.strippingJobSuffixes("io.tailscale.ipn.macsys.network-extension"),
            ["io.tailscale.ipn.macsys.network-extension", "io.tailscale.ipn.macsys"]
        )
    }

    func testTheProcessesOwnBundleIsOfferedBeforeItsJobLabel() {
        let row = process(
            command: "/Applications/UURemote.app/Contents/MacOS/UURemoteDaemon",
            bundlePath: "/Applications/UURemote.app",
            bundleId: "com.netease.uuremote"
        )
        XCTAssertEqual(
            BackgroundOwnerPolicy.candidateIdentifiers(for: row, launchdLabel: "com.netease.uuremote.daemon"),
            ["com.netease.uuremote", "com.netease.uuremote.daemon"],
            "A process inside an application bundle already names its product, so the job label is the fallback"
        )
    }

    func testIdentifiersAreNotRepeatedWhenBothSourcesAgree() {
        let row = process(
            command: "/Applications/AltTab.app/Contents/MacOS/AltTab",
            bundlePath: "/Applications/AltTab.app",
            bundleId: "com.lwouis.alt-tab-macos"
        )
        XCTAssertEqual(
            BackgroundOwnerPolicy.candidateIdentifiers(for: row, launchdLabel: "com.lwouis.alt-tab-macos"),
            ["com.lwouis.alt-tab-macos"]
        )
    }

    // MARK: - Owner resolution

    func testFirstResolvingIdentifierWins() {
        let row = process(
            command: "/Library/PrivilegedHelperTools/com.silora.mobileclient.mac.helper/silora-helper"
        )
        var asked: [String] = []
        let owner = BackgroundOwnerPolicy.owner(for: row, launchdLabel: "com.silora.mobileclient.mac.helper") { id in
            asked.append(id)
            return id == "com.silora.mobileclient.mac"
                ? BackgroundOwnerPolicy.Owner(key: id, name: "Silora 希环")
                : nil
        }
        XCTAssertEqual(owner?.name, "Silora 希环")
        XCTAssertEqual(
            asked,
            ["com.silora.mobileclient.mac.helper", "com.silora.mobileclient.mac"],
            "The identifier is tried as it stands before the job role is removed"
        )
    }

    func testUnresolvedIdentifiersLeaveTheProcessUnowned() {
        let row = process(command: "/Users/actor/.bun/bin/bun")
        XCTAssertNil(
            BackgroundOwnerPolicy.owner(for: row, launchdLabel: nil) { _ in nil },
            "A plain binary belongs to no installed application, and guessing one would name the wrong product"
        )
    }

    func testAJobLabelAloneIsEnoughWhenTheBinarySitsOutsideEveryBundle() {
        let row = process(command: "/Library/Application Support/ChargeLimiter/chargelimiterd")
        let owner = BackgroundOwnerPolicy.owner(for: row, launchdLabel: "cain.com.chargelimiter.daemon") { id in
            id == "cain.com.chargelimiter" ? BackgroundOwnerPolicy.Owner(key: id, name: "Charge Limiter") : nil
        }
        XCTAssertEqual(owner?.name, "Charge Limiter")
    }

    func testLaunchdServiceOwnerDerivesReadableNameForNonBundledJobs() {
        XCTAssertEqual(
            BackgroundOwnerPolicy.launchdServiceOwner(forLabel: "com.tmex.tmex"),
            BackgroundOwnerPolicy.Owner(key: "launchd:com.tmex.tmex", name: "tmex")
        )
        XCTAssertEqual(
            BackgroundOwnerPolicy.launchdServiceOwner(forLabel: "com.example.sync.daemon"),
            BackgroundOwnerPolicy.Owner(key: "launchd:com.example.sync", name: "sync")
        )
        XCTAssertNil(BackgroundOwnerPolicy.launchdServiceOwner(forLabel: nil))
        XCTAssertNil(BackgroundOwnerPolicy.launchdServiceOwner(forLabel: "com.example.mac"))
    }

    func testResolveOwnersInheritsFromResponsibleAndParentBackgroundProcesses() {
        let bun = TopProcessInfo(
            pid: 100, parentPid: 1, command: "/Users/actor/.bun/bin/bun", memoryBytes: 60,
            identity: ProcessIdentity(pid: 100, startSeconds: 1, startMicroseconds: 0),
            bundleInfo: ProcessBundleInfo(execPath: "/Users/actor/.bun/bin/bun", bundlePath: nil, bundleId: nil),
            responsiblePid: 100
        )
        let tmuxByResp = TopProcessInfo(
            pid: 101, parentPid: 1, command: "/opt/homebrew/bin/tmux", memoryBytes: 2,
            identity: ProcessIdentity(pid: 101, startSeconds: 1, startMicroseconds: 0),
            bundleInfo: ProcessBundleInfo(execPath: "/opt/homebrew/bin/tmux", bundlePath: nil, bundleId: nil),
            responsiblePid: 100
        )
        let grandchildByParent = TopProcessInfo(
            pid: 102, parentPid: 101, command: "/opt/homebrew/bin/worker", memoryBytes: 1,
            identity: ProcessIdentity(pid: 102, startSeconds: 1, startMicroseconds: 0),
            bundleInfo: ProcessBundleInfo(execPath: "/opt/homebrew/bin/worker", bundlePath: nil, bundleId: nil),
            responsiblePid: -1
        )
        let orphan = process(pid: 200, command: "/opt/homebrew/bin/standalone")

        let tmexOwner = BackgroundOwnerPolicy.Owner(key: "launchd:com.tmex.tmex", name: "tmex")
        let resolved = BackgroundOwnerPolicy.resolveOwners(
            for: [bun, tmuxByResp, grandchildByParent, orphan],
            parentByPid: [100: 1, 101: 100, 102: 101, 200: 1]
        ) { proc in
            proc.pid == 100 ? tmexOwner : nil
        }

        XCTAssertEqual(resolved[100], tmexOwner)
        XCTAssertEqual(resolved[101], tmexOwner)
        XCTAssertEqual(resolved[102], tmexOwner)
        XCTAssertNil(resolved[200])
    }

    func testResolveOwnersLinksDetachedTmuxServerBySharedSessionName() {
        let bun = TopProcessInfo(
            pid: 100, parentPid: 1, command: "/Users/actor/.bun/bin/bun", memoryBytes: 60,
            identity: ProcessIdentity(pid: 100, startSeconds: 1, startMicroseconds: 0),
            bundleInfo: ProcessBundleInfo(execPath: "/Users/actor/.bun/bin/bun", bundlePath: nil, bundleId: nil),
            responsiblePid: 100,
            arguments: ["/Users/actor/Library/Application Support/tmex/runtime/server.js"]
        )
        let tmuxClient = TopProcessInfo(
            pid: 101, parentPid: 100, command: "/opt/homebrew/bin/tmux", memoryBytes: 2,
            identity: ProcessIdentity(pid: 101, startSeconds: 1, startMicroseconds: 0),
            bundleInfo: ProcessBundleInfo(execPath: "/opt/homebrew/bin/tmux", bundlePath: nil, bundleId: nil),
            responsiblePid: 100,
            arguments: ["-C", "attach-session", "-t", "tmex"]
        )
        let detachedServer = TopProcessInfo(
            pid: 102, parentPid: 1, command: "/opt/homebrew/bin/tmux", memoryBytes: 4,
            identity: ProcessIdentity(pid: 102, startSeconds: 1, startMicroseconds: 0),
            bundleInfo: ProcessBundleInfo(execPath: "/opt/homebrew/bin/tmux", bundlePath: nil, bundleId: nil),
            responsiblePid: 102,
            arguments: ["new-session", "-d", "-s", "tmex"]
        )
        let unrelatedServer = TopProcessInfo(
            pid: 103, parentPid: 1, command: "/opt/homebrew/bin/tmux", memoryBytes: 4,
            identity: ProcessIdentity(pid: 103, startSeconds: 1, startMicroseconds: 0),
            bundleInfo: ProcessBundleInfo(execPath: "/opt/homebrew/bin/tmux", bundlePath: nil, bundleId: nil),
            responsiblePid: 103,
            arguments: ["new-session", "-d", "-s", "work"]
        )

        let tmexOwner = BackgroundOwnerPolicy.Owner(key: "launchd:com.tmex.tmex", name: "tmex")
        let resolved = BackgroundOwnerPolicy.resolveOwners(
            for: [bun, tmuxClient, detachedServer, unrelatedServer],
            parentByPid: [100: 1, 101: 100, 102: 1, 103: 1]
        ) { proc in
            proc.pid == 100 ? tmexOwner : nil
        }

        XCTAssertEqual(resolved[102], tmexOwner, "共享同一 tmux session 的守护服务端应归入同一属主")
        XCTAssertNil(resolved[103], "不同 session 的独立 tmux 仍保持无归属")
    }
}
