import AppKit
import XCTest
@testable import Light_Stats

final class SleepAssertionAndProcessIconTests: XCTestCase {

    func testActiveBlockersFiltersSystemNoiseAndCollapsesPerProcessAssertions() {
        let snapshot: [Int32: [[String: Any]]] = [
            59804: [
                [
                    "AssertType": "PreventUserIdleSystemSleep",
                    "Process Name": "Light Stats",
                    "AssertLevel": 255
                ],
                [
                    "AssertType": "PreventUserIdleDisplaySleep",
                    "Process Name": "Light Stats",
                    "AssertLevel": 255
                ]
            ],
            1420: [
                [
                    "AssertType": "NoDisplaySleepAssertion",
                    "Process Name": "IINA",
                    "AssertLevel": 255
                ]
            ],
            8821: [
                [
                    "AssertType": "PreventUserIdleSystemSleep",
                    "Process Name": "/usr/bin/caffeinate",
                    "AssertLevel": 255
                ]
            ],
            479: [
                [
                    "AssertType": "UserIsActive",
                    "Process Name": "WindowServer",
                    "AssertLevel": 255
                ],
                [
                    "AssertType": "NoDisplaySleepAssertion",
                    "Process Name": "WindowServer",
                    "AssertLevel": 255
                ]
            ],
            312: [
                [
                    "AssertType": "BackgroundTask",
                    "Process Name": "mds_stores",
                    "AssertLevel": 255
                ]
            ],
            421: [
                [
                    "AssertType": "PreventUserIdleSystemSleep",
                    "Process Name": "powerd",
                    "AssertLevel": 255
                ]
            ],
            9910: [
                [
                    "AssertType": "NoDisplaySleepAssertion",
                    "Process Name": "QuickTime Player",
                    "AssertLevel": 0
                ]
            ]
        ]

        let blockers = SleepAssertionPolicy.activeBlockers(from: snapshot)
        XCTAssertEqual(
            blockers,
            [
                SleepBlocker(pid: 1420, processName: "IINA", preventsDisplaySleep: true),
                SleepBlocker(pid: 59804, processName: "Light Stats", preventsDisplaySleep: true),
                SleepBlocker(pid: 8821, processName: "caffeinate", preventsDisplaySleep: false)
            ]
        )
    }

    func testActiveBlockersDeduplicatesRepeatedProcessNamesKeepingSmallestPositivePID() {
        let snapshot: [Int32: [[String: Any]]] = [
            910: [
                [
                    "AssertType": "NoDisplaySleepAssertion",
                    "Process Name": "Caffeinate",
                    "AssertLevel": 255
                ]
            ],
            450: [
                [
                    "AssertType": "NoIdleSleepAssertion",
                    "Process Name": "caffeinate",
                    "AssertLevel": 255
                ]
            ],
            -1: [
                [
                    "AssertType": "NoDisplaySleepAssertion",
                    "Process Name": "caffeinate",
                    "AssertLevel": 255
                ]
            ]
        ]

        let blockers = SleepAssertionPolicy.activeBlockers(from: snapshot)
        XCTAssertEqual(
            blockers,
            [SleepBlocker(pid: 450, processName: "caffeinate", preventsDisplaySleep: true)]
        )
    }

    func testSummaryTextFormatsZeroOneTwoAndOverflowBlockers() {
        let iina = SleepBlocker(pid: 10, processName: "IINA", preventsDisplaySleep: true)
        let caffeinate = SleepBlocker(pid: 20, processName: "caffeinate", preventsDisplaySleep: false)
        let claude = SleepBlocker(pid: 30, processName: "claude", preventsDisplaySleep: false)
        let backupd = SleepBlocker(pid: 40, processName: "backupd", preventsDisplaySleep: false)

        XCTAssertNil(SleepAssertionPolicy.summaryText(for: []))
        XCTAssertEqual(SleepAssertionPolicy.summaryText(for: [iina]), "IINA")
        XCTAssertEqual(SleepAssertionPolicy.summaryText(for: [iina, caffeinate]), "IINA, caffeinate")
        XCTAssertEqual(
            SleepAssertionPolicy.summaryText(for: [iina, caffeinate, claude, backupd], maxVisible: 2),
            "IINA, caffeinate +2"
        )
        XCTAssertEqual(
            SleepAssertionPolicy.summaryText(for: [iina, caffeinate, claude], maxVisible: 0),
            "IINA +2"
        )
    }

    func testOwnAppBundleWinsOverBrandAndResponsibleBundle() {
        let helperPath = "/Applications/Antigravity.app/Contents/Resources/bin/language_server"
        XCTAssertEqual(
            ProcessIconCatalog.token(
                executableName: "language_server",
                ownBundlePath: helperPath,
                responsibleBundlePath: "/Applications/Ghostty.app"
            ),
            .appBundle(path: "/Applications/Antigravity.app")
        )
        XCTAssertEqual(
            ProcessIconCatalog.token(
                executableName: helperPath,
                responsibleBundlePath: "/Applications/Ghostty.app"
            ),
            .appBundle(path: "/Applications/Antigravity.app")
        )
    }

    func testDeveloperCLIsAndSystemServicesBeatResponsibleTerminalApp() {
        let ghostty = "/Applications/Ghostty.app"
        let cases: [(String, ProcessIconToken)] = [
            ("claude", .assetLogo(name: "claudeLogo")),
            ("codex", .assetLogo(name: "codexLogo")),
            ("gork", .assetLogo(name: "grokLogo")),
            ("node", .monogram(text: "JS", palette: .node)),
            ("node22", .monogram(text: "JS", palette: .node)),
            ("python3.12", .monogram(text: "PY", palette: .python)),
            ("go", .monogram(text: "GO", palette: .golang)),
            ("swift-frontend", .systemSymbol(name: "swift")),
            ("cargo", .monogram(text: "RS", palette: .rust)),
            ("git", .monogram(text: "GT", palette: .git)),
            ("docker", .monogram(text: "DK", palette: .docker)),
            ("mihomo", .systemSymbol(name: "network")),
            ("WindowServer", .systemSymbol(name: "macwindow")),
            ("kernel_task", .systemSymbol(name: "cpu"))
        ]

        for (executable, expected) in cases {
            XCTAssertEqual(
                ProcessIconCatalog.token(
                    executableName: executable,
                    ownBundlePath: nil,
                    responsibleBundlePath: ghostty
                ),
                expected,
                "Expected \(executable) to resolve to \(expected) instead of responsible terminal bundle"
            )
        }
    }

    func testUnknownUnbundledHelperFallsBackToResponsibleBundleThenGearshape() {
        XCTAssertEqual(
            ProcessIconCatalog.token(
                executableName: "some-custom-daemon",
                ownBundlePath: nil,
                responsibleBundlePath: "/Applications/ClashBar.app"
            ),
            .appBundle(path: "/Applications/ClashBar.app")
        )
        XCTAssertEqual(
            ProcessIconCatalog.token(
                executableName: "some-custom-daemon",
                ownBundlePath: nil,
                responsibleBundlePath: nil
            ),
            .systemSymbol(name: "gearshape")
        )
    }

    func testParseProcessOutputParsesFourColumnLinesAndCallsResolverOnlyForKeptRows() {
        let output = """
          PID  %CPU %MEM COMM
        84746   9.5  0.7 ego Helper (Aperitif Renderer)
        42110   4.2  1.3 claude
        51200   1.8  0.5 python3.12
        60300   0.4  0.2 node
        70400   0.0  0.1 idle_worker
        """

        var resolvedCalls: [(Int32, String)] = []
        let rows = ProcessStats.parseProcessOutput(output, maxCount: 3) { pid, name in
            resolvedCalls.append((pid, name))
            let icon = ProcessIconCatalog.token(executableName: name)
            return (displayName: name, icon: icon)
        }

        XCTAssertEqual(rows.count, 3)
        XCTAssertEqual(resolvedCalls.count, 3, "Resolver must only run for kept rows up to maxCount")
        XCTAssertEqual(rows[0].pid, 84746)
        XCTAssertEqual(rows[0].name, "ego Helper (Aperitif Renderer)")
        XCTAssertEqual(rows[0].cpuPercent, 9.5, accuracy: 0.001)
        XCTAssertEqual(rows[0].memPercent, 0.7, accuracy: 0.001)

        XCTAssertEqual(rows[1].pid, 42110)
        XCTAssertEqual(rows[1].name, "claude")
        XCTAssertEqual(rows[1].icon, .assetLogo(name: "claudeLogo"))

        XCTAssertEqual(rows[2].pid, 51200)
        XCTAssertEqual(rows[2].name, "python3.12")
        XCTAssertEqual(rows[2].icon, .monogram(text: "PY", palette: .python))
    }

    func testParseProcessOutputSkipsLowCPUBeforeInvokingResolverAndSupportsLegacyThreeColumns() {
        let output = """
          PID  %CPU %MEM COMM
        10200   0.0  0.4 sleep_daemon
          3.4  1.1 codex
        """

        var resolvedPIDs: [Int32] = []
        let rows = ProcessStats.parseProcessOutput(output, maxCount: 5) { pid, name in
            resolvedPIDs.append(pid)
            return (displayName: name, icon: ProcessIconCatalog.token(executableName: name))
        }

        XCTAssertEqual(resolvedPIDs, [0])
        XCTAssertEqual(rows.count, 1)
        XCTAssertNil(rows[0].pid)
        XCTAssertEqual(rows[0].name, "codex")
        XCTAssertEqual(rows[0].icon, .assetLogo(name: "codexLogo"))
    }

    func testChildProcessEntriesAndBackgroundSectionsPopulateProcessIconTokens() {
        let claudeWorker = TopProcessInfo(
            pid: 501,
            parentPid: 1,
            command: "/Users/actor/.local/bin/claude",
            memoryBytes: 128 * 1024 * 1024,
            identity: ProcessIdentity(pid: 501, startSeconds: 1, startMicroseconds: 0),
            bundleInfo: ProcessBundleInfo(execPath: "/Users/actor/.local/bin/claude", bundlePath: nil, bundleId: nil),
            responsiblePid: 501
        )
        let entries = ChildProcessDisplayPolicy.entries(for: [claudeWorker])
        XCTAssertEqual(entries.first?.icon, .assetLogo(name: "claudeLogo"))

        var accumulator = BackgroundProcessAccumulator(defaultIcon: NSImage())
        let helper = TopProcessInfo(
            pid: 601,
            parentPid: 1,
            command: "/Library/PrivilegedHelperTools/com.clashbar.helper",
            memoryBytes: 32 * 1024 * 1024,
            identity: ProcessIdentity(pid: 601, startSeconds: 1, startMicroseconds: 0),
            bundleInfo: ProcessBundleInfo(execPath: "/Library/PrivilegedHelperTools/com.clashbar.helper", bundlePath: nil, bundleId: nil),
            responsiblePid: 601
        )
        let mihomo = TopProcessInfo(
            pid: 602,
            parentPid: 1,
            command: "/opt/homebrew/bin/mihomo",
            memoryBytes: 16 * 1024 * 1024,
            identity: ProcessIdentity(pid: 602, startSeconds: 1, startMicroseconds: 0),
            bundleInfo: ProcessBundleInfo(execPath: "/opt/homebrew/bin/mihomo", bundlePath: nil, bundleId: nil),
            responsiblePid: 602
        )
        accumulator.add(
            helper,
            owner: BackgroundOwnerPolicy.Owner(
                key: "com.clashbar.app",
                name: "ClashBar",
                bundlePath: "/Applications/ClashBar.app"
            )
        )
        accumulator.add(
            mihomo,
            owner: BackgroundOwnerPolicy.Owner(
                key: "launchd:homebrew.mxcl.mihomo",
                name: "mihomo"
            )
        )

        let sections = accumulator.makeAppGroup()?.ownerSections ?? []
        XCTAssertEqual(sections.count, 2)
        XCTAssertEqual(sections[0].icon, .appBundle(path: "/Applications/ClashBar.app"))
        XCTAssertEqual(sections[1].icon, .systemSymbol(name: "network"))
    }
}
