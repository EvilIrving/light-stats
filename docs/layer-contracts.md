# Layer Contracts & Subsystem Invariants

Authoritative module-level contracts for `Models`, `Services`, `ViewModels`, and `Views`. Dependency flow is strictly one-way: `Views → ViewModels → Services → Models` (with stateless `Utilities` importable anywhere).

Companion deep-dives:
- AI Usage compile-time registry & 15 providers: `docs/ai-usage-architecture.md`, `docs/ai-usage-providers.md`
- Usage window warmup (`resetsAt + 60s`): `docs/usage-warmup.md`
- Background Scene architecture & optical themes: `docs/background-scene-architecture.md`
- Process footprint & system memory accounting: `docs/process-memory-collection.md`
- Dock click collapse & `proximityBand`: `docs/dock-click-collapse.md`
- Window placement reliability & titlebar gestures: `docs/window-placement-reliability.md`, `docs/window-titlebar-gesture-research.md`, `docs/wins-teardown/README.md`

---

## 1. Models

```swift
// Every model is a Sendable struct. No methods beyond computed formatting.
struct CPUInfo: Sendable {
    var usage: Double            // 0–100
    var cores: Int
    var loadAverage: LoadAverage
    var perCoreUsage: [Double]
}
```

- One primary type per file; file name matches the primary type.
- No `@Published`, no Combine, no business logic, no framework or upper-layer imports (`Services`, `ViewModels`, `Views`).
- A Model is an immutable/value snapshot, never a state machine.

---

## 2. Services

Services return Model values, never View types or `ObservableObject` conformances, and never import `ViewModels` or `Views`. Choose one of three concurrency shapes:

```swift
// Shape A: nonisolated — pure computation or fast synchronous syscall.
// Caller runs it on its own actor/queue. Also valid: enum with static functions (HealthScoreService).
nonisolated final class PageRateService: @unchecked Sendable {
    func sample() -> Double { /* vm_statistics64 */ }
}

// Shape B: actor — mutable cached state or network I/O. Serializes access without manual locks.
actor ExitNodeService {
    private var cache: ProxyInfo?
    func detect() async -> ProxyInfo { /* HTTP geo-IP, cache-miss → fetch */ }
}

// Shape C: @MainActor lifecycle service — owns a CGEventTap, AX session, observer, or overlay panel
// behind explicit start()/stop(). Installed only while its opt-in switch is enabled.
@MainActor final class ScrollDirectionService: ScrollReversing {
    private(set) var isRunning: Bool
    func start() -> Bool   // returns false if Accessibility permission is missing
    func stop()
}
```

### Shape C — Event-Tap & Opt-In Lifecycle Services
- **OS Event-Tap Owners:** `ScrollDirectionService`, `WindowSnapHotKeyService`, `TitlebarGestureService`, `WindowDragMonitorService`, `AppSwitcherService`, `TrackpadSwitcherService`, `FindMouseService`, and `KeyboardLockService` are the only services holding `CGEventTap`s (or AX sessions via `WindowSnappingService`). Long-lived active taps (such as `ScrollDirectionService`) must run on a dedicated `.userInteractive` `Thread` with their own `CFRunLoop` — never on the main RunLoop, where periodic sampling would stall system-wide input.
- **Polling / Observer / Panel Peers:** `DockHoverMonitorService` (30 Hz pointer poll), `SnapIslandController` (single `NSPanel` lifecycle), `PresentationPointerService` (cursor replacement overlay), and `DefaultInputSourceService` (`NSWorkspace.didActivateApplicationNotification` observer) follow the same `@MainActor` `start()/stop()` contract without a `CGEventTap`.
- **Lifecycle Wiring:** The owning `RuntimeFeature` (`WindowManagementCoordinator`, adapters in `OptionalRuntimeFeatures.swift` coordinated by `RuntimeFeatureRegistry`, or `CleaningModeViewModel`) calls `start()` when enabled and `stop()` immediately when disabled. When `start()` returns `false` due to missing Accessibility permission, the caller keeps the user preference enabled, retries on `didBecomeActive`, and surfaces a persistent inline notice in Settings rather than popping an unsolicited modal.

### Presentation Pointer & Background Cursor Hiding
- `PresentationPointerService` is the one opt-in tool with a global WindowServer side effect: WindowServer draws the system arrow above every window level, so the animated 48-frame diamond overlay (`64pt` render from `128px` row-major 6×8 sprite atlas, `2.4s` loop on `CAKeyframeAnimation`) can replace the pointer only while `CGDisplayHideCursor` hides the real cursor.
- `CGDisplayHideCursor` is a session-wide counter: every hide must pair with `CGDisplayShowCursor` on every stop path, plus automatic stop on `sessionDidResignActive` and display sleep.
- Because `CGDisplayHideCursor` is a silent no-op in a background `LSUIElement` app, `BackgroundCursorControl` lazily resolves (`dlsym`, once per process) `CGSMainConnectionID` + `CGSSetConnectionProperty` to set `SetsCursorInBackground`. If symbols ever fail to resolve, it degrades gracefully to foreground-only/overlay behavior.
- Because Dock or window-resize edges can reclaim cursor visibility without notification, pointer movement throttles (0.5 s) a paired `show + hide` re-assertion so the hide counter never drifts.
- Colourway preference (`settings.presentationCursorStyle`, 5 thumbnails in Settings) requires only an atlas in `Resources/Cursors/`, a `PresentationCursorStyle` case with its `热点_128像素`, and 4 localized strings.

### Default Input Source (`DefaultInputSourceService`)
- Uses unprivileged `TISSelectInputSource` (no Accessibility permission needed), gated by `defaultInputSourceEnabled`.
- Pure `DefaultInputSourcePolicy` rule: **correct drift only inside a `1.2 s` window after app activation**, leaving intentional `Ctrl+Space` switches outside that window and any secure-input field untouched.

### Shake Visibility & Process-Identity Undo (`WindowVisibilityService`)
- On macOS 26+, `NSRunningApplication.hide()` and `unhide()` can return `false` even when visibility actually changes. `WindowVisibilityService` serializes requests on `@MainActor`, yields to the run loop, and confirms actual `isHidden` state transitions.
- Only previously visible apps enter our undo set; pre-existing user hides are never claimed. Failed restores stay retryable.
- Undo state persists under `Application Support/Light Stats/WindowVisibility` keyed by `(PID, BSD start time)` and reconciles against live processes before executing the next command. Disabling window management clears ownership without unhiding apps. Unit tests inject snapshots and never touch live apps.

### Window Placement Engine & Accessibility Serialization
- **Self-Placement Primary, System Opt-In Accelerator:** `WindowPlacementEngine` writes `AXPosition` / `AXSize` directly and is the **only** code allowed to move another app's window. System Window-menu tiling (`NativeWindowTilingService`, matched strictly by `AXIdentifier` such as `_zoomLeft:`, `_zoomFill:` — never localized title) is used only for shortcut/menu snaps when `SnapConfiguration.edgeOwner == .system` (`prefersNativeTiling`), where `confirmNativePlacement` waits ~600 ms for animation settlement and falls back to `WindowPlacementEngine` on silent no-op. Drag-to-region snaps always use `WindowPlacementEngine`.
- **`WindowSnapHistory`:** Records the pre-snap rectangle *before* placement and refuses restoration if the user or app subsequently moved the window (with adaptive tolerance for apps that clamp their minimum frame).
- **Single Geometry Truth & Zero Gap:** `SnapTarget` resolves through `SnapGridGeometry` (normalized top-left-origin `0–1` layouts, `y` downward) or `WindowSnapGeometry.regionFrame` (fixed actions). Both inset outer margins first and split inner gaps on interior edges only. Gap is a fixed product constant (`SnapMargins.zero` everywhere), never a preference. Preview overlay, island tiles, and placement engine share these exact functions.
- **Coordinate Flip (`ScreenGeometryProvider`):** The single place converting Accessibility ↔ Cocoa coordinates. Reference height **must** be the primary display's `maxY` (using the topmost display's `maxY` shifts secondary-display frames by the upper display's height). Screen geometry is cached and invalidated on `didChangeScreenParametersNotification`.
- **Single Serial Queue (`AXCommandQueue`):** Every Accessibility read/write (`WindowFrameResolver.frame`, `WindowPlacementEngine`, gesture targeting, Dock AX hit-testing) runs on `AXCommandQueue`. Nested calls run inline without deadlocking or logging false errors. WindowServer (`CGWindowList`) preview enumeration never occupies `AXCommandQueue`.
- **Suspend `AXEnhancedUserInterface` Around Writes:** `WindowFrameResolver.enableEnhancedUserInterface` turns this flag on so Electron/Java trees expose windows, but while `AXEnhancedUserInterface` is enabled, real apps (Finder, Electron, Grok Bot) accept `AXPosition` while silently ignoring `AXSize`. `WindowPlacementEngine.apply` suspends the flag before writing and restores it afterward.
- **Size → Position → Size + Read-Back Verification:** `apply` writes size, position, then size again (so cross-display moves are not clamped to the source display), reads the frame back, and retries within `writeAttempts`, stopping early when two consecutive read-backs match each other rather than the target (app-enforced size clamp). Verify live changes with `script/verify-window-snap.sh` + `script/ax-probe.sh` against real apps (Finder, Chrome, Electron), never just TextEdit.

### Drag-to-Edge Ownership, Snap Island & Gestures
- **Drag Detection (`WindowDragMonitorService`):** Watches left-mouse down/drag/up; proves a window drag by actual frame translation without size change (excluding text selection, resize, and clicks without titlebar heuristics). Only one AX frame sample is outstanding at a time (≤30 Hz ceiling), tagged by drag generation. Fast flicks that release before a sample finishes still commit because `WindowDragState.initialFrame` is carried to mouse-up and `WindowPlacementEngine` rejects only if the live frame at drop time is still `unmoved`; observed resizes veto the drop.
- **Single Edge Owner (`SnapConfiguration.edgeOwner`):** Light Stats and macOS 15+ (`com.apple.WindowManager`) cannot both own drag-to-edge without racing on mouse-up. `SystemWindowTilingSetting.reconcile` writes both macOS tiling switches on owner *transitions* only; manual drift in System Settings is surfaced via `conflictsWithLightStats` / `isSystemOwnershipIntact` with a one-click fix. When `.system` owns edges, `effectiveZones` returns `.disabled` (drag monitor stays alive only if shake-to-hide is enabled). On macOS 14 (`!SystemWindowTilingSetting.isAvailable`), the owner picker is hidden.
- **Edge Map & Hysteresis:** `SnapEdgeRegionCatalog` defines corner quarters, 3 side bands (upper/middle/lower), 5 bottom bands (left 1/3, left 2/3, center 1/3, right 2/3, right 1/3), and top edge/island. `SnapZonePolicy` applies a `6pt` boundary hysteresis shared by live preview and mouse-up.
- **Snap Island (`SnapIslandLayout` & `SnapIslandController`):** Exposes all layouts as directly droppable tiles with no separate layout-selection step. The panel keeps its expanded frame while a top-centered reveal mask animates; tile hit rectangles remain fixed during reveal. `SnapLayoutProjection` scales placements uniformly across the live island, thumbnails, and Settings preview. `SnapLayoutSettingsSection.showsEditor` gates visibility of the 8×8 multi-region layout editor without disabling saved layouts or placement.
- **Titlebar Swipes (`WindowGestureTargeting` & `TitlebarGestureService`):** Measures the titlebar band from traffic-light coordinates and rejects starts on interactive controls (`AXButton`, `AXTabGroup`, etc.; `AXScrollArea`/`AXGroup` allowed for Electron). Momentum scroll phases are ignored. Only left/right swipes commit bare; vertical (up/down) swipes and custom-titlebar pointer mode (`SnapGestureZone.pointer`) require holding **Fn** so trackpad scrolling never accidentally maximizes/minimizes windows (`docs/window-titlebar-gesture-research.md`).

### Window Previews, Screen Recording, Full-Window Grid Switcher & Dock Click
- **Feature Gate (`SnapWindowPreviewPolicy.isAvailable`):** Resolves per surface via `FeatureFlagStore` (`.commandTab` and `.trackpadSwitcher` ship enabled; `.dockPreview` stays gated behind `.dockHoverPreview`).
- **Screen Recording Isolation & Synchronous First-Frame Mirror:** Window titles, positions, and cross-application `WindowServer` stacking (`zOrderRank`) come from Accessibility + `CGWindowList` with zero Screen Recording permission. `WindowThumbnailService` is the sole `ScreenCaptureKit` consumer, entered automatically whenever any switcher/preview surface is active and Screen Recording permission is granted (4-second bounded in-memory TTL cache with a lock-guarded `nonisolated` read mirror so cached Retina thumbnails render on frame zero without placeholder flicker, cleared immediately when all preview surfaces are off, never written to disk or network). Without permission, cards render app-icon + title headers over clean stand-ins. `ScreenRecordingPermission` models **3 states** (`isGranted` + `hasRequestedThisSession` → `requiresRestart`, relaunching only after replacement startup succeeds).
- **AX-First Window Merge (`WindowListService` + `WindowPreviewMerge`):** Enumerates `AXWindows` filtered by 3-layer `SnapWindowEligibility` (eliminating untitled 500×500 AppKit furniture), then supplements titled `CGWindowList` layer-0 windows missing from AX (WeChat, Swing) **only** if on-screen or sharing an AX window's frame (hidden native tab), preventing offscreen plugin windows (e.g., IINA plugins) from becoming phantom cards. Native hidden tabs are raised by title-matching the tab button (`WindowListService.reveal`), never by geometry alone.
- **Full-Window Grid Switcher (`AppSwitcherService` + `TrackpadSwitcherService`):** Presents all windows in cross-application front-to-back recency order inside a centered multi-row grid (`AppSwitcherGridLayout`, `AppSwitcherController` + `@Observable` `AppSwitcherPanelState`). Driven by two independent opt-in inputs sharing one session:
  1. **⌘Tab Tap (`AppSwitcherService`):** `.defaultTap` + `.headInsertEventTap` on its own `.userInteractive` thread. Never swallows `⌘Tab` when `isCommandTabPlusEnabled` is off or no windows exist; unrelated keys cancel and pass through (`⌘Q` still quits); `Command` release commits `⌘Tab` sessions; `Escape` cancels.
  2. **Trackpad 3-Finger Hold-and-Swipe (`TrackpadSwitcherService`, `MultitouchTrackpadMonitor` + `TrackpadSwitcherGestureKernel`):** Streams raw 120 Hz hardware touch frames via `dlsym`-resolved `MultitouchSupport.framework` (`96`-byte `RawMTTouch`, zero permanent `CGEventTap` in the pointer path, and immune to macOS Three-Finger Drag stealing gesture events), paired with an on-demand `.cgSessionEventTap` `.defaultTap` on a dedicated `.userInteractive` thread that stays disabled until `3` stationary fingers complete `TrackpadSwitcherConfiguration.holdDuration` (`0.35 s`, while pre-warming leading thumbnails during the pause). Once active, horizontal and vertical swipes step across tiles/rows via common-finger incremental deltas (absorbing synthetic Three-Finger Drag mouse/scroll events symmetrically) and commit on finger release.
- **Dock Hover Preview (`DockHoverMonitorService`):** Single reused panel (0.22 s ease-out frame morph, 0.16 s strip cross-fade; 60 ms dwell starts capture, 180 ms shows, 250 ms exit grace). Polls pointer at 30 Hz (250 ms unchanged-pointer cache), gated by `DockGeometry.proximityBand` before querying `AXApplicationDockItem`.
- **Dock Click Collapse (`DockClickService`):** Passive `NSEvent` global monitor (no tap, no swallowed events, `≤6pt` travel and `≤0.6s` press duration). Captures `wasFrontmost && hasCollapsibleWindows` before mouse-down, gated by `DockGeometry.proximityBand = max(reservedBand, 192pt)` so auto-hidden (`0pt` reserved) and magnified Docks never drop clicks. Minimizes via `WindowMinimizeService` (`AXMinimized` → `AXMinimizeButton` → 1 retry wave), keyed by `(title, ProcessIdentity)`, bypassing move-exclusions (`docs/dock-click-collapse.md`).

---

## 3. ViewModels

```swift
// Shape A: @Observable (Swift 6) — published snapshots consumed by SwiftUI views.
@Observable
final class SystemMonitor {
    var snapshot: SystemSnapshot
    func startMonitoring(interval: TimeInterval) { /* Timer → collect → publish */ }
}

// Shape B: ObservableObject — shared singletons where @Published + didSet
// drives UserDefaults persistence or Combine pipelines.
final class SettingsManager: ObservableObject {
    @Published var refreshRate: RefreshRate { didSet { save(refreshRate, for: .refreshRate) } }
    static let shared = SettingsManager()
}
```

- `SystemMonitor` owns the sampling timer, invokes Services according to `MonitorSamplingPlan`, computes `HealthScore`, and publishes snapshots.
- `SettingsManager` is the single `UserDefaults` facade. Note: `SettingsManager.save<T>` uses `Mirror`-based `isNilOptional` to call `removeObject` instead of `set(nil, ...)` (avoiding `NSNull` `NSInvalidArgumentException`), and keeps helpers in `private extension` so the class body stays under SwiftLint's 500-line `type_body_length` ceiling. Whenmutating `@Published` `Set`/`Dictionary` properties (e.g., in `AIUsageMonitor`), always assign a new value rather than mutating in place.
- `@MainActor` is mandatory on all UI-driving ViewModels (`CleaningModeViewModel`, `UpdateManager`, `PermissionGuideCenter`, `AIUsageMonitor`, `AppMemoryManager`, `DisplayControlManager`).
- `PermissionGuideCenter` is the single ViewModel that owns a borderless non-activating `NSPanel` (`PermissionGuideWindow`), flown by pure frame sampling (`PermissionGuideGeometry`) and docked beside System Settings (`SystemSettingsWindowTracker`, matched by PID before localized title) while `TCCGrantWatcher` polls grant hysteresis.

---

## 4. Views & Window Ownership

- Views receive ViewModels via `@Environment` or `@ObservedObject` and **never** instantiate stateful Services directly. Views may call stateless `nonisolated` geometry/policy enums (`SnapIslandLayout`, `SnapGridGeometry`, `SnapWindowEligibility`, `SnapConflictDetector`).
- **Dynamic Activation Policy (`ActivationPolicyService`):** Because `LSUIElement = YES` is static, `ActivationPolicyService` switches the app to `.regular` whenever at least one window satisfies `AppWindowPolicy` (titled window at `.normal` level, including miniaturized windows in the Dock) so Settings/About/Update participate in Dock and `⌘Tab`, and returns to `.accessory` when all real windows close. Panels above `.normal` (popover, island, previews, toast, presentation cursor), borderless cleaning overlays, and transient save panels never trigger `.regular`.
- **Window Bridges:** Only two View-layer controllers own `NSWindow`s as AppKit bridges: `CleaningModeOverlayController` and `SnapIslandController` (plus `WindowSnapPreviewService` in Services so tap/gesture services can drive the footprint overlay without importing Views).
- **Bitmap Memory Hygiene:** Never call raw `CGImage.cropping(to:)` (which pins the entire parent sprite sheet) or `NSRunningApplication.icon` (which permanently caches full `.icns` bitmaps on the process instance). Always use `StandaloneBitmap.croppedCopy(of:to:)` and `StandaloneBitmap.decodeBundleIcon` (enforced by custom SwiftLint error rules).
