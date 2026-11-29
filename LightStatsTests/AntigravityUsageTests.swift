//
//  AntigravityUsageTests.swift
//  Light Stats Tests
//
//  Locks the two seams that carry a product rule: where `agy` keeps its OAuth
//  grant (the Keychain envelope, and the file it falls back to), and the quota
//  summary collapsing its two model groups into the panel's 5h / 7d rows.
//  Fixtures are real (sanitized) responses.
//

import XCTest
@testable import Light_Stats

@MainActor
final class AntigravityUsageTests: XCTestCase {

    private func fixture(_ name: String) throws -> Data {
        let url = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .appendingPathComponent("Fixtures")
            .appendingPathComponent(name)
        return try Data(contentsOf: url)
    }

    private func assertDecodingError(_ expression: @autoclosure () throws -> Any, _ message: String) {
        XCTAssertThrowsError(try expression(), message) { error in
            XCTAssertEqual(error as? AIUsageError, .decoding, "expected .decoding, got \(error)")
        }
    }

    /// Wraps a grant the way go-keyring does, with the trailing newline the
    /// `security` CLI prints.
    private func keyringBlob(_ grant: [String: Any]) throws -> Data {
        let json = try JSONSerialization.data(withJSONObject: grant)
        return Data(("go-keyring-base64:" + json.base64EncodedString() + "\n").utf8)
    }

    // MARK: - Credential

    func testDecodeCredentialReadsKeyringWrappedGrant() throws {
        let blob = try keyringBlob([
            "token": [
                "access_token": "ya29.test-access",
                "token_type": "Bearer",
                "refresh_token": "1//test-refresh",
                "expiry": "2026-10-11T15:30:06.635594+08:00"
            ],
            "auth_method": "consumer"
        ])

        let credential = try XCTUnwrap(AntigravityUsageService.decodeCredential(blob))
        XCTAssertEqual(credential.accessToken, "ya29.test-access")
        XCTAssertEqual(credential.refreshToken, "1//test-refresh")
        XCTAssertEqual(
            credential.expiry?.timeIntervalSince1970 ?? -1,
            1_791_703_806.635594,
            accuracy: 0.001,
            "the keychain expiry carries fractional seconds and a UTC offset"
        )
    }

    func testDecodeCredentialRejectsForeignAndIncompleteBlobs() throws {
        XCTAssertNil(
            AntigravityUsageService.decodeCredential(Data(#"{"access_token":"x"}"#.utf8)),
            "a JSON value without the grant's token object is not an Antigravity credential"
        )
        XCTAssertNil(
            AntigravityUsageService.decodeCredential(Data("go-keyring-base64:not-base64!".utf8)),
            "an envelope that does not decode is refused rather than guessed at"
        )

        let withoutAccessToken = try keyringBlob(["token": ["refresh_token": "1//test-refresh"]])
        XCTAssertNil(
            AntigravityUsageService.decodeCredential(withoutAccessToken),
            "a grant with no access token cannot be polled"
        )
    }

    /// `agy`'s second store is the same grant as plain JSON — no envelope, extra
    /// keys, and whatever trailing newline the write left behind.
    func testDecodeCredentialReadsTheFileFallbackGrant() throws {
        let file = Data("""
        {
          "token": {
            "access_token": "ya29.file-access",
            "token_type": "Bearer",
            "refresh_token": "1//file-refresh",
            "expiry": "2026-11-30T01:40:59.670832+08:00",
            "expires_in": 3599
          },
          "auth_method": "consumer",
          "id_token_email": "user@example.com"
        }

        """.utf8)

        let credential = try XCTUnwrap(AntigravityUsageService.decodeCredential(file))
        XCTAssertEqual(credential.accessToken, "ya29.file-access")
        XCTAssertEqual(credential.refreshToken, "1//file-refresh")
        XCTAssertEqual(
            credential.expiry?.timeIntervalSince1970 ?? -1,
            1_795_974_059.670832,
            accuracy: 0.001,
            "the file keeps a fractional-second expiry in local offset"
        )
    }

    func testFileCredentialReadsTheFileAgyFallsBackTo() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("lightstats-agy-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        let url = directory.appendingPathComponent("antigravity-oauth-token")
        try Data(#"{"token":{"access_token":"ya29.on-disk"}}"#.utf8).write(to: url)

        XCTAssertEqual(AntigravityUsageService.fileCredential(at: url)?.accessToken, "ya29.on-disk")
        XCTAssertNil(
            AntigravityUsageService.fileCredential(at: directory.appendingPathComponent("absent")),
            "a missing file leaves the Keychain reading in charge"
        )
    }

    func testTokenFileIsThePathAgyWrites() {
        let expected = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".gemini/antigravity-cli/antigravity-oauth-token")
        XCTAssertEqual(AntigravityUsageService.tokenFileURL.path, expected.path)
    }

    /// Two stores of one grant — the Keychain item and the file fallback. The
    /// reading with the later expiry is the one `agy` refreshed last, so that is
    /// the one polled; a store that names no expiry cannot win that comparison.
    func testFreshestTakesTheLaterExpiry() {
        let now = Date()
        let stale = AntigravityUsageService.Credential(
            accessToken: "stale",
            refreshToken: "r",
            expiry: now.addingTimeInterval(-3_600)
        )
        let fresh = AntigravityUsageService.Credential(
            accessToken: "fresh",
            refreshToken: "r",
            expiry: now
        )
        let undated = AntigravityUsageService.Credential(
            accessToken: "undated",
            refreshToken: "r",
            expiry: nil
        )

        XCTAssertEqual(AntigravityUsageService.freshest([stale, fresh])?.accessToken, "fresh")
        XCTAssertEqual(AntigravityUsageService.freshest([fresh, stale])?.accessToken, "fresh")
        XCTAssertEqual(
            AntigravityUsageService.freshest([undated, stale])?.accessToken,
            "stale",
            "a known expiry beats an unknown one"
        )
        XCTAssertEqual(AntigravityUsageService.freshest([nil, fresh])?.accessToken, "fresh")
        XCTAssertNil(AntigravityUsageService.freshest([nil, nil]))
    }

    func testDecodeCredentialDropsAnEmptyRefreshToken() throws {
        let blob = try keyringBlob(["token": ["access_token": "ya29.test-access", "refresh_token": ""]])
        let credential = try XCTUnwrap(AntigravityUsageService.decodeCredential(blob))
        XCTAssertNil(credential.refreshToken, "an empty refresh token is absence, not a value")
        XCTAssertNil(credential.expiry, "an absent expiry stays unknown")
    }

    // MARK: - Quota summary

    func testSummaryReportsEveryWindowOfEveryPool() throws {
        let snapshot = try AntigravityUsageService.parseQuotaSummary(fixture("antigravity_quota_summary.json"))

        XCTAssertEqual(snapshot.provider, .antigravity)
        XCTAssertEqual(
            snapshot.windows.map(\.label),
            ["5h", "7d", "5h", "7d"],
            "every window that exists is a row, not one collapsed row per pool"
        )
        XCTAssertEqual(
            snapshot.windows.map { $0.pool ?? "" },
            ["aiUsage.pool.gemini", "aiUsage.pool.gemini", "aiUsage.pool.other", "aiUsage.pool.other"]
        )
        // Gemini: 0.9270784 left on 5h, 0.9878464 left on weekly.
        XCTAssertEqual(snapshot.windows[0].usedPercent ?? -1, 7.292, accuracy: 0.001)
        XCTAssertEqual(snapshot.windows[1].usedPercent ?? -1, 1.215, accuracy: 0.001)
        // Claude/GPT: both buckets full.
        XCTAssertEqual(snapshot.windows[2].usedPercent ?? -1, 0, accuracy: 0.001)
        XCTAssertEqual(snapshot.windows[3].usedPercent ?? -1, 0, accuracy: 0.001)
        XCTAssertEqual(
            snapshot.windows[0].resetsAt,
            ISO8601DateFormatter().date(from: "2026-10-11T11:30:25Z"),
            "each row keeps its own bucket's reset"
        )
        XCTAssertEqual(
            snapshot.windows[1].resetsAt,
            ISO8601DateFormatter().date(from: "2026-10-18T06:30:25Z")
        )
    }

    /// The two pools are independent allowances, and each pool meters both of its
    /// windows separately. A row is identified by pool plus window.
    func testSummaryKeepsPoolsAndWindowsApart() throws {
        let payload = """
        {
          "groups": [
            {
              "displayName": "Gemini Models",
              "buckets": [
                {"bucketId": "gemini-5h", "window": "5h", "remainingFraction": 0.9,
                 "resetTime": "2026-10-11T11:30:25Z"},
                {"bucketId": "gemini-weekly", "window": "weekly", "remainingFraction": 0.7,
                 "resetTime": "2026-10-18T06:30:25Z"}
              ]
            },
            {
              "displayName": "Claude and GPT models",
              "buckets": [
                {"bucketId": "3p-5h", "window": "5h", "remainingFraction": 0.4,
                 "resetTime": "2026-10-11T11:50:39Z"}
              ]
            }
          ]
        }
        """

        let snapshot = try AntigravityUsageService.parseQuotaSummary(Data(payload.utf8))

        XCTAssertEqual(snapshot.windows.map(\.pool), [
            "aiUsage.pool.gemini", "aiUsage.pool.gemini", "aiUsage.pool.other"
        ])
        XCTAssertEqual(snapshot.windows.map(\.label), ["5h", "7d", "5h"])
        XCTAssertEqual(snapshot.windows[0].usedPercent ?? -1, 10.0, accuracy: 0.001)
        XCTAssertEqual(snapshot.windows[1].usedPercent ?? -1, 30.0, accuracy: 0.001)
        XCTAssertEqual(snapshot.windows[2].usedPercent ?? -1, 60.0, accuracy: 0.001)
        XCTAssertEqual(
            snapshot.windows[2].resetsAt,
            ISO8601DateFormatter().date(from: "2026-10-11T11:50:39Z")
        )
    }

    func testSummaryValueDrivesTheCollapsedHeader() throws {
        let snapshot = try AntigravityUsageService.parseQuotaSummary(fixture("antigravity_quota_summary.json"))
        XCTAssertEqual(
            AIUsageWindowPicker.nearestReset(in: snapshot.windows)?.label,
            "5h",
            "the header leads with the window that resets soonest"
        )
    }

    // MARK: - Per-model quota

    func testQuotaParsesPerModelBucketsIntoTheShortWindowOfEachPool() throws {
        let payload = """
        {
          "buckets": [
            {"modelId": "gemini-2.5-flash", "remainingFraction": 0.87, "resetTime": "2026-10-28T12:56:11Z"},
            {"modelId": "gemini-3-flash", "remainingFraction": 0.90, "resetTime": "2026-10-28T12:56:11Z"},
            {"modelId": "claude-sonnet-4-6", "remainingFraction": 1, "resetTime": "2026-10-28T14:05:00Z"}
          ]
        }
        """

        let windows = try AntigravityUsageService.parseQuota(Data(payload.utf8))

        XCTAssertEqual(windows.map(\.pool), ["aiUsage.pool.gemini", "aiUsage.pool.other"])
        XCTAssertEqual(
            windows.map(\.label),
            ["5h", "5h"],
            "this endpoint names no window; its buckets carry the short reset, so they are the 5h row"
        )
        XCTAssertEqual(windows[0].usedPercent ?? -1, 13.0, accuracy: 0.001)
        XCTAssertEqual(windows[1].usedPercent ?? -1, 0, accuracy: 0.001)
        XCTAssertEqual(
            windows[0].resetsAt,
            ISO8601DateFormatter().date(from: "2026-10-28T12:56:11Z"),
            "the gemini pool reports its most-consumed bucket (0.87), not 0.90"
        )
    }

    func testQuotaSkipsNonModelAndResetlessBuckets() throws {
        let payload = """
        {
          "buckets": [
            {"modelId": "gemini-2.5-flash", "remainingFraction": 0.5, "resetTime": "2026-10-28T12:56:11Z"},
            {"modelId": "chat_20706", "remainingFraction": 0.1, "resetTime": "2026-10-28T12:00:00Z"},
            {"modelId": "tab_flash_lite_preview", "remainingFraction": 0.1, "resetTime": "2026-10-28T12:00:00Z"},
            {"modelId": "gemini-3-flash", "remainingFraction": 0.2}
          ]
        }
        """

        let windows = try AntigravityUsageService.parseQuota(Data(payload.utf8))

        XCTAssertEqual(windows.count, 1)
        XCTAssertEqual(windows[0].pool, "aiUsage.pool.gemini")
        XCTAssertEqual(windows[0].usedPercent ?? -1, 50.0, accuracy: 0.001)
    }

    /// The two bodies overlap only on the short window. The merged panel keeps
    /// every window of every pool, ordered, with the overlap reported once.
    func testMergeKeepsEveryWindowAndDeduplicatesTheOverlap() throws {
        let summary = [
            UsageWindow(label: "5h", pool: "aiUsage.pool.other", usedPercent: 0, resetsAt: nil),
            UsageWindow(label: "7d", pool: "aiUsage.pool.other", usedPercent: 49.8, resetsAt: nil)
        ]
        let perModel = [
            UsageWindow(label: "5h", pool: "aiUsage.pool.gemini", usedPercent: 12.6, resetsAt: nil),
            UsageWindow(label: "5h", pool: "aiUsage.pool.other", usedPercent: 0, resetsAt: nil)
        ]

        let merged = AntigravityUsageService.merge(summary, perModel)

        XCTAssertEqual(merged.map(\.pool), [
            "aiUsage.pool.gemini", "aiUsage.pool.other", "aiUsage.pool.other"
        ])
        XCTAssertEqual(merged.map(\.label), ["5h", "5h", "7d"])
        XCTAssertEqual(merged[0].usedPercent ?? -1, 12.6, accuracy: 0.001)
        XCTAssertEqual(merged[1].usedPercent ?? -1, 0, accuracy: 0.001)
        XCTAssertEqual(merged[2].usedPercent ?? -1, 49.8, accuracy: 0.001)
    }

    /// A pool that reports two windows of the same kind — it should not happen —
    /// resolves to the more consumed reading rather than to whichever arrived last.
    func testMergeTakesTheMoreConsumedReadingOfARepeatedWindow() {
        let summary = [UsageWindow(label: "5h", pool: "aiUsage.pool.gemini", usedPercent: 10, resetsAt: nil)]
        let perModel = [UsageWindow(label: "5h", pool: "aiUsage.pool.gemini", usedPercent: 40, resetsAt: nil)]

        let merged = AntigravityUsageService.merge(summary, perModel)

        XCTAssertEqual(merged.count, 1)
        XCTAssertEqual(merged[0].usedPercent ?? -1, 40, accuracy: 0.001)
    }

    // MARK: - CLI quota table

    /// The panel `agy` paints is the only place the Gemini weekly window appears.
    /// Real captured output, one row per pool per window.
    func testUsageTableParsesEveryPoolAndWindow() throws {
        let table = """
        Gemini Models\tWeekly Limit Remaining\t94%\t2026-11-02T14:20:34Z
        Gemini Models\tFive Hour Limit Remaining\t85%\t2026-10-28T12:56:11Z
        Claude and GPT models\tWeekly Limit Remaining\t50%\t2026-11-02T15:42:57Z
        Claude and GPT models\tFive Hour Limit Remaining\t100%\t2026-10-28T15:18:12Z
        """

        let rows = AntigravityUsageService.parseUsageTable(table)

        XCTAssertEqual(rows.map(\.pool), [
            "aiUsage.pool.gemini", "aiUsage.pool.gemini", "aiUsage.pool.other", "aiUsage.pool.other"
        ])
        XCTAssertEqual(rows.map(\.label), ["5h", "7d", "5h", "7d"])
        // The CLI prints the remaining share; the panel stores what was used.
        XCTAssertEqual(rows[0].usedPercent ?? -1, 15.0, accuracy: 0.001)
        XCTAssertEqual(rows[1].usedPercent ?? -1, 6.0, accuracy: 0.001)
        XCTAssertEqual(rows[2].usedPercent ?? -1, 0.0, accuracy: 0.001)
        XCTAssertEqual(rows[3].usedPercent ?? -1, 50.0, accuracy: 0.001)
        XCTAssertEqual(
            rows[1].resetsAt,
            ISO8601DateFormatter().date(from: "2026-11-02T14:20:34Z"),
            "the weekly row keeps its own reset"
        )
    }

    /// The TUI pads columns with spaces when it is not emitting tabs.
    func testUsageTableParsesSpaceAlignedColumns() {
        let table = "Gemini Models    Weekly Limit Remaining    94%    2026-11-02T14:20:34Z"

        let rows = AntigravityUsageService.parseUsageTable(table)

        XCTAssertEqual(rows.count, 1)
        XCTAssertEqual(rows[0].label, "7d")
        XCTAssertEqual(rows[0].pool, "aiUsage.pool.gemini")
        XCTAssertEqual(rows[0].usedPercent ?? -1, 6.0, accuracy: 0.001)
    }

    /// Borders, headings and prose are not rows.
    func testUsageTableIgnoresEverythingThatIsNotAQuotaRow() {
        let table = """
        Model Quotas
        ────────────────────────────────
        Gemini 3.8 Flash (High)
        Esc to close
        """

        XCTAssertTrue(AntigravityUsageService.parseUsageTable(table).isEmpty)
    }

    /// A terminal render writes the reset in local time with no seconds, which is
    /// what the PTY capture actually receives.
    func testUsageTableReadsALocalResetStamp() throws {
        let table = "Gemini Models    Weekly Limit Remaining    94%    2026-11-02 22:20 CST"

        let rows = AntigravityUsageService.parseUsageTable(table)

        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = .current
        formatter.dateFormat = "yyyy-MM-dd HH:mm"
        let expected = try XCTUnwrap(formatter.date(from: "2026-11-02 22:20"))
        XCTAssertEqual(rows[0].resetsAt, expected, "the local stamp resolves in this machine's zone")
    }

    func testUsageTableWithoutAResetTimeStillReportsTheWindow() {
        let rows = AntigravityUsageService.parseUsageTable("Gemini Models\tWeekly Limit Remaining\t40%")
        XCTAssertEqual(rows.count, 1)
        XCTAssertNil(rows[0].resetsAt)
        XCTAssertEqual(rows[0].usedPercent ?? -1, 60.0, accuracy: 0.001)
    }

    func testMergeKeepsSummaryWhenPerModelIsEmpty() {
        let summary = [
            UsageWindow(label: "5h", pool: "aiUsage.pool.other", usedPercent: 7.3, resetsAt: nil)
        ]
        XCTAssertEqual(
            AntigravityUsageService.merge(summary, []).map(\.pool),
            ["aiUsage.pool.other"]
        )
    }

    // MARK: - Rejections

    func testSummaryWithoutUsableBucketsThrowsDecoding() throws {
        assertDecodingError(
            try AntigravityUsageService.parseQuotaSummary(fixture("antigravity_quota_empty.json")),
            "an empty group list leaves nothing to report"
        )
        assertDecodingError(
            try AntigravityUsageService.parseQuotaSummary(fixture("antigravity_quota_malformed.json")),
            "a malformed body should throw .decoding"
        )
    }

    func testSummarySkipsUnknownWindowKindsAndEmptyBuckets() throws {
        let payload = """
        {
          "groups": [
            {
              "buckets": [
                {"bucketId": "gemini-daily", "window": "daily", "remainingFraction": 0.5},
                {"bucketId": "gemini-weekly", "window": "weekly"}
              ]
            }
          ]
        }
        """

        assertDecodingError(
            try AntigravityUsageService.parseQuotaSummary(Data(payload.utf8)),
            "a window the panel has no row for is skipped rather than guessed at"
        )
    }
}
