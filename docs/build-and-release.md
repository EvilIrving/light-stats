# Build, Signing, Release Pipeline & Test Suite Reference

Complete reference for local Developer ID builds, versioning, CI/CD release workflows, Apple notarization, Cloudflare R2 distribution, self-update verification, and unit-test coverage.

---

## 1. Local Build, Install & Quality Commands

```bash
# Full local quality gate (matches CI quality.yml):
# 1) swiftlint lint --strict  2) ./script/validate_localization.sh  3) ./script/test.sh
./script/check.sh
./script/check.sh --lint-only   # Skip XCTest; run SwiftLint + 4-language localization check only

# Unit tests ONLY via test.sh (NEVER run bare `xcodebuild test`!):
./script/test.sh
./script/test.sh -only-testing:LightStatsTests/HealthScoreServiceTests

# Isolated side-by-side dev build (cain.com.light-stats.dev → /Applications/Light Stats Dev.app):
# Uses persistent local signing cert in ~/.config/light-stats-dev/ so TCC permissions never collide
# with production /Applications/Light Stats.app and survive across rebuilds without Apple certs.
./script/dev-run.sh
./script/dev-run.sh --release

# Local production-equivalent run (requires Developer ID cert → /Applications/Light Stats.app → open):
./script/local-run.sh

# Build Release DMG locally (builds, signs if Developer ID present, packages DMG; notarizes if APPLE_API_* set):
./script/build.sh

# Memory & idle CPU footprint verification against /Applications/Light Stats.app:
python3 ./script/verify-footprint.py
```

### Critical Local Build Invariants
1. **Never run bare `xcodebuild test`:** `./script/test.sh` runs tests against the isolated Debug host (`cain.com.light-stats.dev`, automatically falling back to unsigned builds when no `Apple Development` identity is installed) and prunes all `pluginkit` registrations outside `/Applications/` and `~/Applications/` afterward.
2. **Side-by-side Dev vs Production TCC & Runtime Isolation (`./script/dev-run.sh` vs `./script/local-run.sh`):**
   - **Dev channel (`Debug` & `./script/dev-run.sh`):** Uses bundle ID `cain.com.light-stats.dev` (display name `Light Stats Dev`, installed to `/Applications/Light Stats Dev.app`), extension ID `cain.com.light-stats.dev.FinderMenuExtension`, App Group `QZZ878S3NS.com.light-stats.dev.shared` (`LightStats.dev.entitlements` / `FinderMenuExtension.dev.entitlements`), and `Application Support/Light Stats Dev` (`AppRuntimeIdentity` + `FinderMenuShared.endpoints`). `dev-run.sh` creates and reuses a persistent 10-year code-signing certificate (`Light Stats Dev Signing`) in `~/.config/light-stats-dev/signing.keychain-db` so the Designated Requirement binds to `identifier "cain.com.light-stats.dev" and certificate leaf = H"<sha1>"` rather than a volatile binary `cdhash`. Production `/Applications/Light Stats.app` stays running untouched and its TCC grants are never invalidated; `Light Stats Dev` retains its own TCC grants across rebuilds even without an Apple Developer certificate.
   - **Production channel (`Release` & `./script/local-run.sh`):** Uses `cain.com.light-stats` and `Developer ID Application: TIANBAO DONG (QZZ878S3NS)` to overwrite `/Applications/Light Stats.app` in place while preserving production TCC grants.
3. **Tag-driven versioning (`MARKETING_VERSION`):**
   - Release tags (`vX.Y.Z` or `vX.Y.Z-beta.N`) pass `VERSION` into `script/build.sh`, overriding `MARKETING_VERSION=$VERSION`.
   - Off-tag local builds compute `<lastTag>-dev.<commitsAhead>[.dirty]` (e.g., `1.12.0-dev.3.dirty`) from `git describe --tags --long --dirty`. Never use a static `1.0.0-dev` placeholder: it sorts below `1.0.2` and breaks `pkd` / LaunchServices bundle selection.
   - `MARKETING_VERSION = 1.0.2` in `project.pbxproj` is an intentional fallback for bare `xcodebuild` invocations — leave it untouched.

---

## 2. Signing, Notarization & DMG Pipeline (`script/build.sh`)

1. **Unsigned Compile:** Compiles `Release` (`ARCHS = arm64`) with `CODE_SIGNING_ALLOWED=NO`, copies `Light Stats.app` to `build/output/`, and immediately deletes `build/DerivedData/Build/Products/Release/*.{app,appex}`.
2. **Inside-Out Developer ID Signing:**
   - Signs `Contents/PlugIns/FinderMenuExtension.appex` with `FinderMenuExtension/FinderMenuExtension.entitlements`, `--options runtime --timestamp`.
   - Signs `Light Stats.app` with `Light Stats/LightStats.entitlements`, `--options runtime --timestamp`.
   - Verifies strict deep signature, Hardened Runtime (`flags=.*runtime`), and secure timestamp on extension, bundle, and main executable.
3. **Two-Pass Apple Notarization (Short-Poll Architecture):**
   - Enabled when `APPLE_API_KEY_ID`, `APPLE_API_ISSUER_ID`, and `APPLE_API_KEY_BASE64` are present (and neither `SKIP_SIGNING=1` nor `SKIP_NOTARIZATION=1`).
   - **Never use `notarytool submit --wait`:** Long-held connections frequently fail with `HTTPClientError.deadlineExceeded` while the package is queued on Apple's servers. `notarize_file()` submits with `--no-wait`, parses `submission_id`, and polls `xcrun notarytool info` every `30s` up to `1800s` (`NOTARY_POLL_BUDGET`), dumping `notarytool log` JSON on failure.
   - **Pass 1 (App ZIP):** Zips `Light Stats.app`, notarizes, and runs `xcrun stapler staple` + `validate` on `Light Stats.app` *before* creating the DMG so in-app updates pass offline Gatekeeper assessment immediately after mounting.
   - **Pass 2 (UDZO DMG):** Stages `Light Stats.app` + `/Applications` symlink + `design/dmg-background.png` into a `UDRW` image, mounts **without** `-nobrowse` so Finder AppleScript writes window bounds `{200, 120, 860, 540}` and icon positions (`{180, 210}`, `{480, 210}`), hides `.background`/`.fseventsd`, converts to compressed `UDZO` (`zlib-level=9`) at `build/output/Light-Stats-<VERSION>.dmg`, signs the DMG with Developer ID, notarizes the DMG, and staples it.

---

## 3. Cloudflare R2 Distribution & Permalinks

Public download domain: `https://download.onecat.dev` (backed by R2 bucket `light-stats` and Cloudflare Worker `script/download-redirect/`).

### R2 Operational Red Lines
1. **Immutable Versioned Artifacts — Never Overwrite Same-Version DMGs:** Versioned objects `Light-Stats-<version>.dmg` and `Light-Stats-<version>.dmg.sha256` are uploaded with `Cache-Control: public, max-age=31536000, immutable` and `Content-Disposition: attachment; filename="Light-Stats-<version>.dmg"`. Never re-upload a modified binary under an already-published version number (edge caches hold immutable objects for 1 year and the `.sha256` marker would mismatch cached binaries); bump the version tag instead.
2. **Direct API Uploads Only (Never `wrangler r2 object put` for Public Objects):**
   - In CI (`script/upload-r2.sh`), objects are uploaded via signed AWS4-HMAC-SHA256 `PUT` requests directly to `<account>.r2.cloudflarestorage.com/light-stats/<key>`.
   - When uploading or hotfixing R2 objects manually from a workstation with `CLOUDFLARE_API_TOKEN`, always use the Cloudflare REST Data API (`PUT https://api.cloudflare.com/client/v4/accounts/{account_id}/r2/buckets/light-stats/objects/{key}`) or `script/upload-r2.sh` — **never** `wrangler r2 object put` without `--remote`/REST Data API verification, as local/default wrangler puts do not populate the public bucket visible to the Worker and `download.onecat.dev` (and the local API token lacks zone cache-purge permission).
3. **Permalinks & Channel Markers:**
   - Human download permalinks **must not end in `.dmg`**: `https://download.onecat.dev/stable` and `https://download.onecat.dev/beta` (Worker 302-redirects to `Light-Stats-<version>.dmg`; `.dmg` URLs cause Safari to save unversioned filenames).
   - Channel markers (`Cache-Control: public, no-cache, must-revalidate`): `latest-stable.json` and `latest-beta.json` (`{"version":"<ver>","file":"Light-Stats-<ver>.dmg","notes":"..."}`), plus `SHA256SUMS.txt` / `SHA256SUMS-beta.txt`.
   - Publishing a **prerelease** (tag contains `-`, e.g. `v1.12.1-beta.1`) updates only `latest-beta.json`, `Light-Stats-beta.dmg`, and `SHA256SUMS-beta.txt`, leaving `stable` untouched.
   - Publishing a **stable** release updates `latest-stable.json` **and** refreshes `latest-beta.json` so Beta subscribers always track the newest release when stable surpasses a prior beta.

---

## 4. In-App Self-Update Architecture (`UpdateService` & `UpdateManager`)

No Sparkle dependency (`Sparkle` appears only in competitor teardown notes under `docs/wins-teardown/`). Light Stats uses its own verified updater:

1. **Discovery:** `UpdateService.check()` queries `https://download.onecat.dev/latest-{stable,beta}.json` first and falls back to GitHub Releases API (`/releases/latest` for stable).
2. **Download & Cryptographic 4-Check Gate:**
   - Streams `Light-Stats-<version>.dmg` to a temp directory; R2 channel verifies exact `.sha256` digest match before mounting.
   - Rejects read-only, AppTranslocated, or unwritable destinations *before* downloading.
   - Subprocesses (`hdiutil`, `codesign`, `spctl`, `ditto`) write stdout/stderr to temporary files with async polling and hard timeouts — **never** synchronous `Pipe.readDataToEndOfFile() + waitUntilExit()` (which deadlocks when `hdiutil` fills the pipe buffer).
   - Mounted `.app` must pass all three Apple gates plus bundle/version match:
     1. `codesign --verify --deep --strict`
     2. `spctl --assess --type execute --verbose` (Notarized Developer ID)
     3. `codesign -dv` `TeamIdentifier=QZZ878S3NS`
3. **Replacement & Crash-Safe Recovery (`UpdateInstallerService` + `UpdateAttemptService`):**
   - Persists update receipt under `Application Support/Light Stats/Updates` and passes an open file lock via `stdin` to the detached installer script until exit.
   - Waits for old PID exit → copies new bundle to hidden sibling → renames old bundle to backup → moves new bundle into place (rolling back on any failure). Backup is retained until the new app launches and confirms its version.

---

## 5. GitHub Actions CI/CD Workflows (`.github/workflows/`)

| Workflow | Trigger | Responsibility |
|---|---|---|
| `quality.yml` | `workflow_call` | Parallel `swiftlint lint --strict`, `./script/validate_localization.sh`, and `xcodebuild test` (Xcode 26) |
| `build.yml` | Push/PR to `main`, manual | Runs `quality.yml`, packages unsigned DMG artifact (`SKIP_SIGNING=1`) |
| `deploy.yml` | `website/**` push on `main`, manual | Publishes `website/` (and nothing else — `docs/` is never published) to GitHub Pages |
| `release.yml` | `v*` tag push, manual | Mandatory DAG: `prepare` (SemVer + `origin/main` ancestor check) → `quality` + `release-notes` (`gen-changelog.sh`) → `notarize` (`APPLE` environment secrets, `TeamIdentifier=QZZ878S3NS` gate) → `publish` (`contents: write` scoped here only: GitHub Release + `./script/upload-r2.sh`) |
| `scheduled-release.yml` | Scheduled / manual | Automated scheduled tag/release orchestration |

Required secrets in `APPLE` / repo: `BUILD_CERTIFICATE_BASE64` (Developer ID Application G2 `.p12`, never Apple Development), `P12_PASSWORD`, `KEYCHAIN_PASSWORD`, `APPLE_API_KEY_ID`, `APPLE_API_ISSUER_ID`, `APPLE_API_KEY_BASE64`, plus `R2_ACCOUNT_ID`, `R2_ACCESS_KEY_ID`, `R2_SECRET_ACCESS_KEY`.

Offline license CLI (`script/license-tool/`): SwiftPM package (`generate-keypair` / `issue` / `verify`). Private Ed25519 key stays at `~/.light-stats-license/private.key` (`0600`), never committed; wire format in `LicenseCodec.swift` must mirror `Light Stats/Services/LicenseCodec.swift` (`LicenseValidatorTests.testGoldenFixture`).

---

## 6. Test Policy & Suite Catalog (`LightStatsTests/`)

### Policy — Logic Only, Never UI
- **Zero UI tests:** Never host `NSWindow`, `NSHostingView`, panels, overlays, or `XCUIApplication` in XCTest (one narrow exception: `FanAnimationLayerTests` attaches a `CALayer` to a layer-backed `NSWindow` solely to verify Core Animation `presentation()` copy semantics). Never drive live Finder, move real user windows via AX, or mutate system input sources/preferences.
- **Pure Seams Mandatory:** Extract every parser, scoring curve, layout/zone calculation, circuit breaker, hysteresis state machine, and command registry into a `nonisolated` value/policy type tested via `@testable import Light_Stats`.
- **Target Wiring:** `LightStatsTests/` uses a synchronized folder group (`TEST_HOST` = app target); new `.swift` and `Fixtures/` files are picked up automatically (re-wire with `ruby script/add_test_target.rb` or `add_finder_extension_target.rb` only if `project.pbxproj` is regenerated). Note: `SettingsDefaultsTests` retains `SettingsManager(defaults:)` instances for the test process lifetime to avoid a macOS 14.x Swift Concurrency back-deploy `@MainActor` deinit double-free.

### Key Test Suites by Domain
- **Health, Sensors & Resource Footprint:** `HealthScoreServiceTests` (piecewise curves, weight renormalization, performance bottleneck cap excluding `power`, EMA `α=0.35`, grades), `FanHardwarePolicyTests` (`noFanKeys` vs `fanKeysUnreadable`), `BatteryHardwarePolicyTests`, `SceneAnimationPolicyTests`, `FanRotationPolicyTests`, `FanAnimationLayerTests`, `ProcessSamplingTests`, `ProcessAttributionPolicyTests`, `MemoryUsagePolicyTests`, `BackgroundOwnerPolicyTests`, `ChildProcessDisplayPolicyTests`, `LaunchdJobRegistryTests`, `CleanupPinnedGroupTests`, `ResourceOptimizationTests`.
- **AI Usage & Warmup:** `AIUsageParsingTests`, `AIUsageNewProviderParsingTests` (`LightStatsTests/Fixtures/` across 15 providers + Cursor unified/legacy bodies), `CursorSafeStorageTests`, `AntigravityUsageTests`, `PTYProbeTests`, `UsageWarmupScheduleTests`.
- **Window Management, Dock & Previews:** `WindowSnapGeometryTests`, `SnapGridGeometryTests`, `SnapZonePolicyTests`, `SnapIslandPolicyTests`, `SnapAnimationCurveTests`, `SnapLayoutCatalogTests`, `SnapGridSelectionTests`, `SnapWindowEligibilityTests`, `SnapConfigurationTests`, `WindowSnapHistoryTests`, `SystemWindowTilingTests`, `SnapMarginsTests`, `SnapTargetCodingTests`, `WindowSnapActionTests`, `DockGeometryTests`, `DockClickPolicyTests`, `AppSwitcherSessionTests`, `AppSwitcherKeyTests`, `ApplicationOrderingTests`, `AppSwitcherGridLayoutTests`, `DockPreviewLayoutTests`, `TrackpadSwitcherGestureKernelTests`, `RawMTTouchLayoutTests`, `TrackpadSwitcherEndToEndPipelineTests`, `SwitcherWindowPolicyTests`, `WindowPreviewMergeTests`, `SnapWindowPreviewPolicyTests`, `WindowThumbnailSizingTests`, `ScreenRecordingAuthorizationTests`, `WindowVisibilityServiceTests`, `DragShakeDetectorTests`.
- **Input, Cursor, Finder, Permissions, Updates & Licensing:** `PanelHotKeyTests`, `PanelPointerPlacementTests`, `FindMouseTriggerTests`, `PresentationCursorTests`, `DefaultInputSourceTests`, `FinderMenuCommandRegistryTests`, `FinderMenuTemplateTests`, `FinderMenuFileServiceTests`, `AppRuntimeIdentityTests`, `LicenseValidatorTests`, `LicenseManagerTests`, `UpdateManifestTests`, `PermissionGuideFlightTests`, `PermissionGuideDockTests`, `PermissionPaneTests`, `PermissionGrantResolutionTests`, `TCCGrantWatchStateTests`, `SystemSettingsWindowTrackerTests`, `AppBundleDropSourceTests`, `AppWindowPolicyTests`, `StatusBarRunnerTests`, `SettingsWindowOpenerTests`, `SettingsDefaultsTests`, `LightStatsSmokeTests`.
