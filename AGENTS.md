# Light Stats

> `CLAUDE.md` and `AGENTS.md` are mirrors — any edit to one must apply to the other.

macOS menu bar system monitor. CPU, GPU, memory, disk, disk I/O, network, proxy, battery,
temperature, fan, processes, AI subscription usage, cleaning mode, self-update, and a
composite health score. Compact status item + detailed popover panel. Optional extras
(Finder menu, window snap, default input source, display brightness) stay off until enabled.

macOS 14+ · Swift 5.9+ · SwiftUI + AppKit · `LSUIElement = YES`

---

## 核心工程支柱与研发红线 (Engineering Invariants)

1. **项目定位与业务红线 (Invariants)**：
   - 菜单栏系统监控与状态仪表盘（`LSUIElement = YES`）+ 浮层详情面板；绝非 Activity Monitor 替代品，非全能窗口管理器（无复杂脚本/规则历史）。
   - 仅支持 Apple Silicon（`ARCHS = arm64`，零 x86 回退；私有 DDC 显示控制为 ARM 专用）。
   - 界面无冗余装饰：仪表数据直接渲染在表面上，严禁重新引入 Bento 式嵌套卡片板；无 Metal/CoreGraphics 复杂图表。
   - 屏幕捕捉安全：仅在用户主动开启窗口缩略图预览时按需拉取，严格维持 4 秒内存 TTL 缓存，绝不落地磁盘或网络传输。
2. **架构分层与 Layout**：
   - 单向依赖铁律：`Views → ViewModels → Services → Models`（`Utilities` 无状态，可在任意处导入）。
   - `Models`：纯 Sendable 结构体，无业务逻辑、无框架 import，严禁持有 View 或 Service。
   - `Services`：按并发场景分为 Shape A（纯计算/非隔离快速系统调用）、Shape B（actor 缓存与网络请求）、Shape C（@MainActor 生命周期服务，负责 CGEventTap / AX 启停）。
   - `ViewModels`：@MainActor 可观察状态中枢。
   - 独立插件架构：`FinderMenu/`（共享模型与 IPC）与 `FinderMenuExtension/`（FinderSync 插件）。
3. **真实系统底层与硬件约束**：
   - 内存采集：通过 `proc_pidinfo` 提取原生 Memory Footprint（`anonymous - purgeable + wired + compressed`），绝对禁止以 RSS 代替。
   - IOKit 与 SMC：电池功率、温度与风扇传感器；当 SMC 缺失风扇键（`noFanKeys`）时自动隐藏风扇界面；转速统一由 rpm 换算为 rps。
   - AX 与事件监听：所有 Accessibility 操作由单一串行队列 `AXCommandQueue` 序列化；键盘清洁锁与滚轮方向反转采用 `CGEventTap`，提供确定性 start()/stop() 析构。
   - DDC 亮度调节：通过私有 IOKit/DisplayServices 帧缓冲通信直接操作显示器硬件。
4. **验证与构建命令**：
   - 本地生产测试：`./script/local-run.sh`（直接构建并签名安装到 `/Applications`，维持与正式版完全一致的 TCC 权限上下文，避免重复弹窗）。
   - 单元测试：`./script/test.sh`（**必须通过该脚本运行测试，禁止裸跑 xcodebuild test**，防止 pkd 将 DerivedData 中的 `FinderMenuExtension.appex` 重复注册导致 Finder 插件冲突）。
   - 生产打包：`./script/build.sh`（生成发布用 DMG、Developer ID 签名、公证与 Staple）。
5. **字段联动与发布规范**：
   - 版本号机制：由 Git Tag 驱动（`release.yml` 解析 `vX.Y.Z` 传递给 `MARKETING_VERSION`）；`project.pbxproj` 中的 `1.0.2` 是裸跑 xcodebuild 的保底兜底值，不得随意篡改。
   - 本地开发版本号：格式必须为 `<lastTag>-dev.<commitsAhead>`，绝不可写死 `1.0.0-dev`（低于 pbxproj 1.0.2 会被 pkd / LaunchServices 错误降级忽略）。
   - R2 发布渠道：`latest-stable.json` / `latest-beta.json` 指向 immutable 缓存的 `Light-Stats-<version>.dmg`。
   - 本地化：中、英、日、韩四国语言在新增配置或文案时必须同步补充。
6. **历史踩坑与故障归因分类**：
   - `Finder 菜单插件注册冲突`：直接裸跑 xcodebuild test 导致 DerivedData 中的插件被系统注册。处置：使用 `./script/test.sh` 自动注销清理，或使用 `pluginkit -r` 移除旧插件。
   - `权限指引悬浮卡片贴合偏移`：通过 `SystemSettingsWindowTracker` 按 PID 优先于本地化窗口名精确定位系统设置。
   - `窗口吸附回弹与帧尺寸钳制`：某些 App 自身对窗口最小尺寸有硬限制，`WindowSnapHistory` 具备自适应容错。
   - `AppTranslocation 拖拽失效`：在拖拽授权判断前，必须先将软链接完整解析为物理路径。

---

## Layout

```
Light Stats/
├── LightStatsApp.swift              # @main, Settings scene
├── AppDelegate.swift                # NSStatusItem, core monitoring, RuntimeFeatureRegistry bootstrap
├── AppDelegate+AppEvents.swift      # Workspace, display, cleaning-mode, and file-panel event forwarding
├── AppDelegate+Termination.swift    # Instant-quit + update-replace handoff
├── PopoverPanelController.swift     # KeyablePanel lifecycle, outside-click/resignKey dismiss, sheet safety, close diagnostics
├── PanelAnchor.swift                # Popover attached under status item vs at pointer
├── StatusBarRunnerCoordinator.swift # Optional second status item: animated runner driven by live load
├── SettingsWindowOpener.swift       # One way into Settings, optionally on a given category
├── WindowManagementCoordinator.swift # Self-contained RuntimeFeature owning optional window management
├── WindowManagementCoordinator+Menu.swift # Menu-bar window-control status item
├── WindowManagementCoordinator+Snap.swift # Shortcuts, gestures, drag snapping, footprint preview, island, Dock click
├── WindowManagementCoordinator+Preview.swift # Thumbnails, Dock hover previews, ⌘Tab switcher
├── OptionalRuntimeFeatures.swift    # RuntimeFeature adapters (scroll, find mouse, input source, cleanup hotkey, Finder, keep awake, DDC)
├── Models/                          # Pure data structs; no logic, no imports
│   ├── CPUInfo.swift
│   ├── GPUInfo.swift
│   ├── DiskInfo.swift
│   ├── NetworkInfo.swift
│   ├── ProxyInfo.swift
│   ├── BatteryInfo.swift
│   ├── TopProcess.swift             # CPU ranking row (collector lives in Services)
│   ├── BackgroundOwnerSection.swift # Background row members grouped under their owner
│   ├── AIProvider.swift             # Usage provider id; display names are localized keys
│   ├── UsageWindow.swift            # Window label + pool + used percent
│   ├── UsageWindowLabel.swift       # Language-neutral window label token
│   ├── AIUsageWindowPicker.swift      # nearestReset header + expanded detail windows
│   ├── UsageBalance.swift           # Prepaid remaining amount (DeepSeek / OpenRouter)
│   ├── CredentialSource.swift       # localDiscovered / apiToken / ideDatabase
│   ├── HealthScore.swift            # Dimension sub-scores + final 0–100
│   ├── AppTheme.swift               # Product preset ID (glass/film/bar/noir/dataPaper)
│   ├── FindMouseTriggerKey.swift    # User-recorded shortcut for Find My Mouse
│   ├── PresentationCursorStyle.swift # The five presentation-cursor colourways (atlas + hotspot)
│   ├── PanelHotKey.swift            # Global shortcut that summons Cleanup at the pointer
│   ├── StatusBarRunner.swift        # Runner descriptor, catalog document, per-runner configuration
│   ├── InputSourceOption.swift      # Selectable input source id + display name
│   ├── LicensePayload.swift         # Signed activation-code payload + Feature enum
│   ├── WindowSnapAction.swift       # Snap action shared by hotkeys, gestures, menu bar
│   ├── WindowSnapHotKey.swift       # Global shortcut: key code + modifiers → target
│   ├── WindowSnapKeyCode.swift      # Carbon key codes + modifier masks as plain numbers
│   ├── SnapGestureZone.swift        # Where a swipe must start (titlebar / pointer)
│   ├── SnapTarget.swift             # action | normalized region — the engine's whole vocabulary
│   ├── SnapNormalizedRect.swift     # 0–1 rect, top-left origin (y down) — one convention
│   ├── SnapSegment.swift            # One tile of a layout
│   ├── SnapLayout.swift             # Named arrangement of tiles (data, not classes)
│   ├── SnapLayoutCatalog.swift      # The built-in presets
│   ├── SnapSavedPlacement.swift     # A region the user kept from the grid selector
│   ├── SnapGridSelection.swift      # 8×8 drag-selection state + rect math
│   ├── SnapMargins.swift            # Gap rule for the geometry; product value is always zero
│   ├── SnapEdgeOwner.swift          # Who owns drag-to-edge: our engine or macOS
│   ├── SnapZone.swift               # Edge/corner vocabulary + its tile
│   ├── SnapZoneConfiguration.swift  # What the pointer can trigger while dragging
│   ├── SnapIslandConfiguration.swift # Island geometry + activation band
│   ├── SnapIslandMetrics.swift      # Island chrome constants + tile palettes
│   ├── SnapIslandState.swift        # collapsed | open, and the motion between them
│   ├── SnapMotion.swift             # show | expand | collapse | hide | resize
│   ├── SnapTiming.swift             # spring / curve, plus the reduced-motion timeline
│   ├── SnapScreenGeometry.swift     # One display in Accessibility space
│   ├── SnapWindowCandidate.swift    # The value the eligibility rules judge
│   ├── SnapShortcut.swift           # User-recorded shortcut → SnapTarget
│   ├── WindowVisibilityCommand.swift # Hide others / hide all / restore (no AX needed)
│   ├── SnapConfiguration.swift      # All window-snap preferences, one JSON value
│   ├── WindowPreviewItem.swift      # One window, as every preview surface needs it
│   ├── CoreType.swift
│   ├── AppGroup.swift
│   ├── StatusBarNetworkColorStyle.swift # traffic up/down pair kept; status-bar path gated off
│   ├── MetricTrends.swift           # Per-metric rising/falling/steady trend
│   ├── ReleaseInfo.swift            # SemanticVersion + GitHub Release JSON
│   ├── PermissionPane.swift         # A Privacy pane: deep link, name key, Settings owner names
│   ├── PermissionGuideDockSide.swift # Which side of the Settings window the guide card rests on
│   └── PermissionGuideFlight.swift  # The guide card's two endpoints + duration (sampling is in Services)
├── Services/                        # System data collection; no View/ViewModel imports
│   ├── PowerService.swift           # IOKit battery + SMC sensors
│   ├── DiagnosticLogService.swift   # Always-on structured fault journal (schema v3)
│   ├── DiagnosticReportService.swift # User-exported support ZIP + fresh hardware probes
│   ├── PerformanceLogService.swift  # Separate opt-in product resource recording
│   ├── ActivationPolicyService.swift # Dock/⌘Tab while one of our real windows is open
│   ├── RuntimeFeatureRegistry.swift # Optional subsystem lifecycle, RuntimeFeatureHealth, ref-counted suspension, workspace/display fan-out
│   ├── ProcessService.swift         # Native footprint sampling + identity-checked process control
│   ├── ProcessSampler.swift         # All-PID footprint snapshot; unavailable is never RSS
│   ├── ProcessArgumentReader.swift  # KERN_PROCARGS2 argv reader & display hints for interpreters
│   ├── ProcessStats.swift           # CPU ranking via system ps (setuid coverage)
│   ├── ChildProcessDisplayPolicy.swift # Member label + order for an expanded app row
│   ├── BackgroundOwnerPolicy.swift  # Installed app behind a process no running app claims
│   ├── LaunchdJobRegistry.swift     # Installed launchd jobs: program path → job label
│   ├── MemoryInfo.swift             # host_statistics64 + pressure/swap collection
│   ├── MemoryUsagePolicy.swift      # Anonymous - purgeable + wired + physical compressor
│   ├── ExitNodeService.swift        # Geo-IP exit-node (actor)
│   ├── DiskIOService.swift          # IOKit disk IO counters
│   ├── HealthScoreService.swift     # Pure static compute(): 0–100 pressure score
│   ├── ProxyDetector.swift          # System proxy + env + tunnel detection
│   ├── ClaudeUsageService.swift     # Claude Code API usage
│   ├── CodexUsageService.swift      # Codex CLI usage
│   ├── AntigravityUsageService.swift # Antigravity CLI quota (Keychain grant + quota summary)
│   ├── DeepSeekUsageService.swift   # Official /user/balance
│   ├── GrokUsageService.swift       # ~/.grok/auth.json + CLI billing
│   ├── ZAIUsageService.swift        # GLM Coding Plan quota
│   ├── MiniMaxUsageService.swift    # Token Plan remains
│   ├── OpenRouterUsageService.swift # Prepaid credit balance
│   ├── WarpUsageService.swift       # GraphQL request-limit credits
│   ├── TraeUsageService.swift       # Trae CN credit pool
│   ├── OpenCodeGoUsageService.swift # OpenCode Go zen usage API
│   ├── CursorUsageService.swift     # Cursor dashboard RPC (GetCurrentPeriodUsage)
│   ├── CursorSafeStorage.swift      # Electron safeStorage decrypt for the Cursor session
│   ├── KimiUsageService.swift       # Kimi Code /coding/v1/usages (weekly + 5h)
│   ├── QoderUsageService.swift      # qoder.com/.cn big-model credits (session cookie)
│   ├── MiMoUsageService.swift       # Xiaomi MiMo console balance + Token Plan
│   ├── UpdateService.swift          # R2 channel marker → download → verify → install (GitHub fallback)
│   ├── UpdateWindowGeometry.swift   # The update window's height, pinned after hosting replaces it
│   ├── LicenseCodec.swift           # Base32 + activation-code wire format (mirrored by script/license-tool)
│   ├── LicenseValidator.swift       # Offline Ed25519 signature validation (embedded public key)
│   ├── KeyboardLockEventPolicy.swift # Pure pass-through vs swallow event mask for cleaning mode
│   ├── KeyboardLockService.swift    # Dedicated-thread HID + session CGEventTap (cleaning mode)
│   ├── ScrollDirectionService.swift # CGEventTap scroll-direction reversal (opt-in)
│   ├── FindMouseService.swift       # Shared modifier tap: double=find mouse, triple=presentation pointer
│   ├── DefaultInputSourceService.swift # Force one input source after each app activation (opt-in)
│   ├── BackgroundCursorControl.swift # Private grant: lets a background app hide the cursor
│   ├── PresentationCursorAtlas.swift # Sprite-atlas grid, key times, 48-frame decode, thumbnails
│   ├── PresentationCursorGeometry.swift # Cell pixels → points, and the window origin on the hotspot
│   ├── PresentationPointerService.swift # Animated diamond cursor overlay; hides the real pointer
│   ├── StatusBarRunnerCatalog.swift # Sprite strip → playback frames, tints, localized names
│   ├── RunnerSpeedPolicy.swift     # Load → playback rate; the only runner speed convention
│   ├── WindowSnappingService.swift  # Orchestration: resolve, filter, keep history, delegate
│   ├── WindowPlacementEngine.swift  # The only place that writes another app's frame
│   ├── WindowSnapHistory.swift      # Per-window restore point + whether it is still valid
│   ├── WindowFrameResolver.swift    # AX → AX-window → WindowServer → window-list chain
│   ├── WindowServerInventory.swift  # CGWindowList snapshot (no permission needed)
│   ├── AXCommandQueue.swift         # One serial queue for every Accessibility call
│   ├── ScreenGeometryProvider.swift # The only Cocoa ↔ Accessibility conversion + screen cache
│   ├── WindowSnapGeometry.swift     # Pure placement math + Accessibility ↔ Cocoa flip
│   ├── SnapGridGeometry.swift       # Normalized rect → screen rect, and the gap rule
│   ├── SnapZonePolicy.swift         # Pure pointer → edge/corner/island decision
│   ├── SnapIslandPolicy.swift       # Pure island geometry, activation, tile hit-testing
│   ├── SnapIslandLayout.swift       # Island's internal geometry (shared by view and controller)
│   ├── SnapAnimationCurve.swift     # Pure spring/curve sampling
│   ├── SnapAnimationPlan.swift      # A transition as a value the tests can sample
│   ├── SnapAnimationDriver.swift    # Timer-driven per-frame interpolation
│   ├── ReduceMotionPreference.swift # Reads the system Reduce Motion switch
│   ├── SceneAnimationPolicy.swift   # Hidden window / lightFlow → pause a scene timeline
│   ├── FanRotationPolicy.swift      # rpm → revolutions/s; the only fan speed convention
│   ├── FanHardwarePolicy.swift      # noFanKeys → hide fan surfaces; read failures stay visible
│   ├── BatteryHardwarePolicy.swift  # no internal battery → hide battery surfaces
│   ├── CleanupPinnedGroupPolicy.swift # Cleanup pinned batch-quit group: keys, partition, plan
│   ├── CleanupDragPhysics.swift     # Fixed-timestep spring physics, rubber-band, velocity tracking
│   ├── ProcessTerminationPolicy.swift # Graceful-quit polling and orphaned-child cleanup policy
│   ├── AppWindowPolicy.swift        # Which of our own windows are "real app" windows
│   ├── SnapWindowEligibility.swift  # Three-layer "is this a real window" filter
│   ├── SnapConfigurationBox.swift   # Lock-guarded config for the tap and AX threads
│   ├── SnapConflictDetector.swift   # Other running window managers
│   ├── WindowVisibilityService.swift # Confirms hide/unhide state; persists identity-checked undo
│   ├── WindowMinimizeService.swift  # AX minimize/restore: AXMinimized → minimize button → retry wave
│   ├── DockClickPolicy.swift        # Pure Dock-click decision + the click-vs-drag gesture
│   ├── DockClickService.swift       # Dock click → put that app's windows away, click again to restore
│   ├── DragShakeDetector.swift      # Pure Aero-Shake gesture recogniser
│   ├── ShakeVisibilityPolicy.swift  # Shake toggles: hide others, or undo that hide
│   ├── WindowListService.swift      # Enumerate/focus/minimize/close an app's windows
│   ├── SnapWindowPreviewPolicy.swift # Gate on the preview group: hidden + inert until finished
│   ├── WindowPreviewIndex.swift     # Cached app→windows snapshot for the ⌘Tab tap
│   ├── WindowThumbnailService.swift # ScreenCaptureKit captures + bounded cache
│   ├── ScreenRecordingPermission.swift # TCC preflight/request + the restart state
│   ├── DockGeometry.swift           # Pure Dock band + preview panel placement
│   ├── DockHoverMonitorService.swift # Polls the pointer, resolves the Dock icon (Shape C)
│   ├── AppSwitcherService.swift     # Active ⌘Tab event tap (Shape C)
│   ├── AppSwitcherSession.swift     # Pure switcher selection + MRU ordering
│   ├── AppSwitcherLayout.swift      # Pure panel/card sizing for both preview surfaces
│   ├── ApplicationActivationTracker.swift # MRU order (lock-protected; read by the tap thread)
│   ├── WindowGestureTargeting.swift # Point → window/zone resolution + control guard
│   ├── NativeWindowTilingService.swift # Presses macOS' own Window-menu tiling items
│   ├── SystemWindowTilingSetting.swift # Writes macOS' half of the gesture handover
│   ├── WindowSnapPreviewService.swift # Footprint overlay with geometry interpolation
│   ├── WindowSnapHotKeyService.swift # Global snap hotkeys (opt-in)
│   ├── PanelHotKeyService.swift     # Carbon hotkey: Cleanup panel at the pointer (opt-in, no AX)
│   ├── TitlebarGestureService.swift # Titlebar swipe-to-snap (CGEventTap, opt-in)
│   ├── WindowDragMonitorService.swift # Drag-to-edge: mouse CGEventTap (opt-in)
│   ├── AccessibilityPermission.swift # Shared AXIsProcessTrusted check + prompt
│   ├── LaunchAtLoginService.swift   # SMAppService login-item registration
│   ├── KeepAwakeService.swift       # IOPMAssertion + AC clamshell virtual display (opt-in, default off)
│   ├── PageRateService.swift        # vm_statistics64 swap page rate (nonisolated)
│   ├── SMCInfo.swift                # SMC temperature + fan
│   ├── CLIBinaryResolver.swift      # which/path for AI CLIs
│   ├── FinderMenuHostService.swift  # Host-side FinderSync IPC + dispatch
│   ├── FinderMenuFileService.swift  # New file, templates, copy/move
│   ├── FinderMenuSystemService.swift # Hide items, reveal hidden files
│   ├── FinderMenuTerminalService.swift # Open in terminal / configured app
│   ├── PermissionGuideGeometry.swift # Pure flight sampling + dock placement for the guide card
│   ├── SystemSettingsWindowTracker.swift # CGWindowList: find + follow the System Settings window
│   ├── AppBundleDropSource.swift    # Which bundle the guide's drag may hand over
│   ├── TCCGrantWatcher.swift        # The guide's poll clock; decisions are values
│   ├── TCCGrantSignal.swift         # What one poll noticed, before the final grant read
│   ├── TCCGrantResult.swift         # granted | finishedInSettings | timedOut, and the resolve table
│   ├── TCCGrantWatchState.swift     # Pure "has the user finished in Settings?" hysteresis
│   ├── DisplayControl/              # Opt-in DDC hardware brightness (Apple Silicon)
│   └── AIUsage/                     # Shared AI-usage fetch helpers
│       ├── UsageProviding.swift     # Compile-time provider protocol
│       ├── UsageProviderRegistry.swift
│       ├── UsageHTTPClient.swift
│       ├── AIUsageCircuitBreakerPolicy.swift # Per-provider staleness and failure-isolation circuit breaker
│       ├── JSONValueReader.swift    # Loose number/date reads shared by providers
│       ├── PTYProbe.swift           # Reusable PTY capture engine (Claude/Codex CLI scrape)
│       ├── KeychainCredentialReader.swift # `security` CLI Keychain read (no auth dialog)
│       ├── KeychainCredentialWriter.swift # `security -i` write; secret on stdin
│       ├── LocalAuthFileReader.swift
│       └── UsageWarmupService.swift # Headless CLI send to keep the usage window warm
├── ViewModels/                      # @Observable / ObservableObject; @MainActor for UI
│   ├── SystemMonitor.swift          # Timer → collect → publish SystemSnapshot
│   ├── SettingsManager.swift        # UserDefaults-backed preferences
│   ├── AIUsageMonitor.swift         # Provider-registry polling coordinator
│   ├── AIUsageCatalog.swift         # View-facing provider rows
│   ├── AIUsageCredentialStore.swift # API token Keychain facade
│   ├── UsageWarmupManager.swift     # Opt-in fixed-interval keep-alive ping for Claude/Codex
│   ├── AppMemoryManager.swift       # Process list + cleanup state
│   ├── CleanupDragController.swift  # 1:1 drag tracking, velocity transfer, spring settling for Cleanup
│   ├── SnapIslandViewModel.swift    # Island view state: layouts, hover, open progress
│   ├── LocalizationManager.swift    # Language change broadcast
│   ├── SystemAppFilter.swift        # Apple-signed app exclusion list
│   ├── CleaningModeViewModel.swift  # 60s countdown + keyboard lock
│   ├── FindMouseCoordinator.swift   # Settings → FindMouseService wiring (opt-in)
│   ├── DefaultInputSourceCoordinator.swift # Settings → DefaultInputSourceService wiring (opt-in)
│   ├── SystemWindowTilingSettings.swift # Reads the system's switches back for the warning
│   ├── FinderMenuConfigStore.swift  # Finder menu prefs in the app group
│   ├── DisplayControlManager.swift  # Opt-in brightness lifecycle
│   ├── PerformanceRecordingManager.swift # 48h product-resource session
│   ├── LicenseManager.swift         # License state: validate stored code, activate/deactivate
│   ├── PermissionGuideCenter.swift  # Drag-to-grant guide: pane → flight → dock → watch the grant
│   ├── PermissionGuideCardState.swift # What the guide card draws, mutated by the flight
│   └── UpdateManager.swift          # Update UI state machine
├── Views/                           # SwiftUI panels/settings; AppKit for menu bar
│   ├── StatusBar/
│   │   ├── StatusBarView.swift
│   │   ├── StatusBarRunnerLayer.swift      # Frames on a CAKeyframeAnimation layer, no per-frame SwiftUI
│   │   └── RunnerMetricMenuPickerView.swift # Metric chips inside the runner's right-click menu
│   ├── Popover/
│   │   ├── PopoverContentView.swift       # Tab root
│   │   ├── OverviewTabView.swift
│   │   ├── CleanupTabView.swift
│   │   ├── DebugSnapshot.swift
│   │   └── Components/
│   │       ├── AppRowView.swift
│   │       ├── CleanupDragOverlayRow.swift # Floating lifted row + frame keys for Cleanup drag
│   │       ├── ProcessDetailRowView.swift  # One member line of an expanded app row
│   │       ├── AIUsageCard.swift
│   │       ├── Sparkline.swift             # SwiftUI trend mini-chart
│   │       ├── SpinningFanIcon.swift       # Fan icon; rotation runs on a Core Animation layer
│   │       ├── FanIconLayerView.swift      # Layer-hosted fan: no per-frame SwiftUI work
│   │       ├── TabButton.swift
│   │       ├── VisualEffectView.swift      # NSViewRepresentable blur
│   │       └── ColorExtensions.swift
│   ├── Settings/SettingsView.swift
│   ├── Settings/StatusBarRunnerSettingsView.swift # Runner catalog, preview stage, behavior controls
│   ├── Settings/FindMouseSettingsSection.swift
│   ├── Settings/PresentationCursorStylePicker.swift # Colourway thumbnails, chosen by looking
│   ├── Settings/CleanupPanelHotKeySettingsSection.swift
│   ├── Settings/WindowManagementSettingsSection.swift
│   ├── Settings/SnapShortcutSettingsSection.swift # One recorder row per action + custom bindings
│   ├── Settings/SnapLayoutSettingsSection.swift   # Layout list, saved positions
│   ├── Settings/SnapGridSelectorView.swift        # 8×8 drag selector
│   ├── Settings/SnapExclusionSettingsSection.swift # Restricted list + user exclusions
│   ├── Settings/SnapWindowPreviewSettingsSection.swift # Thumbnails / Dock / ⌘Tab + TCC state (hidden for now)
│   ├── Settings/SnapDockClickSettingsSection.swift # Dock click collapse toggle
│   ├── Settings/KeyComboRecorder.swift            # Shared Carbon key-combo recorder
│   ├── Settings/DefaultInputSourceSettingsSection.swift
│   ├── Settings/FinderMenuActionsSection.swift
│   ├── Settings/FinderMenuTemplatesSection.swift
│   ├── Settings/ActivationSection.swift
│   ├── Theme/                           # ThemeDefinition + Background Host/Router/Optical CALayer
│   ├── Permission/
│   │   ├── PermissionAlertCenter.swift    # Themed AX permission panel (borderless)
│   │   ├── PermissionGuideCardView.swift  # The guide card: sentence, arrow, draggable icon
│   │   ├── PermissionGuideWindow.swift    # Non-activating panel flown by frame sampling
│   │   └── DragAppIconView.swift          # NSDraggingSource handing over exactly one file URL
│   ├── About/AboutView.swift
│   ├── WindowPreview/               # Shared by the Dock preview and ⌘Tab
│   │   ├── PreviewOverlayWindow.swift     # NSPanel that may overlap the Dock/menu bar
│   │   ├── WindowThumbnailView.swift      # Picture, or a titled stand-in
│   │   └── WindowPreviewCard.swift        # One window card, selected state included
│   ├── DockPreview/
│   │   ├── DockPreviewController.swift
│   │   └── DockPreviewView.swift
│   ├── AppSwitcher/
│   │   ├── AppSwitcherController.swift
│   │   └── AppSwitcherView.swift
│   ├── SnapIsland/
│   │   ├── SnapIslandView.swift           # Layout chips + segment grid
│   │   ├── SnapIslandText.swift           # Resolves localized layout/segment names
│   │   ├── SnapIslandWindow.swift         # NSPanel that may overlap the menu bar
│   │   └── SnapIslandController.swift     # Island state machine, animation, drop resolution
│   ├── CleaningMode/
│   │   ├── CleaningModeOverlayController.swift
│   │   └── CleaningModeOverlayView.swift
│   ├── Toast/ToastCenter.swift            # Transient toast notifications
│   └── Update/UpdateWindowView.swift
├── Utilities/
│   ├── AXElementReader.swift        # Stateless reads over an AXUIElement
│   ├── PanelPointerPlacement.swift  # Pointer → panel origin, clamped to visible frame
│   ├── ByteFormatter.swift          # Stateless byte/rate formatting
│   ├── MetricHistory.swift          # Ring buffer of recent samples (sparklines)
│   ├── SVGIcon.swift                # Template-tinted bundle SVG
│   └── WindowSnapIconProvider.swift # SF Symbol icons for snap actions
└── Resources/
    ├── Icons/                       # Metric SVG outlines
    ├── Cursors/                     # Presentation-cursor sprite atlas (+ its attribution)
    ├── Runners/                     # Runner sprite strips + catalog JSON (script/sync-runners.py)
    ├── Themes/                      # Cycles optical bases, caustics, and grain (script/generate_theme_optics.py)
    ├── FinderBlank.docx/.xlsx/.pptx # Minimal OOXML blanks (script/generate_finder_templates.py)
    ├── en.lproj/Localizable.strings
    ├── zh-Hans.lproj/Localizable.strings
    ├── ja.lproj/Localizable.strings
    └── ko.lproj/Localizable.strings
```

Repo-root companions: `FinderMenu/` (shared models + IPC) and `FinderMenuExtension/` (FinderSync).
Optional subsystems register with `RuntimeFeatureRegistry` (`WindowManagementCoordinator` plus its
`+Menu`/`+Snap`/`+Preview` extensions, and the adapters in `OptionalRuntimeFeatures.swift`) while
`PopoverPanelController` owns the popover panel, keeping `AppDelegate` focused on core monitoring
and status-item chrome.

Dependency direction:

```
Views → ViewModels → Services → Models
         Utilities ↗
```

- Models import nothing from the app.
- Services import Models; forbidden from importing ViewModels or Views.
- ViewModels import Services and Models.
- Views import ViewModels and Models.
- Utilities are stateless, know nothing about the app, imported anywhere.

## Layer Contracts

### Models

```swift
// Every model is a Sendable struct. No methods beyond computed formatting.
struct CPUInfo: Sendable {
    var usage: Double            // 0–100
    var cores: Int
    var loadAverage: LoadAverage
    var perCoreUsage: [Double]
}
```

One type per file. File name matches the primary type. No `@Published`, no Combine.
A Model is a snapshot, not a state machine. It never imports Services, ViewModels, or Views.

### Services

Two shapes, chosen by concurrency need:

```swift
// Shape A: nonisolated — pure computation or fast synchronous syscall.
// Caller runs it on its own actor/queue.
nonisolated final class PageRateService: @unchecked Sendable {
    func sample() -> Double { /* vm_statistics64 */ }
}
// Also valid: an enum with static functions (HealthScoreService).

// Shape B: actor — mutable cached state or network calls.
// Serialises access without manual locks.
actor ExitNodeService {
    private var cache: ProxyInfo?
    func detect() async -> ProxyInfo { /* HTTP geo-IP, cache-miss → fetch */ }
}

// Shape C: @MainActor lifecycle service — owns a CGEventTap / AX session with
// explicit start()/stop(). Used by every opt-in "extra tool" so its RuntimeFeature can
// install the tap only when its switch is on and tear it down the moment it is off.
@MainActor final class ScrollDirectionService: ScrollReversing {
    private(set) var isRunning: Bool
    func start() -> Bool   // returns false if Accessibility permission is missing
    func stop()
}
```

Services return Model types. They never return View types or ObservableObject conformances.
They are forbidden from importing ViewModels or Views.

**Shape C — event-tap services.** `ScrollDirectionService`, `WindowSnapHotKeyService`,
`TitlebarGestureService`, `WindowDragMonitorService`, `AppSwitcherService`,
`FindMouseService`, and `KeyboardLockService` each own a `CGEventTap` (or an Accessibility session
via `WindowSnappingService`) behind a `start()/stop()` lifecycle.
`DockHoverMonitorService` is the same shape built on a 30 Hz pointer poll instead of a tap —
see below. They are the only services that
hold OS-level taps. The owning `RuntimeFeature` (`WindowManagementCoordinator` for the window
group; the adapters in `OptionalRuntimeFeatures.swift` for scrolling and Find My Mouse —
coordinated via `RuntimeFeatureRegistry` — and `CleaningModeViewModel` for the keyboard lock)
starts the tap when its switch turns on (`windowManagementEnabled`, `scrollReverse*`,
`findMouseEnabled`, or cleaning-mode activation) and calls `stop()` immediately when it turns off.
`start()` returns `false` when Accessibility permission is
missing — the caller keeps the switch on, retries on `didBecomeActive`, and the Settings page
carries a persistent notice rather than firing a modal at an unrelated moment.

`SnapIslandController` is the same shape without a tap: a `@MainActor` `start…/stop…` lifecycle
over one `NSPanel`, owned by `WindowManagementCoordinator` and torn down the moment window
management is switched off.

`PresentationPointerService` is also the same shape without a tap, but it is the one opt-in tool
with a **global** side effect: the window server draws the cursor above every window level, so the
diamond can only *replace* the pointer while `CGDisplayHideCursor` hides the real one. That hide is
a session-wide counter — every hide is paired with a show on every stop path, and the service also
stops on session end (`sessionDidResignActive`, display sleep) so a hidden cursor never outlives the
session that drew its replacement. Hiding also needs `BackgroundCursorControl`: a never-activating
menu-bar app's `CGDisplayHideCursor` is a silent no-op (it still returns `.success`), so the
`SetsCursorInBackground` connection property is the only thing that makes the real pointer disappear
at all. When its symbols cannot be resolved the pointer degrades to "overlay rides on top of the
system arrow" rather than breaking, which is the only reason the call is wrapped at all. The hidden
state is also re-asserted as the pointer moves (a show/hide pair, so the count never drifts): the
window server can hand cursor control to the Dock or to a window edge's resize cursor, and the arrow
otherwise stays back long after that owner let go.

The colourway is a real preference (`settings.presentationCursorStyle`, chosen in the settings row
from five thumbnails, because picking a pointer by reading its name is the wrong control). Adding a
colourway is an atlas under `Resources/Cursors/`, a `PresentationCursorStyle` case with that style's
`热点_128像素`, and a name in all four `Localizable.strings`; nothing else hard-codes a style.

**Two taps now listen to the mouse.** `WindowDragMonitorService` watches left mouse down / drag /
up to detect that a *window* is being moved. It proves that by the only signal that is actually
reliable — the window's own frame moved while its size did not — so text selection, resizing, and
plain clicks are excluded without needing a titlebar heuristic at all. Edges and corners are
decided from the pointer (already in the event, so no Accessibility call per event); the only AX
work is resolving the dragged window once and sampling its frame at ~15 Hz, both on
`AXCommandQueue`.

`DefaultInputSourceService` is the same shape minus the tap: a `@MainActor` `start()/stop()`
service that owns an `NSWorkspace.didActivateApplicationNotification` observer instead of a
`CGEventTap`, gated by `defaultInputSourceEnabled`. It does not need Accessibility
permission — `TISSelectInputSource` is unprivileged. Its only decision rule lives in the pure
`DefaultInputSourcePolicy`: **correct drift only inside a 1.2 s window after an app activation**, so a
deliberate `Ctrl+Space` outside that window (and any secure-input field) is left alone.

**Shake visibility is confirmed from state, not AppKit's request return.** On macOS 26, both
`NSRunningApplication.hide()` and `unhide()` can return false while changing visibility. The service
serializes requests on the main actor and observes `isHidden` after yielding to the run loop.
Only previously visible targets belong to our undo; pre-existing user hides never do. Failed
restores remain retryable. Undo persists under `Application Support/Light Stats/WindowVisibility`
with PID plus BSD start time, and is reconciled against live processes before the next command.
Disabling window management clears ownership without revealing applications. Unit tests inject
application snapshots and request outcomes; they never manipulate live applications.

**Window management places windows itself; the system is an opt-in accelerator.**
`WindowPlacementEngine` writes `AXPosition`/`AXSize` directly, and it is the only code in the app
that moves another app's window. This inverted a previous contract, and the reason is measured
rather than aesthetic: the system's tiling menu item reports success for a window it then does not
move when the target app is not frontmost, the outcome cannot be read back until its animation
settles (~600 ms), and it has no command at all for thirds, custom layouts, gaps, or display
moves. Pressing the item is not a preference either: it follows the owner —
`SnapConfiguration.prefersNativeTiling` is derived from `edgeOwner == .system`
(`NativeWindowTilingService`, matched by `AXIdentifier` — `_zoomLeft:`, `_zoomFill:`, … — never by
localized title), and `confirmNativePlacement` still waits out the animation and falls back to the
engine. It can only ever govern shortcut- and menu-driven snaps, because a drag resolves to a
`.region` target and the system has no command for a rectangle — which is why the standalone "let
macOS place the window" switch was folded into the ownership choice instead of fixed. Windows are
never left unrestorable on either path: `WindowSnapHistory` records the pre-snap rectangle *before*
the branch, and refuses a restore once something else has moved the window since.

Geometry has exactly one source of truth per shape. `SnapTarget` maps to a rectangle through
`SnapGridGeometry` (normalized layouts) or `WindowSnapGeometry.regionFrame` (fixed actions), and both
apply the same gap rule: inset the whole area by the outer margin first, then split the inner gap
across whichever tile edges are interior. The gap is a product constant, not a preference — every
placement site passes `SnapMargins.zero`. The preview overlay, the island
tiles, and the engine all call into those two functions, which is why what the user aims at is what
the window becomes.

Accessibility ↔ Cocoa conversion happens in exactly one place, `ScreenGeometryProvider`, whose
reference height must be the **primary** display's `maxY` — the topmost display shifts every frame
by its own height and breaks snapping on secondary displays only. Its screen snapshot is cached and
invalidated by `didChangeScreenParametersNotification`, because the drag pipeline asks for the
screen under the pointer up to sixty times a second.

**Every Accessibility call goes through `AXCommandQueue`.** Accessibility is effectively serial per
application, and a read that lands mid-write returns a frame from halfway through a previous move.
`WindowFrameResolver.frame` and `WindowPlacementEngine` are the two entry points, and both are
written so a nested call runs inline instead of deadlocking.

**`AXEnhancedUserInterface` has to be off for the duration of a write, and that is the whole reason
real applications used to ignore us.** While the flag is on, an app accepts `AXSize` and silently
keeps its old size: the position lands, the size does not, so the window ends up in a different shape
in a different place — or does not move at all. The flag is not exotic here, it is ours:
`WindowFrameResolver.enableEnhancedUserInterface` switches it on so Electron and Java window trees can
be read, and it was never switched off again. Measured with everything else identical, on Finder and
Grok Bot: with the flag on, the same four writes left `0,230 787x704` and `0,552 1201x950`; with it
off, both landed exactly on `0,30 1504x1662`. `WindowPlacementEngine.apply` therefore suspends the flag
around every write and restores it afterwards, which is also what Rectangle (open source, and the
reason the flag's effect is known at all) does around every adjustment.

**A write is verified by reading the frame back, never by the write returning success.** `apply` writes
size, position, size — macOS enforces sizes that fit the current display, so a window moving between
displays needs the size re-asserted after it moves — then reads the frame and repeats within
`writeAttempts`, stopping early when two readings agree with each other but not with the target, which
means the window clamps its own size and further writes cannot move it.

**A window that does not exercise any of this is not evidence.** TextEdit accepts every form of the
write, so verifying this subsystem against a scratch editor proves nothing about Finder, Chrome, or any
Electron app — which is exactly how the flag survived this long. `script/verify-window-snap.sh` discovers
running apps and tests edge regions at configurable drag speeds through `script/ax-probe.sh`. App and
region filters come from command-line arguments; every restoration is checked by reading the frame.

**The island exposes every layout as directly droppable tiles.** `SnapIslandLayout.tiles` and
`hit` share the same projected rectangles; there is no separate layout-selection step. The panel
keeps its expanded frame while a top-centred reveal mask animates from the compact strip. Tile
coordinates stay fixed during that reveal. One animation plan carries opacity and reveal progress,
including collapse on exit. `SnapLayoutProjection` scales actual screen placements and their gaps
uniformly for the live island, layout thumbnails, and interactive Settings desktop.

Drag release is delivered as one main-actor callback using the actual mouse-up point. The island
owns releases inside its frame, including gaps that cancel; outside it, edge targeting resumes.
Generation checks discard frame reads and queued callbacks from an earlier drag. Only one AX frame
sample may be outstanding, with a 30 Hz ceiling. WindowServer preview enumeration never occupies
the drag/placement AX queue. Normal nested AX queue access runs inline without logging an error.

`SnapEdgeRegionCatalog` owns the edge map: compact corner quarters; upper/middle/lower bands on
both sides; five bottom destinations (left third, left two thirds, centre third, right two thirds,
right third); and the top edge/island. `SnapZonePolicy` applies a six-point boundary hysteresis.
Preview and mouse-up both use the retained result, so jitter cannot make the committed tile differ
from the one being shown. The exact band thresholds are local tuning based on the supplied video,
not claimed to be lifted from another product's constants.

The 8×8 editor supports multiple non-overlapping regions, moving, resizing, deleting, undo, editing
saved layouts, pin ordering, and saved positions with direct shortcut recording. Region rectangles
remain normalized with top-left origin. Labels stay concise; the interactive preview explains the
gesture. Close/quit actions have no default shortcuts and use normal application close/terminate
requests, preserving the target application's unsaved-document prompts.

**The whole preview group is currently hidden, and the gate is the only thing to flip.** Thumbnails,
the Dock hover preview, and ⌘Tab are not finished, so `SnapWindowPreviewPolicy.isAvailable` is
`false`: `SnapWindowPreviewSettingsSection` draws nothing, and `syncWindowPreviewPipeline` never
starts the Dock poll or the ⌘Tab tap. Hiding the rows alone would not be enough — the Dock preview
and ⌘Tab both default to on, so an unfinished surface would keep running with the switch unreachable,
and ⌘Tab takes a system gesture away while it does. Stored preferences are left untouched, so a user
who had a surface on gets it back when it ships.

`SnapLayoutSettingsSection.showsEditor` hides the 8×8 layout editor the same way, but it is a
**visibility** switch only — the layouts, pinning, ordering, saved placements, the island's tiles,
and placement are untouched. The controls that only feed the editor (a layout card, a saved placement,
and the context menu's edit item) stop responding instead of loading an editor nobody can see.

**Screen Recording buys exactly one thing: pixels.** Window titles, positions, and stacking all
come from Accessibility and `CGWindowList` and need no permission — which is why the menu bar's
window list works for everyone. `WindowThumbnailService` is the only consumer of
`ScreenRecordingKit`, it sits behind its own `isWindowThumbnailsEnabled` switch, and it is entered
only when that switch is on. With the switch off, or the permission refused, every preview surface
still works and renders a titled placeholder — the features do not exist-or-vanish with a
permission, they change resolution.

`ScreenRecordingPermission` models **three** states, not two. `CGPreflightScreenCaptureAccess()` is
cached for the life of the process, so a user who grants the permission in System Settings keeps
reading `false` until the app restarts.
`ScreenRecordingAuthorization.resolve(isGranted:hasRequestedThisSession:)` is the rule, it is
tested, and `requiresRestart` is what turns "nothing happens" into a button that relaunches the app
(only after the replacement instance actually starts — a relaunch that fails must not leave the
user with no app at all).

**⌘Tab is the one system gesture this app takes away, and the code is shaped by that.** The tap is
**active** (`.defaultTap`, `.headInsertEventTap`), because suppressing the system switcher is the
whole point; a listen-only tap would show two panels. The safety rules are not negotiable:

- nothing is swallowed unless a session actually started — an empty provider, or one whose windows
  are all filtered out, passes the event through and the system switcher appears as usual;
- any key that is not Tab / Shift-Tab / arrows / Escape ends the session and is passed through, so
  ⌘Q while the switcher is open still quits the frontmost application;
- the session commits on Command *release* (`flagsChanged`), matching the muscle memory, and Escape
  cancels;
- `stop()` cancels any open session, so switching the feature off can never leave a stolen keyboard.

The tap answers "what can I switch to?" **inside the event callback**, so it never touches
Accessibility or the main actor: `WindowPreviewIndex` keeps a lock-protected WindowServer snapshot
refreshed off the AX queue. AX elements are resolved only when acting on a selected window.
`ApplicationActivationTracker` supplies the MRU order. Enumeration in the callback would block the
tap, and a slow tap is one macOS disables. The first Tab selects the previous application exactly
once; reverse Tab selects the final application. Scrollable rows keep every selected window visible.

**The Dock preview polls the pointer rather than tapping `mouseMoved`.** A move-event tap fires on
every pixel of travel — thousands of events a second to answer a question that changes at human
speed. A 30 Hz poll reaches for Accessibility only when the pointer is inside the Dock's own
rectangle; an unchanged pointer reuses the probe for 250 ms. It resolves the hovered icon through
`AXApplicationDockItem` rather than by arithmetic
against an icon grid, which magnification, spacers, stacks, and folders all break. The panel hands
its frame back to the monitor (`previewFrame`) so that travelling from the icon into the panel —
which is how a card gets clicked — does not read as leaving the Dock. A 180 ms entry delay avoids
flashing while crossing icons; a 250 ms exit grace covers the gap between icon and preview.
`DockGeometry` is pure, and
covers the case a visible-frame calculation cannot: an auto-hidden Dock reserves no space at all —
which is why the Dock click and the hover probe both gate on `proximityBand` before they touch
Accessibility.

**The Dock click is the one gesture macOS leaves unfinished, and only that half is implemented.**
Clicking a background app's Dock icon already activates it and brings its minimized windows back, so
`DockClickService` does nothing there; the click it acts on is the frontmost app's own icon, which the
system leaves doing nothing. The decision is two facts read at mouse-down
(`wasFrontmost && hasCollapsibleWindows` → minimize; a set this feature minimized with windows still
minimized → restore; otherwise pass), because the Dock changes the world while it handles the click.
It is a passive `NSEvent` monitor — no tap, nothing swallowed, no permission of its own — and it is
judged as a click only if the button comes *up* within 6 pt and 0.6 s, since the Dock's icon drag
starts on exactly the same mouse-down. **Its first test is arithmetic and has to be a superset of the
Dock.** An auto-hidden Dock reserves nothing, so a band taken from the visible-frame difference is
zero — and a zero band rejects every click before the Dock is ever asked anything, which is how this
feature spent its first weeks doing nothing at all. `DockGeometry.proximityBand` is
`max(reserved band, 192 pt)` along the Dock's edge instead, which also covers a magnified tile drawn
above the plate the Dock reports; the `AXUIElementCopyElementAtPosition` hit test that follows stays
the authoritative answer. Windows are minimized by `WindowMinimizeService` (`AXMinimized`, then the
window's own `AXMinimizeButton`, then one retry wave, because a window that is mid-animation accepts
the write and stays put), and the collapsed set is remembered by title plus
`ProcessIdentity` so a reused pid cannot restore the wrong windows. The move-exclusion list is
deliberately *not* consulted: it exists for actions that break a media player, and minimizing is the
reversible action the yellow button performs. See `docs/dock-click-collapse.md`.

**The preview surfaces enumerate windows with Accessibility first.** `WindowListService`
reads the application's `AXWindows` list and filters it through the same three-layer
`SnapWindowEligibility` every other surface uses; that is the only layer that can tell a real window
from the WindowServer's furniture (measured on this machine: Chrome publishes nine layer-0 windows
and two real ones, WeChat nine and one, Fork six and one, and almost every AppKit application carries
an untitled 500×500 offscreen window no user has ever seen). `WindowPreviewMerge` then *adds* the
WindowServer windows Accessibility does not account for and that name themselves — Tencent's clients
and Swing applications publish a partial (or empty) list, WeChat's own main window among the missing
ones — because an untitled layer-0 window is indistinguishable from a shadow, a full-width screen
strip, or an offscreen render surface. A supplement must also be one the user can reach: **on screen**,
or an off-screen window sharing its rectangle with a window Accessibility does list (a hidden window
tab, which reports the showing tab's frame). Without that rule an application's never-shown windows
became cards — measured, IINA pre-creates a titled 600×432 window per installed plugin
(`io.iina.opensub`, `io.iina.user-script`) and leaves it ordered out forever, so a freshly opened IINA
offered three Dock preview cards for its one window. A window only the WindowServer knows cannot be raised
directly, so `WindowListService.reveal` presses the application's matching tab button when the window
is a hidden native tab — Fork's other repositories, Safari's other tabs — and otherwise activates the
application. Both routes are title-matched, and a window
that names itself is never matched to a different window by its frame alone: every tab of a natively
tabbed window reports the frame of the tab that happens to be showing, so geometry alone would bring
the document the user is *not* asking for forward.

**The preview panel is one panel, not one per icon.** Moving along the Dock replaces the contents of
the panel that is already on screen — the frame moves and resizes on a 0.22 s ease-out while the strip
cross-fades over 0.16 s — instead of dismissing and re-showing it, which is what made travelling along
the Dock blink. `DockHoverPolicy` owns the two dwell timings (60 ms starts that icon's thumbnail
captures, 180 ms shows it) and is the only place that decides; an icon change is deliberately *not* an
exit, and `DockPreviewRetention`'s 250 ms grace still owns dismissal. A first appearance grows out of
the icon it belongs to (`DockGeometry.appearanceStartFrame`) rather than fading in over the icon's own
label.

**Titlebar swipes are a heuristic, and the code says so.** A window's titlebar is not an
Accessibility concept — `AXTitlebar` and `AXTitleUIElement` are nil on AppKit and Electron
windows alike — so `WindowGestureTargeting` measures the band from where the system placed the
window's traffic lights and refuses a gesture that starts on a control the app itself reacts to
(`AXButton`, `AXTabGroup`, …; `AXScrollArea`/`AXGroup` are deliberately not controls, since
Electron reports its whole web content as those). Holding **Fn** switches the gesture to
`SnapGestureZone.pointer`, which skips both tests and acts on the window under the cursor — the
only way to reach apps that draw their own titlebar. **Up and down need Fn too.** A trackpad's
vertical scroll and its downward flick are the same event stream, so no threshold separates them:
measured over eight days, every one of the 103 gestures that reached a commit was vertical —
maximize and minimize, never a half — which is the signature of scrolling, not of a swipe. Feed the
momentum tail in as well and an ordinary scroll keeps accumulating after the fingers have left, which
is how scrolling tiled windows. So momentum phases are never input, and left/right (which nothing in
a titlebar consumes) is the only direction that commits without Fn. Rationale, measurements, and the
alternatives that were rejected are in `docs/window-titlebar-gesture-research.md`.

**Drag-to-edge has exactly one owner, and it is a choice.** Light Stats implements the same
gesture macOS does, so the two cannot both be live: both act on the same mouse-up, whichever
finishes last wins, and the result is indistinguishable from a bug. The earlier design exposed
macOS' two raw switches next to our own, which asked the user to reason about two implementations
of one gesture — so it is one value now, `SnapConfiguration.edgeOwner` (`SnapEdgeOwner`), shown as
one control. It covers the whole gesture, sides and menu bar together: the system tiles the top
edge as well, and owning one and not the other just moves the race.

`SystemWindowTilingSetting.reconcile` mirrors the choice onto `com.apple.WindowManager` — both
switches at once, `false` for us and `true` for macOS — and writes only on a **transition**, tracked
by a non-preference key, so a user who turns the system's switch back on by hand keeps it and
`WindowManagementDetail` reports the conflict with a one-click fix instead of reverting them on the
next unrelated toggle. `SnapConfiguration.effectiveZones` returns `.disabled` for `.system`, which
makes every zone arm nothing in one place: no preview, no island, no second writer at drop time. The
drag monitor still runs for shake-to-hide, which is a different gesture.

**What a drag commits is decided where the window's frame is read, not from a sample.** Proving the
gesture moved a window means reading the window, and that read is an Accessibility round trip at
~30 Hz — so a flick that reaches the edge and releases inside one sample interval has no reading at
all. Requiring one before the drop discarded exactly the gesture users make most, silently, with no
diagnostic beyond a `dragResolved` line. `WindowDragState.initialFrame` is therefore carried to the
drop, and `WindowPlacementEngine` refuses the placement when the window still stands there
(`unmoved`) — the same proof, made at a read that path already performs. A frame sample is now only
ever a *hint*: it drives the live preview, and an observed resize vetoes the drop.

Both directions of that handover can be broken by hand in System Settings, and both are reported
rather than left as a gesture that quietly does nothing: `conflictsWithLightStats` for a system copy
we did not expect, `isSystemOwnershipIntact` for a system copy that has been switched off while
macOS is the owner. Before macOS 15 there is no second implementation, so
`SystemWindowTilingSetting.isAvailable` hides the choice and the zone rows are shown
unconditionally — offering "macOS" on a machine with no system tiling would let the user pick a
side that does not exist.

The gap is not a preference and never will be again: `SnapConfiguration` no longer carries one,
`SnapMargins` survives only as the geometry's gap rule, and every placement site passes `.zero`, so
our placements and the system's cannot disagree about spacing.

### ViewModels

```swift
// Shape A: @Observable (Swift 6) — published snapshots consumed by SwiftUI views.
@Observable
final class SystemMonitor {
    var snapshot: SystemSnapshot
    func startMonitoring(interval: TimeInterval) { /* Timer → collect → publish */ }
}

// Shape B: ObservableObject — shared singletons where @Published + didSet
// drives UserDefaults persistence or property-observer side effects.
final class SettingsManager: ObservableObject {
    @Published var refreshRate: RefreshRate { didSet { save(refreshRate, for: .refreshRate) } }
    static let shared = SettingsManager()
}
```

- `SystemMonitor` owns the sampling loop. It calls Services, assembles a `SystemSnapshot`.
- `SettingsManager` is the single source of truth for all user preferences.
- `@MainActor` on any ViewModel that manages UI windows (`CleaningModeViewModel`, `UpdateManager`,
  `PermissionGuideCenter`).
- `AppMemoryManager` is `ObservableObject` (predates `@Observable`; uses `@Published` observers for process-list mutations).

### Views

```swift
struct OverviewTabView: View {
    @Environment(SystemMonitor.self) var monitor  // injected, never created locally
    var body: some View { /* read monitor.snapshot */ }
}
```

Views receive ViewModels via `@Environment` or `@ObservedObject`. They never instantiate
Services directly — `Views → ViewModels → Services`.

SwiftUI for panels and settings. AppKit (`NSViewRepresentable`, `NSHostingView`) for the
menu bar status item. `CleaningModeOverlayController` and `SnapIslandController` are the only
View-layer classes that own `NSWindow` instances (bridges, not view models); the permission
guide's panel is owned one layer up, by the `PermissionGuideCenter` view model.

**The app is a menu-bar citizen only while it has no real window.** `LSUIElement = YES` is static,
so without a runtime switch nothing of ours could ever be reached from ⌘Tab, shown in the Dock, or
restored after being covered — the Settings window is ordinary in every way except that macOS has
been told the app has no windows at all. `ActivationPolicyService` therefore follows the windows:
`.regular` while one passes `AppWindowPolicy`, `.accessory` again when none does. The predicate is
what keeps this from putting a Dock icon under the user's cursor: the popover, the island, the
previews, the toast and the presentation cursor are all panels above `.normal` level, the cleaning
overlay is borderless, and a miniaturised window still counts because its thumbnail is still in the
Dock. This is the ordinary arrangement — most menu-bar utilities switch policy the same way, which
is why their preferences window behaves like a preferences window.

Two View-layer classes own windows, and both are bridges rather than view models:
`CleaningModeOverlayController` (per-screen full-screen overlays) and `SnapIslandController` (the
layout island's `NSPanel` plus its animation driver). `PermissionGuideCenter` is the one view
model that owns a window of its own: `PermissionGuideWindow` is a borderless non-activating
`NSPanel` flown by frame sampling, because the card must sit beside System Settings without
taking activation away from the drag it is asking for. `WindowSnapPreviewService` also owns a window
but stays in Services, because `TitlebarGestureService` and `WindowDragMonitorService` drive it
directly and Services may not import Views. Views may call the stateless `nonisolated` geometry and
policy enums (`SnapIslandLayout`, `SnapGridGeometry`, `SnapWindowEligibility`,
`SnapConflictDetector`) — those are pure functions with no lifecycle; they never instantiate a
stateful service.

`ThemeDefinition` is the only product composition table: each `AppTheme` fixes its UI tokens,
`BackgroundSceneID`, and layout. `BackgroundHost` owns only sizing, clipping, window context,
and disabled hit testing; `BackgroundSceneRouter` creates the selected Scene with a structural
`@ViewBuilder` switch. System Glass, Sun Gold, Ink Night, and Data Paper own their
rendering independently. Dynamic Scenes expose typed code-side configurations for flow, motion,
grain, veil, and named light-field layers; Data Paper has its own static Canvas configuration
and does not consume those effects.
Shared tools are opt-in, not a common rendering pipeline.
`ThemeLayout` is injected separately from `UITokens` and is the only runtime layout truth.

**Per-frame animation is gated on visibility, explicitly.** `panel.orderOut(nil)` does not stop a
`TimelineView` inside the panel: the hosting view stays, every tick re-marks it for layout, and the
closed popover kept re-rendering its whole view tree at display rate (measured: 45–75% of one core,
the main thread 36% inside `NSWindow layoutIfNeeded`, with the panel and all its windows offscreen).
`SceneAnimationPolicy.isPaused(lightFlow:pauseThreshold:isVisible:)` is the only place that decides,
`BackgroundHost(isVisible:)` carries `SystemMonitor.popoverVisible` in from the popover root, and the
fan icon (`FanIconLayerView` → `FanAnimationLayer`) rotates on a Core Animation layer rather than a
timeline, so a visible panel costs no per-frame SwiftUI work either.

**The runner is a second status item, not a mode of the first one.** `StatusBarRunnerCoordinator`
is a `RuntimeFeature` that owns its own `NSStatusItem` and exists only while
`statusBarRunnerEnabled` is on: switching it off removes the item rather than blanking it, and the
main status item keeps its own click target and menu. Frames come from one sprite strip decoded once
by `StatusBarRunnerCatalog` and handed to `StatusBarRunnerLayer`, which plays them with a
`CAKeyframeAnimation` — the same reasoning as the fan, because a timeline in the menu bar would run
whether or not anything is watching. `RunnerSpeedPolicy` is the only place that turns a metric into a
speed, and it is what makes the runner stop: zero speed under Reduce Motion, zero while the Mac is
asleep. One `StatusBarRunnerConfiguration` holds both the chosen runner and the metric that drives it,
so the runner and its speed response are never stored apart. The status item's window
is handed to `PopoverPanelController` through `additionalStatusItemWindowsProvider`, so clicking the
runner counts as clicking our own chrome and does not dismiss the panel the click just opened.

## Concurrency

| Concern | Mechanism | Why |
|---------|-----------|-----|
| UI-bound state | `@MainActor` | SwiftUI observes on main; AppKit renders on main |
| Published snapshots | `@Observable` (Swift 6) | Compiler-enforced observation, no `objectWillChange` |
| UserDefaults prefs | `ObservableObject` + `@Published` | `didSet` writes to UserDefaults; Combine-compatible |
| Cached network results | `actor` | Serialises mutable cache access; no locks |
| Sync syscalls | `nonisolated` class or `enum` | Caller runs on own actor; no isolation needed |
| Fire-and-forget | `Task { }` | Scoped to owning actor context |
| Detached work | `Task.detached { }` | Must not inherit caller's actor isolation |

No blocking waits inside async contexts. No `DispatchQueue` for new code — use Swift Concurrency.

## Configuration

`SettingsManager` is the single `UserDefaults` facade. Adding a preference:

```
1. Add a Key case
2. Add a @Published property with didSet { save(value, for: .key) }
3. Initialise from UserDefaults in init()
4. Add the UI control in SettingsView
5. Add the key to all four Localizable.strings files
```

AI usage provider enable flags are the one exception: they use `settings.aiMonitor.<id>.enabled` via `isAIProviderEnabled` / `setAIProviderEnabled`. Do not add a Key case per vendor. Tokens go to Keychain (`KeychainCredentialWriter`), never UserDefaults.

Refresh rate is `RefreshRate` enum with raw `TimeInterval`: `low = 5s`, `medium = 2s`, `high = 1s`.

Health score dimension toggles: `healthInclude{CPU,Memory,Load,Temperature,GPU,Power}`,
all default `true`, assembled into `HealthScoreService.DimensionToggles` and passed
through `SystemMonitor.collect(...)` → `compute(...)`. `Power` is hardware-chosen: battery
on laptops, disk I/O on desktops. All-off → `HealthScore.perfect` (100).

## Health Score

`HealthScoreService.compute(...)` is a pure static function. Inputs: raw sensor readings +
optional `DimensionToggles`. Output: `HealthScore` with per-dimension sub-scores and a
smoothed 0–100 total.

### What it measures

Pressure, not capacity. "Is this Mac sluggish right now?" A machine with high RAM
utilisation but normal memory pressure stays near 100. A machine at 50% CPU with swap
thrashing drops hard.

Disk usage % was deliberately removed — it is a slow-moving capacity alert, not a
responsiveness signal. Memory uses pressure level + swap ratio, not usage %, because
Apple Silicon compresses inactive pages: "30 GB used on a 32 GB Mac" is often fine
when pressure stays normal and swap is near zero.

### Dimensions

| Dimension | Weight | Signal | Score curve |
|-----------|-------:|--------|-------------|
| `cpu` | 25 | usage % | ≤50→100, 50–85→linear 100→60, 85+→linear 60→0 |
| `memory` | 30 | min(pressure score, swap%RAM score) | pressure: normal=100, warning=55, critical=15. swap%RAM: ≤2%→100, 2–10%→linear 100→60, 10–25%→linear 60→0 |
| `load` | 8 | LoadAvg(1m) ÷ core count | ≤0.7→100, 0.7–1.0→linear 100→60, 1.0–2.0→linear 60→0 (weight deliberately low: macOS LoadAvg counts I/O-blocked threads, often inflated when idle) |
| `temperature` | 20 | min(SMC temp score, thermal state score) | temp ≤60→100, 60–85→linear 100→60, 85+→linear 60→0. thermal: nominal=100, fair=80, serious=45, critical=10 |
| `gpu` | 15 | utilisation % | ≤70→100, 70–90→linear 100→60, 90+→linear 60→0 |
| `power` | 10 | battery charge (laptop) or disk I/O MB/s (desktop) | on AC=100. discharge≥40%→100, <20%→0. diskIO: ≤50→100, 150→60, 300→0 |

Weights are relative: absent dimensions (sensor missing, or toggled off) drop out and
the remainder renormalises. All-off → 100.

### Algorithm

1. Per-dimension sub-score via piecewise-linear interpolation.
2. Weighted average: `raw = Σ(score_d × weight_d) / Σ(weight_d)`.
3. Bottleneck cap: a single saturated performance dimension causes visible lag even if
   others are fine. Performance set = `{cpu, memory, load, temperature, gpu}`. `power`
   is excluded — battery/diskIO is not a lag source. `total = min(raw, worstPerformanceScore + 25)`.
4. EMA smoothing: `α = 0.35` (new sample 35%). Prevents jitter.
5. `PageRateService.sample()` provides real-time swap page rate (MB/s) as a companion
   signal to the swap-occupancy ratio in the memory dimension.

Thermal throttling enters via `ProcessInfo.thermalState`, folded into the temperature
dimension. `thermalState` is always readable (unlike SMC, which requires an IOKit bridge),
so the temperature dimension is always present.

### Grades

90–100 excellent · 75–89 good · 60–74 fair · 40–59 poor · <40 critical

## Process and Memory Collection

Application totals use footprint for every sampled process, never an RSS fallback or a top-N
refinement threshold. Missing readings remain unavailable: show a known subtotal with `≥`, or `—`
when no reading is known. Termination rechecks PID plus BSD start time before every action and
again after waits. Parent-chain attribution alone never grants termination rights.

CPU ranking retains system `ps`: its setuid privileges provide system-process coverage that
ordinary libproc calls cannot reproduce. The memory sampler is native and demand driven.
System used RAM is non-purgeable anonymous memory + wired + physical compressor storage;
active/inactive are not ownership categories. `free_count` already includes speculative pages.
See `docs/process-memory-collection.md` for the evidence, limitations and regression coverage.

An expanded row lists every sampled member of its group, the owning process first: that is the
process the row's count and close button refer to, so leaving it out made the detail list one short
of the count. A background process that no running application claims is attributed through
*installed* applications instead, which is why a helper shows up under the product it belongs to
rather than under its executable. Two sources are offered in order: the bundle the process lives in,
then the label of the launchd job that starts it (`LaunchdJobRegistry` scans the three install
directories, gated on their modification dates, and never indexes a shared interpreter —
`/bin/bash` belongs to one job, and every shell on the machine would otherwise carry that job's
name). `BackgroundOwnerPolicy` asks about the identifier as-is and then with each trailing role
(`…mac.helper`, `…chargelimiter.daemon`) removed, because a job label names a role as well as a
product, while the process's own bundle is the stronger evidence. Members with no installed owner
stay together under one unattributed section, and the background row stays a single row: a section
labels processes, it is not another closable application.

## Cleaning Mode

Locks the keyboard for 60 seconds so the user can wipe the keyboard without spurious input.

```
CleaningModeViewModel (@MainActor, ObservableObject)
 ├── KeyboardLockService: dedicated-thread HID + session CGEventTap swallows keys/gestures/NX_SYSDEFINED
 ├── Timer: 60s → auto-exit (decoupled from tap health, 1s watchdog re-enables tap)
 └── CleaningModeOverlayController: key-capable full-screen NSWindow + local monitor + presentationOptions
      └── CleaningModeOverlayView: icon + countdown + "End" button (mouse-only exit)
```

Entry: `CleaningModeViewModel.shared.activate()`. Requires Accessibility permission
(`kAXTrustedCheckOptionPrompt`). Starts tap + timer + overlays simultaneously.

Safety: the countdown timer is decoupled from the `CGEventTap`. If the tap fails
silently, the timer still fires and exits. The user can never get stuck. The "End"
button is the only manual exit — keyboard is fully suppressed.

## Diagnostics vs Performance Recording

These are separate systems and must never share storage or exports:

- `DiagnosticLogService` is the always-on fault journal. Events are never discarded by severity.
  Continuous metrics are time-throttled; probe and capability records write on first observation,
  every state change, and a sparse heartbeat. Collector absence must include a stable `reasonCode`,
  source, stage/candidate evidence where applicable, and must not collapse silently into `nil`.
- `DiagnosticReportService` creates a user-initiated ZIP containing environment context, fresh
  hardware probes, relevant non-secret settings, a readable digest of the journal, and the bounded
  journal itself. It excludes product performance recordings and never includes serial numbers,
  credentials, usernames, or raw home paths. Diagnostics retain 7 days with a 50 MB total cap.
  The package is self-describing: `manifest.json` declares the report schema, the retention/rate
  policy, the excluded categories, and the copied journal files (bytes + excluded lines);
  `summary.json` carries per-file coverage plus counts by level/category/action and the probe
  reason distribution; `sessions.json` lists one entry per app launch (version, build, launch
  uptime) so reboots and restarts are readable without parsing the journal. Capability probes
  report a reason code alongside every value, and the fan separates `noFanKeys` (fanless machine)
  from `fanKeysUnreadable` (keys present but unreadable — a regression). High-frequency events use
  `DiagnosticLogService.recordThrottled`: the first occurrence writes immediately, later ones fold
  into at most one record per interval carrying `suppressedCount`.
- `PerformanceLogService` records only this app's CPU, memory, wakeup, disk, and companion system
  load metrics during the explicit 48-hour performance session. It writes under `Performance
  Recordings`, uses its own schema/lifecycle, retains 14 days, and is not a user-behavior log.

## Auto-Update

Self-updater. Checks the Cloudflare R2 channel marker (falling back to
GitHub Releases), downloads the DMG, verifies it cryptographically (R2 channel also checks
the SHA-256 sum), replaces the running app via a detached shell script after exit.

```
UpdateManager (@MainActor, ObservableObject)
 ├── phase: idle → checking → downloading(pct) → installing → idle
 └── UpdateService (actor)
      ├── check(): GET download.onecat.dev/latest-{stable,beta}.json → GitHub Releases fallback
      ├── download(): stream DMG to temp file; R2 channel verifies .sha256; report progress
      ├── verify(): three-stage gate — all must pass
      │   ├── codesign --verify --deep          (signature valid)
      │   ├── spctl --assess --verbose           (notarised)
      │   └── codesign -dv → TeamIdentifier      (matches QZZ878S3NS)
      └── install(): stage verified app → launch UpdateInstallerService → terminate app
```

Any verification failure → reject update, surface error, offer the target release's download page.
Bundle ID and version must also match the running product and selected release. Reject read-only,
translocated, or unwritable destinations before downloading. Only one install may run at a time.

`UpdateInstallerService` waits for the old PID to exit; timeout aborts replacement. It copies to a
unique hidden sibling, renames the old bundle to a backup, then moves the new bundle into place.
Every move/open failure is checked and rollback is attempted. These are separate renames, not an
atomic exchange. The backup survives until the new app confirms its version on launch.

`UpdateAttemptService` stores the source/target versions, stage, and installer result locally under
`Application Support/Light Stats/Updates`. Startup consumes this receipt even with automatic checks
off: failures show a persistent recovery window; confirmed success shows the installed version.
A file lock passes from the app to the installer's stdin and lives until the installer exits;
recovery waits for this lock before consuming files, and a pending result blocks another install.
A hidden recovery backup cannot be used as a new installation destination.
Results enter the bounded diagnostic journal; local bundle/backup paths are never exported.

The update window has an AppKit-owned stable frame and no `.preferredContentSize` sizing option:
macOS 26 can abort during content-driven window layout. Existing clients that crash before launching
the installer require a one-time manual installation; a new package cannot repair the running old updater.
`UpdateManager` checks remotely at startup only when opted in; manual checks remain available.

## Style

### Hard rules

- **No `print()` / `NSLog()`.** Use `os.Logger`. Includes `#Preview` blocks. SwiftLint:
  `no_print` = warning, `no_nslog` = error.
- **No force-unwrap (`!`)** unless trivially provable with a comment.
- **`guard let` over `if let`** for early exits.
- **`var x: Type?`** not `var x: Type? = nil`.
- **`for x in xs where cond {}`** not `for x in xs { if cond {} }`.
- **`x += 1`** not `x = x + 1`.
- **No `let _ = someOptional`** — use `!= nil`.
- **One type per file.** Tightly coupled private helpers excepted.
- **File structure:** imports → type declaration → properties → init → methods → extensions.
- **No content plates.** Instrument chrome sits on the scene. Do not wrap sections, rows,
  or the popover body in a filled card / smoked glass / reading plate to fix contrast —
  any `AppTheme`, not just Neon. Contrast is ink vs the scene. Tab tracks, wells, and
  hover washes are not section cards. Neon `surfaceFill` stays `.clear`.
- **Content owns the visual hierarchy.** Health, live metrics, status, and trends must read
  before navigation chrome. Tab tracks, selected states, toolbar controls, wells, and hover
  washes must never become the panel's darkest, brightest, most saturated, or highest-contrast
  region. Express selection with restrained type weight, a light wash, or a fine indicator —
  never a dominant filled control that competes with instrument data.

### Lint thresholds

CI runs `swiftlint lint --strict`. Every warning is a hard error. The numbers below are the
real `warning` thresholds in `.swiftlint.yml` (each has a higher hard `error` ceiling). They
are deliberately loose — several files already exceed the stricter limits an earlier draft
documented, so tightening them is deferred (it would require splitting oversized files first).

| Rule | warning | error |
|------|--------:|------:|
| `line_length` | 140 (comments, URLs exempt) | 200 |
| `function_body_length` | 90 lines | 120 |
| `file_length` | 800 lines | 1000 |
| `type_body_length` | 500 lines | 600 |
| `cyclomatic_complexity` | 16 | 20 |
| `function_parameter_count` | 10 | 15 |
| `large_tuple` | 4 members | 6 |
| `nesting` (type level) | 3 levels | — |
| `identifier_name` | ≥2 chars (`id`/`x`/`y`/`i` + a few syscall/JSON field names excluded) | — |
| `type_name` | ≥3 chars | — |

`force_cast` / `force_try` are `warning`. Opt-in rules include `unowned_variable_capture`
(prefer `weak` over `unowned` in captures) — note the rule name; `unowned_guard` is **not** a
real SwiftLint rule and must never be re-added.

Local command: `swiftlint lint --strict && swiftlint --fix --strict && swiftlint lint --strict`.
`--fix` handles trailing whitespace, redundant optional init, etc.; line-length and complexity
must be fixed by hand.

### AppKit focus rings

SwiftUI's `.focusEffectDisabled()` does not suppress AppKit-native focus rings on
`NSSwitch`, `NSSegmentedControl`, `NSButton`. Apply `.focusable(false)` to the root
container of each window/popover — it propagates to all descendants.

```swift
ScrollView { ... }.focusable(false)   // Settings root
VStack { ... }.focusable(false)        // Popover root
```

## Localization

Four languages: en, zh-Hans, ja, ko.

User-facing strings: `String(localized:)` or `NSLocalizedString`. Adding a key means
updating all four `Resources/<lang>.lproj/Localizable.strings`. Coverage check:
`./script/validate_localization.sh`. `LocalizationManager` broadcasts language changes so
views reload.

### Localization principles

- **Native expression over literal translation.** Each language must read naturally according
  to macOS conventions (Apple HIG terminology) and platform culture. Never perform word-for-word
  gloss or mechanical translation.
- **Match the source's conciseness.** A short term stays a short term in every language.
  Never expand a term into a sentence or long phrase — e.g. 「右键菜单」is
  `Right-Click Menu` / `右クリックメニュー` / `우클릭 메뉴`, not "Finder Right-Click Menu".
- **No defensive or apologetic engineer copy.** Hints and descriptions explain the feature's value
  and user action directly. Do not leak internal engineering monologues, complaints about hardware/OS
  limitations, or implementation mechanics (e.g. event taps, AX APIs).
- **No over-translation.** Don't add unnecessary qualifiers. Clarification goes in a separate
  `*.hint` / description string, never inside the label itself.

## Build

```bash
# Local run: build the SAME signed Release that ships — same Developer ID, same
# entitlements, same bundle id — and put it in /Applications, then open it. No DMG,
# no notarization, no release. This is the local test install, not a debug build.
# Same TCC identity as the installed production app (Accessibility, Finder Sync, etc.),
# so permissions are never re-granted. Version comes from git like the release does:
# off a tag it is <lastTag>-dev.<commitsAhead>.
# Run it when a change needs to be seen running: UI tweaks, visual verification, or
# after finishing a complete feature. Skip it for pure logic, refactors,
# copy/localization, or doc edits — those don't need a launch.
./script/local-run.sh

# Release DMG (no install)
./script/build.sh
```

Force-quit before relaunching: `pkill -9 -x "Light Stats"` (`./script/local-run.sh` does this for you when you do need to launch).

**Version number is tag-driven; the pbxproj value is not.** Release version is the git tag:
`release.yml` parses `vX.Y.Z` → passes `VERSION` to `script/build.sh` → `MARKETING_VERSION=$VERSION` override →
the DMG and the About page show the tag version. The hardcoded `MARKETING_VERSION = 1.0.2` in
`project.pbxproj` is an **intentional fallback for a plain `xcodebuild` that does not go through
`script/build.sh`**. It deliberately does not track tags and does not affect releases or
`local-run.sh` — leave it as-is, it is not a stale-version bug.

A local build that is *not* exactly on a tag is versioned `<lastTag>-dev.<commitsAhead>` — plus
`.dirty` when the working tree is dirty — for example `1.9.4-dev.4`, taken from
`git describe --tags --long`. Never a fixed placeholder such as `1.0.0-dev`: that sorts below the
pbxproj fallback (`1.0.2`) and below every released version, and both pkd and LaunchServices
compare versions when they pick which copy of a bundle to use.

### CI

| Workflow | Trigger | Action |
|----------|---------|--------|
| `quality.yml` | Reusable (`workflow_call`) | Parallel SwiftLint, localization, and XCTest gates |
| `build.yml` | Main push / PR / manual | Reuse quality gates, then package an unsigned DMG artifact |
| `deploy.yml` | Website change on main / manual | Build and deploy GitHub Pages independently of app CI |
| `release.yml` | `v*` tags | Validate SemVer/main ancestry, reuse quality gates, sign + notarise + verify, publish GitHub Release, upload DMG to R2 |

**GitHub Pages serves `website/` and nothing else** — `website/index.html`, `website/screenshots/`,
and `website/light-stats-readme.mp4`, which is the whole landing page. `docs/` holds internal notes
and is never published; anything that must not be downloadable does not belong in `website/`.

Release ordering is mandatory: `prepare + quality` → `notarize` → `publish`. Release notes may run
in parallel with quality/notarization, but the final GitHub Release depends on both. Apple signing
secrets are scoped to the `notarize` job; `contents: write` is scoped to `publish` only.
R2 permalinks stay on separate channels and must not end in `.dmg`: `https://download.onecat.dev/stable`
(final) and `https://download.onecat.dev/beta` (prerelease). Each 302s to `Light-Stats-<version>.dmg`.
A permalink that itself ends in `.dmg` is saved without a version. In-app updates read the R2
channel marker first (`latest-stable.json` / `latest-beta.json`) and fall back to GitHub Releases.

### Tests

```bash
./script/test.sh                                                     # 全部单元测试
./script/test.sh -only-testing:LightStatsTests/HealthScoreServiceTests
```

用这个脚本，不要裸跑 `xcodebuild test`。测试会把 Debug 版 App 构建到 DerivedData 当
`TEST_HOST`，它内嵌的 `FinderMenuExtension.appex` 带着同一个 bundle id，会被 pkd 注册；
而 Debug 版的版本号取的是 pbxproj 里写死的 fallback（`1.0.2`），比本地 Release 包的
`1.0.0-dev` 还高——系统里于是同时存在多份同名插件，Finder 右键菜单可能落到错误的那一份
（本项目实际被这个坑过）。脚本跑完会自动注销 `/Applications` 以外的同名注册。

The `LightStatsTests` unit-test target is wired into the project on the shared `Light Stats`
scheme (regenerate with `ruby script/add_test_target.rb` if the pbxproj is rebuilt). Tests host
in the app target via `TEST_HOST`; `LightStatsTests/` is a synchronized folder group, so new
`.swift` / fixture files are picked up automatically.

#### Test policy — logic only, never UI

- **No UI tests, ever.** Do not host windows, `NSHostingView`, panels, overlays, or layers in
  XCTest; do not render offscreen and dump PNGs; do not drive live Finder, move a real window
  through Accessibility, or switch the system input source. `XCUIApplication` is out too.
- **Every piece of logic gets a unit test.** Parsers, scoring curves, policy/decision seams,
  serialization, scheduling, capacity/eviction, plan tables, value-holding state — anything that
  is a pure function, a value transform, or a value-holding type is testable and must be tested.
  "It runs" is not the bar.
- **After writing logic, write the test that proves it matches the requirement** — the one that
  fails when the *behaviour* regresses, not merely when the code throws. The failure text should
  name the product rule that broke, not just the symbol.
- **Untestable logic is a design smell.** Extract the decision into a pure seam — a policy type,
  a plan/step table, a value transform — as a `nonisolated` type the test target reaches through
  `@testable import Light_Stats`. The thin shell that talks to AppKit may stay untested.
  `FinderMenuCommandRegistry` exists for exactly this reason: it is the tag bookkeeping that used
  to be buried in the extension, where it silently broke every Finder menu click.

Suites:

- `HealthScoreServiceTests` — every scoring-curve knee, weight renormalisation, the bottleneck
  cap (and that `power` is excluded from it), EMA smoothing, grade boundaries.
- `PanelHotKeyTests` / `PanelPointerPlacementTests` — cleanup-shortcut serialization, Carbon
  modifier mapping, and pointer-to-panel clamping (including a panel taller than the screen).
- `SettingsDefaultsTests` — default values on a clean `UserDefaults` suite, via
  `SettingsManager(defaults:)`. (Instances are retained for the process: a fresh
  `@MainActor`-isolated `SettingsManager` deinit trips a Swift Concurrency back-deploy
  double-free on macOS 14.x; the production singleton never deallocates, so this is test-only.)
- `AIUsageParsingTests` — Claude/Codex response parsers against sanitized JSON fixtures
- `AIUsageNewProviderParsingTests` — DeepSeek / Grok / z.ai / MiniMax / Moonshot / OpenRouter / Warp / Trae / Kimi / Qoder / MiMo fixtures
  in `LightStatsTests/Fixtures/` (valid / partial / malformed), plus Cursor's two dashboard bodies:
  a unified account's single weekly window, a legacy account's total-next-to-two-bags month, and the
  plan body being absent. This is the P4 regression net; the parse seams are `internal` so
  `@testable` can reach them.
- `CursorSafeStorageTests` — the `cursor-safe-storage:v1:` envelope round-trips with a fictional
  password (no Cursor, no keychain), a wrong password yields no token, another version or a plaintext
  value is refused before any password is asked for, and decrypted bytes that are not a JWT are dropped
  rather than sent.
- `AntigravityUsageTests` — the `agy` Keychain grant (`go-keyring-base64:` decode, foreign blob,
  missing access token, empty refresh token) and the quota summary collapsing two model groups
  into the panel's 5h / 7d rows, including that the more consumed group wins and a window kind
  the panel has no row for is skipped rather than guessed at.
- `PTYProbeTests` — drives the shared `PTYProbe` capture engine with a synthetic shell
  script (no claude/codex CLI needed): completion predicate, timeout, buffer reset, ANSI
  stripping. The live CLI TUI paths can't run under the test host, so this is their net.
- `FindMouseTriggerTests` — shared modifier sequence: double-tap delay/commit, triple-tap
  cancellation and toggle action, cooldown, reset, and key-code mapping. CGEventTap stays out of XCTest.
- `PresentationCursorTests` — the presentation cursor's asset contract: 48 row-major atlas cells,
  key times that leave the last frame to the loop, the 2.4 s loop, the 64pt render being exactly
  half of the 128px artwork, that every colourway ships its own complete atlas with its hotspot
  inside the cell and its artwork inside the picker's shared preview crop, that the bundled atlas
  really decodes into 48 frames whose colour (not alpha — the pack holds coverage fixed) changes
  over time, a wrong-sized atlas yielding no frames, the style wire format round-tripping, and that
  the window origin puts the arrow tip on the pointer, on the primary display and on one arranged
  above it. Also the background-cursor grant: installed once per process, never retried after a
  failure (the fallback is the foreground-only behaviour, not a broken pointer).
- `FinderMenuCommandRegistryTests` — the tag → command bookkeeping behind the Finder menu: a
  registered tag resolves back to the exact command, tags are unique and monotonic, tags issued
  before a menu rebuild stay resolvable, an unknown tag resolves to nil, and capacity evicts the
  oldest while keeping the newest. Pure data structure — no Finder, no windows.
- `WindowSnapGeometryTests` — placement math for halves/quarters/thirds, the center shrink, the
  titlebar band measured from a window's traffic lights (32/34/46/52pt against a 44pt constant),
  Accessibility ↔ Cocoa flip (including that a wrong reference height shifts a frame by exactly
  the height of the display above the primary), display-to-display transfer clamping, and the
  snap-action → native command mapping.
- `SnapGridGeometryTests` — the gap rule (outer margin first, then half the inner gap on interior
  edges only), that a stacked layout shares one gap on every interior edge, that absurd margins
  degrade to a zero-area rect rather than an inverted one, and the invariant that the fixed-action
  path and the normalized layout path agree to within a thousandth of a point.
- `SnapZonePolicyTests` — every edge and corner, the top edge measured from the *visible* top, the
  island claiming only the centred band, corners winning over edges, each zone's ability to be
  switched off, small overshoot past an edge still counting, and a pointer on another display
  arming nothing.
- `SnapIslandPolicyTests` — collapsed vs expanded geometry (top-pinned, width-capped, height
  clamped), the activation band, chip and segment hit-testing through the same geometry the
  placement uses, and that the gap between two tiles belongs to neither.
- `SnapAnimationCurveTests` — linear/ease-out sampling, critically damped springs staying monotonic
  and bounded, underdamped springs overshooting, duration derived from the decay envelope, plan
  interpolation, hide-only plans keeping their frame, and that Reduce Motion produces a *shorter*
  timeline rather than no transition.
- `AppWindowPolicyTests` — which of the app's own windows count as real ones: a titled window at the
  normal level does, while the popover, the island (above `.normal`), the borderless cleaning overlay,
  a transient save panel, and a closed window do not, and one real window among the chrome is enough.
  This is the rule that decides whether the app is a Dock/⌘Tab citizen.
- `WindowPreviewMergeTests` — which windows an application's preview shows: a titled WindowServer
  window Accessibility never named is offered when it is on screen or is a hidden window tab
  (sharing a listed window's rectangle), and is dropped when it is neither — the measured IINA
  plugin windows, which turned one window into three cards.
- `FanHardwarePolicyTests` — fan surfaces hide only on `noFanKeys`; every read-failure reason stays visible.
- `BatteryHardwarePolicyTests` — battery surfaces hide only when there is no internal battery.
- `CleanupPinnedGroupTests` — member key preference, pin eligibility, drop validation, idempotent insert,
  partition of running members, and the serial batch-quit plan.
- `BackgroundOwnerPolicyTests` — which installed application owns a background process: the
  process's own bundle offered before its job label, each trailing job role removed until an
  identifier resolves, a product identifier that is not shortened further, repeated identifiers
  collapsing to one probe, and a process nothing installed owns staying unattributed.
- `ChildProcessDisplayPolicyTests` — the line an expanded row shows: a nested helper bundle names
  the member while a helper with no bundle of its own is named by its executable, the owner's name
  prefix is dropped only on a whole word, a bare name survives, the pid appears only when two
  members share a label, the tooltip keeps the full path, and the owning process is listed first so
  the detail count matches the row count.
- `LaunchdJobRegistryTests` — the program-path → job-label table over a temporary directory:
  `ProgramArguments[0]` when `Program` is absent, `Program` winning when both are present, shared
  interpreters never indexed, a job without a program skipped, a job installed inside an
  application out of reach, and the rescan happening only when a directory changes.
- `SceneAnimationPolicyTests` / `FanRotationPolicyTests` / `FanAnimationLayerTests` — the panel's
  animation gates: a hidden host pauses the scene timeline even at full lightFlow, the threshold
  keeps the scene's `>=` semantics, rpm maps to revolutions/s with its 3 rev/s cap, and a hidden fan
  layer stops rotating and hides its icon instead of spinning behind an offscreen window.
- `SnapLayoutCatalogTests` — catalog ids resolve and are unique, every tile is inside the screen,
  the built-ins cover the screen exactly once, and the one convention this project picked — top-left
  origin, `y` downward — which any bottom-left JSON would silently mirror.
- `SnapGridSelectionTests` — forward and backward drags producing the same rectangle, clamping,
  containment, and the layout built from a selection.
- `SnapWindowEligibilityTests` — one test per failure each of the three layers prevents: subrole
  whitelist, restricted apps (including the JetBrains prefix), Wine by process name, user
  exclusions, untitled windows, Electron modal widgets, and too-small geometry.
- `SnapConfigurationTests` — JSON round-trip, a value written by an older build decoding with
  defaults for fields it did not know (including a legacy `margins` blob, which is dropped rather
  than kept), shortcut upsert, island-order pruning, dangling region bindings being dropped, the top
  edge falling back to `maximize` when no layout is left, that the ownership choice is what makes
  the zones inert *and* what routes a placement through the system's commands, and that shake-to-hide
  is what keeps the drag monitor alive once macOS owns the edges.
- `WindowSnapHistoryTests` — repeated snaps keeping the *first* restore point, restore refusing
  once someone else moved the window, a stale record being replaced by the window's new position,
  and tolerance for an app that clamps its own frame.
- `SystemWindowTilingTests` — the handover: each owner maps to both of macOS' switches at once,
  the choice is applied on the first launch after it existed, never twice for the same owner,
  a changed owner is applied, and a stored value that no longer parses is treated as unapplied.
  The writer is injected, so the test never touches the machine's real preference domain.
- `SnapMarginsTests` / `SnapTargetCodingTests` / `WindowSnapActionTests` — margin clamping, the
  named (not positional) target wire format, and the action raw values and title keys that a
  recorded shortcut depends on.
- `DockGeometryTests` — the Dock band from the visible-frame difference, the auto-hidden fallback,
  panels above a bottom Dock and beside a side one, sliding inward at a screen corner, that the
  perpendicular axis is never repositioned, and the orientation preference (including an unknown
  value falling back to the bottom).
- `DockClickPolicyTests` — the Dock-click decision (frontmost with windows collapses, a set we
  minimized restores, hand-restored windows collapse again, closed windows are not "restored",
  background apps, full-screen-only apps, windowless apps, our own app, non-Dock apps) and the
  gesture that feeds it: a press-and-release is a click, while travel past 6 pt, a hold past 0.6 s,
  a right click, or a release with no press is not. No real Dock is touched.
- `AppSwitcherSessionTests` — that opening selects the *previous* application, wrapping forward and
  backward, window stepping inside an application, the window selection resetting when the
  application changes, commit returning the selection and ending the session, cancel returning
  nothing, and out-of-range selections being ignored.
- `AppSwitcherKeyTests` — the whole key model: Tab begins without Command and moves with it, arrows
  step windows only mid-session, Escape cancels only mid-session, and every other key passes
  through.
- `ApplicationOrderingTests` — most-recently-used first, unseen applications kept at the end, and no
  application ever dropped.
- `AppSwitcherLayoutTests` — preferred card width for few windows, shrinking rather than overflowing
  for many, an overflow count once shrinking stops helping, the app row's contribution to height,
  and the panel staying inside the screen.
- `ScreenRecordingAuthorizationTests` — the four-state rule, including the case a two-state model
  gets wrong: asked, still not granted, so a restart is required.
- `SnapWindowPreviewPolicyTests` — the shipped gate is off, so no stored preference starts any of the
  three surfaces; with the gate on each surface still needs its own switch, and window management
  still owns the whole group.
- `WindowThumbnailSizingTests` — pixel width clamped so a thumbnail cannot ask for a 6K capture,
  aspect ratio preserved, and extreme ratios clamped rather than producing an absurd capture.
- `WindowVisibilityServiceTests` — false AppKit returns with real state changes, delayed confirmation,
  failed and partial restores retaining undo, consecutive shakes without a shortcut, shared command
  history, persisted undo across relaunch, PID reuse, manual hides, no-op outcomes, and cancellation.
- `DragShakeDetectorTests` — the Aero Shake gesture on a fake clock: one stroke is not a shake,
  three reversals inside the window are, the same three spread out are not, movement smaller than a
  stroke never counts, the cooldown suppresses a continuing gesture but not a later one, reset
  cannot assemble a shake from two drags, and the toggle policy that makes the *second* shake undo
  the first.
- `DefaultInputSourceTests` — the drift-correction window (inside = correct, outside = the
  user's `Ctrl+Space` wins, secure input = never), input-source dedup/sort, the
  unavailable-selection placeholder, the picker merge rules, `start()` refusing without a
  selected target, and a live TIS enumeration guard that non-selectable parent modes stay out of
  the picker. The live switching path is deliberately **not** covered: it needs a real frontmost
  app and it mutates the machine's input source.
- `FinderMenuTemplateTests` — built-in OOXML blanks stay in sync with `script/generate_finder_templates.py`,
  and custom templates store an independent file copy (name/format/contents), not UTF-8 text.
- `FinderMenuFileServiceTests` — new-file names, copy/move destinations, and template instantiation
  against a temporary directory (no live Finder).
- `LicenseValidatorTests` — offline activation codes: golden fixture pins the wire format
  against `script/license-tool`, plus round-trip, tamper/wrong-key/malformed rejection,
  input normalization, unknown-feature tolerance, payload-version guard.
- `LicenseManagerTests` — license state semantics: gift-period installs receive permanent Pro;
  after the paid-release switch, only new installs are locked, while prior gifts persist and invalid codes are rejected.
- `PermissionGuideFlightTests` / `PermissionGuideDockTests` — the drag-to-grant card's numbers: the
ease-in-out meeting at the midpoint, the underdamped arrival overshooting then landing exactly on
the target, the arc clearing the chord, the corner radius and the shadow at both ends, and the dock
rule that decides which side of the Settings window the card takes — including that it never covers
that window whenever any side is free, because the card is mouse-opaque and drawn above it.
- `PermissionPaneTests` — the two Privacy panes as values: the `?Privacy_…` deep links Apple keeps
stable while renaming the titles, distinct name keys for the card's sentence, the raw value a launch
argument round-trips through, and both Settings owner names (the pre-Ventura shell included).
- `PermissionGrantResolutionTests` — the `(signal, final read)` table: a readable grant is granted
whichever signal looked, a finished sheet with an unreadable grant is `finishedInSettings` (Screen
Recording's cached preflight), and nothing concluding is a timeout rather than a refusal.
- `TCCGrantWatchStateTests` — the hysteresis that keeps unrelated window churn from ending the
guide: one dip is not a dismissal, a dip that holds is, a dip that recovers restarts the streak, the
privacy sheet appearing raises the peak it later falls from, and the app-return latch arms only on a
false → true transition.
- `SystemSettingsWindowTrackerTests` — which window the card docks beside: the largest layer-0
Settings window, matched by process identifier before localized owner name, with the menu-bar extra
and the tooltip excluded, and sub-point jitter counting as stable while a window still resizing does
not.
- `AppBundleDropSourceTests` — which bundle the drag may hand over, against a temporary directory:
symlinks resolved before the `/AppTranslocation/` test, a non-`.app` and a missing bundle refused,
because both failures are invisible at the drop and only show up as a grant that never arrives.
- `StatusBarRunnerTests` — the runner's numbers and its stored value: normalized load per metric
  (including the logarithmic network curve and non-finite inputs), the playback-rate curve with and
  without the slow-down-under-load inversion, Reduce Motion pausing it at any load, frame-order
  indices for each playback order, the bundled catalog decoding every sprite and filtering across
  locales and authors, configuration JSON falling back to defaults.
- `SettingsWindowOpenerTests` — the ⌘, item is the one the opener resolves (a bare comma on some
  other item is ignored), sending it reaches its target exactly once, and the host app's real main
  menu exposes one at launch.
- `LightStatsSmokeTests` — model sentinels + formatter sanity.

## What this app is not

- Not an Activity Monitor replacement — status indicator, not full diagnostic. Top-N processes only.
- No per-process network breakdown — aggregate per-interface only.
- No custom chart rendering — SwiftUI shapes + AppKit views; no Core Graphics / Metal.
- No content cards behind instrument readouts — the scene is the surface. Do not
  reintroduce Bento-style plates as “reading boards”.
- No plugin system — every metric is a built-in Service.
- Not a scriptable window manager — no AppleScript surface, no per-app window rules, no window
  history beyond the one restore point per window needed to undo a snap.
- No screen capture beyond window thumbnails. Screen Recording is requested only by the thumbnail
  switch, only after the user turns it on, and nothing is ever recorded, saved, or sent — the
  captures live in a bounded in-memory cache with a four-second lifetime. Recently used windows
  are prewarmed; visible cards share captures and ScreenCaptureKit enumeration. Closing a preview
  releases its view tree and schedules expiry cleanup; disabling thumbnails clears the cache immediately.
- Not an input method and not an input-source manager box — it only selects among input sources
  macOS already has, and only for one global default. No per-app rules, no website rules, no indicator.
- No Intel support — `ARCHS = arm64`, so this ships Apple Silicon only, and the private-API display
  (DDC) code has no x86_64 fallback. Re-adding Intel is a documented multi-file operation, not a
  one-line revert: read `docs/intel-support.md` before touching it.
