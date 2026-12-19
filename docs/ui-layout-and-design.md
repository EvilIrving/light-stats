# UI Layout, Directory Map & Design System

Light Stats follows a **precision instrument** aesthetic inspired by hardware telemetry, laboratory spec sheets, and Apple's own design restraint. It reports live responsiveness pressure rather than passive capacity.

---

## 1. Visual Hierarchy & Core Design Rules

- **Precision Instrument, Not Generic Dashboard:** Data renders as a high-density readout with hairline dividers, explicit section boundaries, and tabular typography. No playful consumer illustrations, bulky cards, decorative glassmorphism, or hero-metric templates.
- **No Content Plates or Nested Cards:** Instrument chrome sits directly on the scene. Never wrap sections, rows, or the popover body in a filled card, smoked glass, or reading plate to fix contrast — in any `AppTheme`, not just Golden Hour / Neon. Contrast is ink against the scene. Bento-style nested cards are banned; `film` (`Golden Hour`) `surfaceFill` stays `.clear`. Tab tracks, progress wells, and hover washes are permitted, never section plates.
- **Content Owns the Visual Hierarchy:** Health score, live metrics, status, and trends must read before navigation chrome. Tab tracks, selected states, toolbar controls, wells, and hover washes must never become the panel's darkest, brightest, most saturated, or highest-contrast region. Express selection with restrained type weight, a light wash, or a fine indicator — never a dominant filled control.
- **Fixed Widths for Jitter-Free Telemetry:** Every real-time numeric display (percentages, frequencies, transfer rates, health scores) uses tabular digits (`.monospacedDigit()` / `tnum`) and fixed-width formatting so fluctuating numbers never shift adjacent labels.
- **Layer-Hosted Graphics & Visibility Gating:** Per-frame animations execute on Core Animation layers (`FanIconLayerView` → `FanAnimationLayer`, `StatusBarRunnerLayer` via `CAKeyframeAnimation`) rather than SwiftUI timelines. Dynamic background timelines pause whenever the panel is hidden or `lightFlow` is below threshold (`SceneAnimationPolicy.isPaused(lightFlow:pauseThreshold:isVisible:)`).
- **AppKit Focus Rings:** SwiftUI's `.focusEffectDisabled()` does not suppress native focus rings on `NSSwitch`, `NSSegmentedControl`, or `NSButton`. Apply `.focusable(false)` on the root container of every window/popover (`ScrollView { ... }.focusable(false)` in Settings, `VStack { ... }.focusable(false)` in Popover).

---

## 2. Surfaces, Dimensions & Geometry

### Menu Bar Status Item (`StatusBarView`)
- **Item height:** `22pt` compact 2-line AppKit readout (`labelFont` 8pt medium, `valueFont` 11pt semibold monospaced digits, `unitFont` 11pt regular at `0.7` alpha).
- **Fixed cell widths:**
  - Logo: `16pt` (`12pt` medium font)
  - Percent metrics (CPU, GPU, MEM): `26pt`
  - Disk: `46pt`
  - Network: `62pt` (`10pt` medium monospaced digits, `10pt` regular unit, `8pt` fixed arrow width)
  - Fan: `22pt` (spinning icon only, no RPM digits in menu bar so width never jitters;转速统一由 rpm 换算为 rps，上限 `3 rev/s`)
  - Battery: `34pt`
  - Health score: `27pt`
  - Separator: `2pt` default gap (`1pt` line width when visible divider is enabled)
- **Second status item (Runner):** `StatusBarRunnerCoordinator` owns an independent `NSStatusItem` that exists only while `statusBarRunnerEnabled` is on (removed when off, never blanked). Its window is registered with `PopoverPanelController.additionalStatusItemWindowsProvider` so clicking it counts as app chrome.

### Popover Panel (`PopoverPanelController` + `PopoverContentView`)
- **Canvas size:** Fixed width `360pt`, max canvas height `780pt` (`PopoverContentView.canvasSize = CGSize(width: 360, height: 780)`), clamped to the active display's `visibleFrame`.
- **Anchoring (`PanelAnchor`):**
  - Status-item anchor: centered horizontally on the status item (`midX - width / 2`), `6pt` below `anchorScreenRect.minY`. Re-clicking within `0.25s` of an auto-close suppresses immediate reopen.
  - Pointer anchor (`PanelPointerPlacement`): summoned by the Cleanup global Carbon hotkey (default `⌃⌥⌘U`), top-aligned to pointer, horizontally centered, clamped inside `visibleFrame`. Clicking the status-bar icon while pointer-anchored moves the panel back under the status item instead of closing it.
- **Event & Scroll Isolation:** Hosted inside `KeyablePanel` (`canBecomeKey` / `canBecomeMain` = `true`, `[.nonactivatingPanel, .fullSizeContentView]`). `HitRetainingHostingView` absorbs unhandled `scrollWheel` events at the root so scrolling on macOS 26 never leaks through transparent regions to underlying windows. Idle panel view trees tear down `1,500 ms` after close to reclaim memory.

### Settings, Update & Transient Windows
- **Settings Window:** System-white tool panel (`SettingsWindowController` / `SettingsWindowOpener`), never wears dark/ambient product themes so configuration controls never compete with the instrument readout.
- **Update Window (`UpdateWindowGeometry`):** AppKit-owned stable frame; never uses `.preferredContentSize` (avoids macOS 26 content-driven layout abort).
- **Website (`website/index.html`):** Specified separately in `website/DESIGN.md` (OKLCH cool light-mode spec sheet, `oklch(98.5% 0.004 255)` ground, `oklch(91% 0.006 260)` hairline rules, `oklch(70% 0.16 150)` live-green accent, max-width `960px`, asymmetric hero + 7-domain telemetry grid).

---

## 3. Theme Composition & Typography

### Product Themes (`AppTheme` → `ThemeDefinition`)
`ThemeDefinition` is the single composition table mapping each `AppTheme` preset ID to `UITokens + BackgroundSceneID + ThemeLayout` (`.instrument`). Business views consume resolved tokens and environment values, and must never `switch` on `AppTheme`. See `docs/background-scene-architecture.md` for full scene internals.

| `AppTheme` | UI Name | `UITokens` | `BackgroundSceneID` | Notes |
|---|---|---|---|---|
| `noir` | Ink Night | `.noir` | `.inkNight` | Shipped clean-install default & unknown-key fallback; cool charcoal grain |
| `glass` | Classic | `.glass` | `.systemGlass` | Native `NSGlassEffectView` (macOS 26+) / `NSVisualEffectView` vibrancy |
| `film` | Golden Hour | `.film` | `.sunGold` | Matte warm brass/ochre ink over amber-and-coral optical field; no neon glow, `surfaceFill = .clear` |
| `bar` | Amber | `.bar` | `.bar` | Espresso-black ground with warm amber lamplight and cool teal accent |
| `dataPaper` | Data Paper | `.dataPaper` | `.technicalPaper` | Hidden preset; static Canvas ledger grid, no dynamic effects |

Dynamic themes (`film`, `bar`, `noir`) expose `grainEnabled` and 5-level `lightFlow` (`0...1`) via `SettingsManager.themeAppearance(for:)`. Product themes apply to Popover, About, Toast, Update, and Permission panels — never Settings.

### Byte & Rate Formatting (`ByteFormatter`)
- **Memory & Disk Footprint:** Binary units (`KiB`, `MiB`, `GiB`) or platform-matched byte units from `ri_phys_footprint`; missing readings render known subtotals with `≥` or `—`.
- **Network & Disk I/O Throughput:** Decimal rates (`B/s`, `KB/s`, `MB/s`), padded to 3 significant digits / fixed character cells so columns stay aligned.

---

## 4. Source Directory Layout

Repo-root companions: `FinderMenu/` (shared models + CFMessagePort IPC + `FinderMenuCommandRegistry`) and `FinderMenuExtension/` (sandboxed `FinderSync` appex). Optional subsystems register with `RuntimeFeatureRegistry` (`WindowManagementCoordinator` + `+Menu`/`+Snap`/`+Preview` extensions, and adapters in `OptionalRuntimeFeatures.swift`), while `PopoverPanelController` owns the popover panel, keeping `AppDelegate` focused on core monitoring and status-item chrome.

Dependency direction:

```
Views → ViewModels → Services → Models
         Utilities ↗
```

- **Models** import nothing from the app.
- **Services** import Models; forbidden from importing ViewModels or Views.
- **ViewModels** import Services and Models.
- **Views** import ViewModels and Models (plus stateless `nonisolated` geometry/policy enums in Services).
- **Utilities** are stateless, know nothing about app domain state, and may be imported anywhere.

```
Light Stats/
├── LightStatsApp.swift              # @main, Settings scene
├── AppDelegate.swift                # NSStatusItem, core monitoring, RuntimeFeatureRegistry bootstrap
├── AppDelegate+AppEvents.swift      # Workspace, display, cleaning-mode, and file-panel event forwarding
├── AppDelegate+Termination.swift    # Instant-quit + update-replace handoff
├── PopoverPanelController.swift     # KeyablePanel lifecycle, idle teardown, outside-click/resignKey dismiss, sheet safety
├── PanelAnchor.swift                # Popover attached under status item vs at pointer
├── PanelCloseClassification.swift   # Close reason classification for diagnostics
├── PanelDismissReason.swift         # Explicit dismiss triggers
├── PanelKeyWindowRole.swift         # Key window role evaluation during dismiss
├── StatusBarRunnerCoordinator.swift # Optional second status item: animated runner driven by live load
├── SettingsWindowController.swift   # Native Settings window controller
├── SettingsWindowOpener.swift       # Single entry into Settings, optionally targeting a category
├── WindowManagementCoordinator.swift # Self-contained RuntimeFeature owning optional window management
├── WindowManagementCoordinator+Menu.swift    # Menu-bar window-control status item
├── WindowManagementCoordinator+Snap.swift    # Shortcuts, gestures, drag snapping, footprint preview, island, Dock click
├── WindowManagementCoordinator+Preview.swift # Thumbnails, Dock hover previews, ⌘Tab switcher
├── OptionalRuntimeFeatures.swift    # RuntimeFeature adapters (scroll, find mouse, input source, cleanup hotkey, Finder, keep awake, DDC)
├── Models/                          # Pure Sendable data structs; one primary type per file; no logic or framework imports
│   ├── CPUInfo.swift, GPUInfo.swift, DiskInfo.swift, NetworkInfo.swift, ProxyInfo.swift, BatteryInfo.swift
│   ├── TopProcess.swift             # CPU ranking row (collector lives in Services)
│   ├── ProcessIconToken.swift       # Process icon value token (.app bundle, asset logo, CLI monogram, SF Symbol)
│   ├── SleepBlocker.swift           # Active IOPM sleep-preventing process snapshot
│   ├── AppGroup.swift, CoreType.swift, MetricTrends.swift, HealthScore.swift
│   ├── BackgroundOwnerSection.swift # Background row members grouped under their installed owner
│   ├── AIProvider.swift             # 15 usage provider IDs; display names are localized keys
│   ├── UsageWindow.swift, UsageWindowLabel.swift, AIUsageWindowPicker.swift, UsageBalance.swift, CredentialSource.swift
│   ├── AppTheme.swift               # Product preset ID (glass / film / bar / noir / dataPaper)
│   ├── FindMouseTriggerKey.swift, PresentationCursorStyle.swift, PanelHotKey.swift
│   ├── StatusBarRunner.swift, StatusBarNetworkColorStyle.swift, InputSourceOption.swift
│   ├── LicensePayload.swift, ReleaseInfo.swift
│   ├── PermissionPane.swift, PermissionGuideDockSide.swift, PermissionGuideFlight.swift
│   └── WindowSnap* / Snap* / WindowVisibilityCommand / WindowPreviewItem # Complete value vocabulary for window management & previews
├── Services/                        # System data collection, pure policies, actors, Shape C event-tap lifecycles
│   ├── PowerService.swift, SleepAssertionService.swift, SleepAssertionPolicy.swift, SMCInfo.swift, HIDThermalSensorService.swift, HIDThermalSensorPolicy.swift, CPUInfo.swift, GPUInfo.swift, MemoryInfo.swift, MemoryUsagePolicy.swift
│   ├── DiskIOService.swift, PageRateService.swift, MonitorSamplingPlan.swift, HealthScoreService.swift
│   ├── ProcessService.swift, ProcessSampler.swift, ProcessArgumentReader.swift, ProcessStats.swift, ProcessIconCatalog.swift
│   ├── ProcessTerminationPolicy.swift, ChildProcessDisplayPolicy.swift, BackgroundOwnerPolicy.swift, LaunchdJobRegistry.swift
│   ├── CleanupPinnedGroupPolicy.swift, CleanupDragPhysics.swift
│   ├── FanRotationPolicy.swift, FanHardwarePolicy.swift, BatteryHardwarePolicy.swift, SceneAnimationPolicy.swift, ReduceMotionPreference.swift
│   ├── ProxyDetector.swift, ExitNodeService.swift
│   ├── AppLogger.swift, DiagnosticLogService.swift, DiagnosticLogSupport.swift, DiagnosticLogSchema.swift
│   ├── DiagnosticJournalSummary.swift, DiagnosticSessionIndex.swift, DiagnosticReportService.swift, PerformanceLogService.swift
│   ├── ActivationPolicyService.swift, AppWindowPolicy.swift, RuntimeFeatureRegistry.swift
│   ├── UpdateService.swift, UpdateWindowGeometry.swift (+ UpdateInstallerService / UpdateAttemptService)
│   ├── LicenseCodec.swift, LicenseValidator.swift
│   ├── KeyboardLockEventPolicy.swift, KeyboardLockService.swift, ScrollDirectionService.swift
│   ├── FindMouseService.swift, BackgroundCursorControl.swift, PresentationCursorAtlas.swift, PresentationCursorGeometry.swift, PresentationPointerService.swift
│   ├── StatusBarRunnerCatalog.swift, RunnerSpeedPolicy.swift
│   ├── DefaultInputSourceService.swift, PanelHotKeyService.swift, LaunchAtLoginService.swift, KeepAwakeService.swift
│   ├── AccessibilityPermission.swift, ScreenRecordingPermission.swift
│   ├── PermissionGuideGeometry.swift, SystemSettingsWindowTracker.swift, AppBundleDropSource.swift, TCCGrantWatcher.swift, TCCGrantSignal.swift, TCCGrantResult.swift, TCCGrantWatchState.swift
│   ├── FinderMenuHostService.swift, FinderMenuFileService.swift, FinderMenuSystemService.swift, FinderMenuTerminalService.swift
│   ├── Window* / Snap* / SwitcherWindowPolicy / FocusedWindowObserver / AXCommandQueue / ScreenGeometryProvider / Dock* / AppSwitcher* / TrackpadSwitcher* / MultitouchTrackpadMonitor / ApplicationOrdering / ApplicationActivationTracker / DragShakeDetector / ShakeVisibilityPolicy / NativeWindowTilingService / SystemWindowTilingSetting
│   ├── CLIBinaryResolver.swift, CursorSafeStorage.swift, {15 Provider}UsageService.swift
│   ├── DisplayControl/              # Opt-in DDC hardware brightness (Apple Silicon IOKit/DisplayServices)
│   └── AIUsage/                     # UsageProviding, UsageProviderRegistry, UsageHTTPClient, AIUsageCircuitBreakerPolicy, JSONValueReader, PTYProbe, KeychainCredentialReader/Writer, LocalAuthFileReader, UsageWarmupService
├── ViewModels/                      # @Observable / ObservableObject; @MainActor for UI
│   ├── SystemMonitor.swift (+ +Diagnostics, SystemMonitorState)
│   ├── SettingsManager.swift (+ +AIUsage, PopoverSettingsSlice, FeatureFlagStore)
│   ├── AIUsageMonitor.swift, AIUsageCatalog.swift, AIUsageProviderRow.swift, AIUsageCredentialStore.swift, UsageWarmupManager.swift
│   ├── AppMemoryManager.swift, AppMemoryGroupAccumulators.swift, CleanupDragController.swift, SystemAppFilter.swift
│   ├── SnapIslandViewModel.swift, AppSwitcherPanelState.swift, SystemWindowTilingSettings.swift
│   ├── LocalizationManager.swift, CleaningModeViewModel.swift
│   ├── FindMouseCoordinator.swift, DefaultInputSourceCoordinator.swift, FinderMenuConfigStore.swift
│   ├── DisplayControlManager.swift, DisplayWriteDebouncer.swift, PerformanceRecordingManager.swift
│   ├── LicenseManager.swift, PermissionGuideCenter.swift, PermissionGuideCardState.swift, UpdateManager.swift
├── Views/                           # SwiftUI panels/settings; AppKit bridges for menu bar & floating overlays
│   ├── StatusBar/                   # StatusBarView, FanAnimationLayer, StatusBarRunnerLayer, RunnerMetricMenuPickerView
│   ├── Popover/                     # PopoverContentView, KeyablePanel, HitRetainingHostingView, OverviewTabView (+Helpers), CleanupTabView, DebugSnapshot, Components/ (PanelChrome, AppRowView, ProcessDetailRowView, ProcessIconView)
│   ├── Settings/                    # SettingsView + per-feature detail & section views, KeyComboRecorder
│   ├── Theme/                       # ThemeDefinition, UITokens, ThemeLayout, ThemeChromeStyle, Background/ (Host, Router, Optical/, Scenes/)
│   ├── Permission/                  # PermissionAlertCenter, PermissionGuideCardView, PermissionGuideWindow, DragAppIconView
│   ├── WindowPreview/, DockPreview/, AppSwitcher/, SnapIsland/, CleaningMode/, Toast/, Update/, About/
├── Utilities/                       # AXElementReader, AppRuntimeIdentity, PanelPointerPlacement, ByteFormatter, MetricHistory, SVGIcon, StandaloneBitmap, WindowSnapIconProvider, DeviceCapabilities, HealthReadoutPolicy
└── Resources/
    ├── Icons/                       # Metric SVG outlines (+ ATTRIBUTION.txt)
    ├── Cursors/                     # Presentation-cursor 48-frame sprite atlases (+ ATTRIBUTION-PresentationCursor.txt)
    ├── Runners/                     # Runner sprite strips + catalog JSON (script/sync-runners.py)
    ├── Themes/                      # Cycles optical bases, caustics, and grain (script/generate_theme_optics.py)
    ├── FinderBlank.docx/.xlsx/.pptx # Minimal OOXML blanks (script/generate_finder_templates.py)
    └── {en,zh-Hans,ja,ko}.lproj/Localizable.strings
```
