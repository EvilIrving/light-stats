# Light Stats

> `CLAUDE.md` is a relative symlink (`ln -sf AGENTS.md CLAUDE.md`) pointing to this file. Keep this single ruleset under 22 KB so agent harnesses never truncate downstream architecture, concurrency, lint, or release invariants.

Native macOS menu bar instrument for developers and power users. Tracks live responsiveness pressure (`0–100` composite health score), CPU, GPU, memory footprint/pressure/swap, disk & disk I/O, network throughput, proxy & optional exit node, battery, SMC temperature & fan, top processes, and AI usage across 15 providers (quota windows + prepaid balances). Pairs a compact AppKit menu bar readout (plus an optional load-driven runner status item) with a `360×780` floating SwiftUI popover wearing four themes (`Ink Night` default, `Classic`, `Golden Hour`, `Amber`; Settings stays a plain white tool panel). Core monitoring is read-only and always local; optional tools (AI usage, window warmup, exit-node lookup, Finder right-click menu & OOXML/custom templates, window snapping & Dock click collapse, default input source, DDC hardware display brightness, Find My Mouse & diamond presentation pointer, scroll reversal, keep-awake, keyboard cleaning lock, and verified self-update) stay dormant on a clean install until explicitly enabled.

macOS 14+ · Apple Silicon only (`ARCHS = arm64`) · Swift 5.9+ · SwiftUI + AppKit · `LSUIElement = YES`

---

## Documentation Routing & Governance (Read Before Touching)

- **UI geometry, status-bar/popover dimensions, visual hierarchy, theme tokens, icons, or source file map** → read `docs/ui-layout-and-design.md`, `docs/background-scene-architecture.md`, and `design/reicon/README.md` (for `website/`, read `website/DESIGN.md`; for chart/HTML report skills, see `.agents/skills/lieflat-charts/SKILL.md`).
- **Services/ViewModels/Views contracts, event taps, AX queue, window snapping, Dock click, or presentation cursor** → read `docs/layer-contracts.md`, `docs/window-placement-reliability.md`, `docs/window-titlebar-gesture-research.md`, `docs/dock-click-collapse.md`, and `docs/wins-teardown/README.md` (indexes `01`–`07` + `assets/README.md`).
- **Process memory footprint, group attribution, termination identity, system RAM math, or desktop utility patterns** → read `docs/process-memory-collection.md` and `docs/tencent-aegis-teardown.md`.
- **AI usage providers, Keychain credential I/O, circuit breaker, or 5h window warmup** → read `docs/ai-usage-architecture.md`, `docs/ai-usage-providers.md`, and `docs/usage-warmup.md`.
- **Packaging, Developer ID signing, notarization, Cloudflare R2 upload, self-update, CLI scripts, licensing, or test suite catalog** → read `docs/build-and-release.md`, `script/README.md`, `script/license-tool/README.md`, and `docs/releases/` (`v*.md` curated notes consumed by `script/gen-changelog.sh`; for Intel `x86_64` restoration, read `docs/intel-support.md`).
- **Durable decisions, public docs & marketing facts** → read `PROJECT_MEMORY.md` (hard-won architectural decisions & constraints), `README.md` (`README.{zh,ja,ko}.md`), `CONTRIBUTING.md`, and `GROWTH.md`.
- **Documentation governance:** Keep only active present-tense truths in repository Markdown. Integrate additions seamlessly and erase obsolete names, transition banners, before/after diffs, and deprecated notes without leaving deletion markers; delete unneeded files outright. Every retained `.md` file must remain directly reachable from this routing table (or an index explicitly linked here).

---

## What This App Is Not

- **Not an Activity Monitor replacement:** High-signal responsiveness instrument and top-N process cleanup, not an exhaustive kernel profiler. Network throughput is aggregate per-interface only (no per-process packet capture).
- **No custom Metal / CoreGraphics chart engine and no Bento plates:** SwiftUI shapes + AppKit views + Core Animation layers only. Instrument text sits directly on the background scene; never reintroduce Bento cards or smoked reading plates behind sections or rows.
- **No runtime plugin system:** Every metric and AI provider is compiled into Swift (`UsageProviderRegistry` is a static compile-time table, never JS/JSON plugins).
- **Not a scriptable window manager:** No AppleScript dictionary, no per-app layout rules, and no window history beyond the single pre-snap restore point per window (`WindowSnapHistory`).
- **No screen capture beyond opt-in window thumbnails:** `ScreenCaptureKit` runs solely inside `WindowThumbnailService` when the user enables thumbnails (4-second bounded in-memory TTL cache, cleared immediately on close/disable, never written to disk or sent over the network).
- **Not an input method or per-app IME switcher:** Selects one macOS-installed global default input source and corrects drift only within `1.2 s` after app activation (`DefaultInputSourcePolicy`), never inside secure-input fields.
- **No Intel (`x86_64`) support:** `ARCHS = arm64` with zero x86 fallback (private Apple Silicon IOKit/DisplayServices DDC brightness). Re-adding Intel is a multi-file operation documented in `docs/intel-support.md`.

---

## Engineering Invariants & Hard Red Lines

1. **Strict One-Way Layer Dependency:**
   - `Views → ViewModels → Services → Models` (`Utilities` is stateless and importable anywhere).
   - `Models`: Pure `Sendable` structs, one primary type per file, zero business logic, zero framework/service/view imports.
   - `Services`: Return `Models` only; strictly forbidden from importing `ViewModels` or `Views`.
   - `Views`: Consume `ViewModels` (`@Environment` / `@ObservedObject`) and `Models`; never instantiate stateful `Services` (stateless `nonisolated` geometry/policy enums in `Services` are allowed).
   - Companion targets at repo root: `FinderMenu/` (shared models, CFMessagePort IPC, `FinderMenuCommandRegistry`) and `FinderMenuExtension/` (sandboxed `FinderSync` appex).
2. **Opt-In Lifecycle & Event-Tap Safety (Shape C Services):**
   - Optional subsystems register with `RuntimeFeatureRegistry` (`WindowManagementCoordinator`, `StatusBarRunnerCoordinator`, and adapters in `OptionalRuntimeFeatures.swift`). Turning a feature switch off calls `stop()` immediately, tearing down taps, timers, observers, and auxiliary status items/panels.
   - Long-lived active `CGEventTap`s (e.g., `ScrollDirectionService` IOHID + CGEvent delta rewriting) **must** run on a dedicated `.userInteractive` `Thread` with their own `CFRunLoop`, never on the main RunLoop.
   - Missing Accessibility permission makes `start()` return `false` without flipping the user's preference off; retry on `didBecomeActive` and show a persistent inline notice in Settings instead of unsolicited modal alerts.
   - `PresentationPointerService` hides the system arrow via `CGDisplayHideCursor` + lazily `dlsym`-resolved `SetsCursorInBackground` (`BackgroundCursorControl`). Every hide must pair with `CGDisplayShowCursor` on all stop paths, `sessionDidResignActive`, and display sleep, using paired `show + hide` re-assertions on movement so the cursor hide counter never drifts.
3. **Hardware, Memory & Accessibility Ground Truth:**
   - **Memory Footprint Only:** Process memory comes from `proc_pid_rusage(RUSAGE_INFO_V4)` `ri_phys_footprint` (`ProcessSampler`), **never** RSS. Unavailable readings stay unavailable (`≥` known subtotal or `—`). System used RAM is `max(anonymous - purgeable, 0) + wired + compressor_page_count` (`MemoryUsagePolicy`); `free_count` already includes speculative pages. CPU ranking retains setuid `/bin/ps` for system-process visibility. Process termination re-verifies `(PID, BSD start sec, BSD start usec)` before every `kill` and after waits; parent-chain-only attribution never grants termination rights.
   - **Sensors & Animation Gates:** Fan surfaces hide **only** on `noFanKeys` (fanless Macs) and stay visible on `fanKeysUnreadable` (`FanHardwarePolicy`); battery hides only when no internal battery exists. Fan speed converts `rpm → rps` (capped at `3 rev/s`) on a `CALayer` (`FanAnimationLayer`, whose `init(layer:)` copy initializer must never re-add sublayers). Dynamic background timelines pause whenever `PopoverPanelController` hides the panel (`SceneAnimationPolicy.isPaused`), and idle popover view trees tear down `1.5 s` after close.
   - **Bitmap Memory Hygiene:** Raw `.cropping(to:)` on `CGImage` (pins parent sprite sheets) and `NSRunningApplication(...).icon` (caches full `.icns` bitmaps) are banned by SwiftLint `error` rules; use `StandaloneBitmap.croppedCopy(of:to:)` and `StandaloneBitmap.decodeBundleIcon`.
   - **Accessibility & Window Placement:** Every AX call runs through the single serial `AXCommandQueue` (nested calls execute inline). Accessibility ↔ Cocoa Y-flip lives exclusively in `ScreenGeometryProvider` using the **primary** display's `maxY`. `WindowPlacementEngine` is the sole writer of foreign window frames: it suspends `AXEnhancedUserInterface` around every write (otherwise Finder/Electron silently ignore `AXSize`), writes `size → position → size`, verifies by reading the frame back, and uses `SnapMargins.zero`. `NSRunningApplication.hide()/unhide()` on macOS 26+ can return `false` despite succeeding, so `WindowVisibilityService` confirms actual `isHidden` state after yielding to the run loop.
   - **AppTranslocation & Settings Tracking:** Resolve symlinks before testing `/AppTranslocation/` in `AppBundleDropSource`; track System Settings windows in `SystemSettingsWindowTracker` by PID before localized owner name.

---

## Architecture Overview & Concurrency

```
Light Stats/
├── LightStatsApp.swift, AppDelegate*.swift, PopoverPanelController.swift, SettingsWindow*.swift
├── WindowManagementCoordinator*.swift, StatusBarRunnerCoordinator.swift, OptionalRuntimeFeatures.swift
├── Models/       # Sendable value snapshots (metrics, AI usage, themes, snap vocabulary, licensing, TCC guide)
├── Services/     # Shape A (nonisolated syscalls/policies), Shape B (actors), Shape C (@MainActor taps/sessions),
│                 # DisplayControl/ (ARM64 DDC), AIUsage/ (compile-time registry, HTTP, Keychain CLI, PTY, warmup)
├── ViewModels/   # @MainActor state hubs: SystemMonitor, SettingsManager, AIUsageMonitor, AppMemoryManager, etc.
├── Views/        # StatusBar/, Popover/, Settings/, Theme/Background/, Permission/, SnapIsland/, CleaningMode/, Update/
├── Utilities/    # Stateless helpers: ByteFormatter, StandaloneBitmap, SVGIcon, AXElementReader, MetricHistory
└── Resources/    # Icons/, Cursors/, Runners/, Themes/, FinderBlank.{docx,xlsx,pptx}, {en,zh-Hans,ja,ko}.lproj
```

Full file-by-file inventory: `docs/ui-layout-and-design.md`. Full layer contracts: `docs/layer-contracts.md`.

### Concurrency Rules

| Concern | Mechanism | Rule |
|---|---|---|
| UI state & lifecycle | `@MainActor` | Mandatory on UI ViewModels, window controllers, and Shape C tap/panel services |
| Published telemetry | `@Observable` (Swift 6) | Compiler-tracked observation for snapshot hubs (`SystemMonitor`) |
| Preferences & Combine | `ObservableObject` + `@Published` | Used by `SettingsManager` (`didSet` persistence) and Combine pipelines; never mutate `@Published` `Set`/`Dictionary` in place — always assign a new value |
| Mutable caches & HTTP | `actor` | Serializes network/cache state (`ExitNodeService`, `UpdateService`) without manual locks |
| Fast syscalls & pure math | `nonisolated` class / `enum` | Caller runs on its own context (`PageRateService`, `HealthScoreService`, `*Policy`, `*Geometry`) |
| Async work | `Task { }` / `Task.detached { }` | Zero blocking waits or semaphores in async contexts; no `DispatchQueue` in new code |

---

## Configuration (`SettingsManager`)

`SettingsManager` is the single `UserDefaults` facade. Adding a standard preference requires 5 steps:
1. Add a `Key` enum case.
2. Add a `@Published` property with `didSet { save(value, for: .key) }` (keep `SettingsManager` class body under 500 lines by placing helpers in `private extension`; `save` uses `Mirror`-based `isNilOptional` → `removeObject` so `nil` optionals never bridge to `NSNull`).
3. Initialize from `UserDefaults` in `init()`.
4. Wire the control in `SettingsView` / section view.
5. Add localized strings in all four `Localizable.strings` (`en`, `zh-Hans`, `ja`, `ko`).

**Exceptions:**
- **AI provider switches** use `settings.aiMonitor.<id>.enabled` via `isAIProviderEnabled` / `setAIProviderEnabled` — never add per-vendor `Key` cases or `@Published` properties.
- **API tokens & secrets** never touch `UserDefaults` or `SecItemAdd`/`SecItemCopyMatching` (which trigger macOS keychain auth prompts). Read via `/usr/bin/security` (`KeychainCredentialReader`) and write via `/usr/bin/security -i` passing secrets on `stdin` (`KeychainCredentialWriter`, never in `Process.arguments`).
- **Sampling rates (`RefreshRate`):** `low = 5s`, `medium = 2s`, `high = 1s`.

---

## Core Domain Invariants

### Health Score (`HealthScoreService.compute`)
Pure static pressure function measuring *"Is this Mac sluggish right now?"* — responsiveness pressure, never passive storage capacity (disk usage % is excluded; high RAM usage stays near 100 when pressure is normal and swap is low).
- **Dimensions & relative weights** (missing sensors or disabled `healthInclude*` toggles drop out and renormalize; all-off → `100`):
  - `cpu` (weight `25`): usage % (`≤50 → 100`, `50–85 → 100..60`, `85+ → 60..0`)
  - `memory` (weight `30`): `min(pressureScore, swapRatioScore)` (`normal=100, warning=55, critical=15`; swap%RAM `≤2% → 100`, `2–10% → 100..60`, `10–25% → 60..0`), paired with `PageRateService` swap MB/s
  - `load` (weight `8`, kept low for macOS I/O-blocked thread inflation): `LoadAvg(1m) ÷ cores` (`≤0.7 → 100`, `0.7–1.0 → 100..60`, `1.0–2.0 → 60..0`)
  - `temperature` (weight `20`, always present via `ProcessInfo.thermalState`): `min(smcTempScore, thermalStateScore)` (`≤60°C → 100`, `60–85 → 100..60`, `85+ → 60..0`; `nominal=100, fair=80, serious=45, critical=10`)
  - `gpu` (weight `15`): utilization % (`≤70 → 100`, `70–90 → 100..60`, `90+ → 60..0`)
  - `power` (weight `10`): battery charge on laptops (AC=`100`, discharge `≥40% → 100`, `<20% → 0`) or disk I/O MB/s on desktops (`≤50 → 100`, `150 → 60`, `300 → 0`)
- **Bottleneck cap & smoothing:** Performance set = `{cpu, memory, load, temperature, gpu}` (`power` excluded). `total = min(weightedRaw, worstPerformanceScore + 25)`, smoothed with EMA `α = 0.35`.
- **Grades:** `90–100` excellent · `75–89` good · `60–74` fair · `40–59` poor · `<40` critical.

### Cleaning Mode (`CleaningModeViewModel` + `KeyboardLockService`)
Locks keyboard input (including media/function keys via `NX_SYSDEFINED` raw type `14`) for `60 s` via a dedicated-thread HID/session `CGEventTap` and full-screen `CleaningModeOverlayController` windows. **Safety invariant:** The `60 s` auto-exit timer and `1 s` tap watchdog are completely decoupled from tap health (`stop()` clears instance pointers before disabling the tap so timeout callbacks cannot re-enable a detached tap), and the mouse-only `"End"` button is always clickable — the user can never be locked out. Available on portable Macs (`DeviceCapabilities.isPortable` via IOKit `AppleSmartBattery`).

### Diagnostics vs Performance Recording (Strict Separation)
Never merge storage, schemas, or exports between these two systems:
- **`DiagnosticLogService` + `DiagnosticReportService`:** Always-on local fault journal (schema v3, 7-day / 50 MB cap; never drops events by severity; high-frequency events use `recordThrottled` carrying `suppressedCount`). Missing sensor/collector readings must emit a stable `reasonCode` at the source boundary rather than collapsing to bare `nil`. User-exported support ZIP (`manifest.json`, `summary.json`, `sessions.json`, fresh probes, bounded journal) redacts serials, credentials, activation codes, usernames, and raw home/bundle paths, and **excludes** performance recordings.
- **`PerformanceLogService`:** Explicit user-started 48-hour session recording only Light Stats' own CPU, footprint, wakeups, disk I/O, and companion system load under `Performance Recordings` (14-day retention).

### Self-Update (`UpdateManager` + `UpdateService`)
Checks `https://download.onecat.dev/latest-{stable,beta}.json` first (GitHub Releases fallback). Rejects read-only, translocated, or unwritable install targets *before* downloading. Verifies R2 `.sha256`, then mounts DMG (using temp-file async polling with timeouts — never blocking `Pipe.readDataToEndOfFile()`) and enforces a 3-stage cryptographic gate: `codesign --verify --deep --strict`, `spctl --assess` (notarized), and `TeamIdentifier == QZZ878S3NS`, plus bundle ID and version match. `UpdateInstallerService` + `UpdateAttemptService` coordinate replacement via a `stdin` file lock, hidden sibling staging, backup rollback, and post-relaunch receipt confirmation (`Application Support/Light Stats/Updates`). Update window uses a fixed AppKit frame without `.preferredContentSize`.

---

## Code Style, SwiftLint & Localization

### Hard Swift & UI Style Rules
- **Logging:** `print()` (`no_print` warning — fatal under `--strict`), `NSLog()` (`no_nslog` error), and bare `Logger(` / `os_log(` (`no_bare_logger` error) are banned in production code. Always route through `AppLogger` or `DiagnosticLogService` (including `#Preview`).
- **Safety & Idioms:** No force-unwrap (`!`) without a trivial proof comment; `force_cast` / `force_try` are warnings (fatal under `--strict`); prefer `weak` over `unowned` (`unowned_variable_capture` enabled — note `unowned_guard` is not a real SwiftLint rule and must never be added). Use `guard let` for early exits, `var x: Type?` (omit `= nil`), `for x in xs where cond`, `x += 1`, and `x != nil` (never `let _ = x`).
- **Structure:** One primary type per file (`imports → type → properties → init → methods → extensions`).
- **Visual Chrome:** No content/section cards (`film` `surfaceFill = .clear`); telemetry outranks navigation chrome; `.focusable(false)` on window/popover roots to suppress AppKit control focus rings.

### SwiftLint Thresholds (`.swiftlint.yml`, CI runs `swiftlint lint --strict`)
Every warning is a hard CI failure:
- `line_length`: warning `140` / error `200` (URLs & comments exempt)
- `function_body_length`: warning `90` / error `120`
- `type_body_length`: warning `500` / error `600`
- `file_length`: warning `800` / error `1000`
- `cyclomatic_complexity`: warning `16` / error `20` · `function_parameter_count`: `10` / `15` · `large_tuple`: `4` / `6` · `nesting` (type): `3` · `type_name`: `≥3` · `identifier_name`: `≥2`
- Local check/autofix: `swiftlint lint --strict` (or `swiftlint --fix` then `swiftlint lint --strict`).

### Four-Language Localization (`en`, `zh-Hans`, `ja`, `ko`)
Every user-facing string uses `String(localized:)` / `NSLocalizedString` and **must** land in all four `Resources/<lang>.lproj/Localizable.strings` simultaneously, verified by `./script/validate_localization.sh`. Write natural Apple HIG phrasing per language (never literal word-for-word translation), keep short labels short (clarifications belong in `*.hint`), and never leak defensive engineering excuses or internal API names into user copy.

---

## Daily Build, Verification & Release Red Lines

```bash
./script/check.sh                # Full local gate: SwiftLint (--strict) + 4-lang localization + ./script/test.sh
./script/check.sh --lint-only    # Fast gate: SwiftLint (--strict) + localization validation only
./script/test.sh                 # Run all XCTests + prune duplicate DerivedData FinderSync registrations
./script/test.sh -only-testing:LightStatsTests/HealthScoreServiceTests
./script/local-run.sh            # Primary live verification: Developer ID Release → /Applications/Light Stats.app → launch (keeps prod TCC; always verify here, not dev-run.sh)
./script/build.sh                # Build signed Release DMG (+ two-pass short-poll notarization when APPLE_API_* set)
```

- **NEVER run bare `xcodebuild test` locally:** It registers `DerivedData`'s `FinderMenuExtension.appex` (`1.0.2`) with `pkd`, hijacking or breaking `/Applications/Light Stats.app`'s Finder menu. Always run `./script/test.sh`.
- **Logic-only XCTests, zero UI tests:** Never host AppKit/SwiftUI windows, drive Finder, move real user windows, or switch live input sources in XCTest. Extract pure `nonisolated` policy/geometry seams and test them via `@testable import Light_Stats`.
- **Versioning red line:** Tags (`vX.Y.Z`) drive release `MARKETING_VERSION`; off-tag builds use `<lastTag>-dev.<commitsAhead>[.dirty]`. Never hardcode `1.0.0-dev`, and never alter `project.pbxproj`'s fallback `MARKETING_VERSION = 1.0.2`.
- **Cloudflare R2 red lines:** Versioned artifacts (`Light-Stats-<version>.dmg` + `.sha256`) carry `immutable` 1-year caching — **never overwrite an existing versioned DMG in place** (always cut a new version). Public R2 writes must go through `script/upload-r2.sh` (S3 SigV4 HTTPS `PUT`) or the Cloudflare REST Data API (`PUT /client/v4/accounts/{account}/r2/buckets/light-stats/objects/{key}`), **never** plain `wrangler r2 object put` (invisible to Worker / `download.onecat.dev`). Permalinks (`/stable`, `/beta`) must never end in `.dmg`. Full pipeline details: `docs/build-and-release.md`.
