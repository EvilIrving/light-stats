# 06 · 必须替换的东西与已知陷阱

实现前过一遍这一页。每一项都是"如果不提前知道，一定会卡住"的。

---

## 一、私有 API：只有一个，而且用公开路径就能替

| Wins 用了什么 | 用途 | 能不能用公开路径替 |
|--------------|------|------------------|
| `SkyLight.framework` 的 `SLSConnectionGetPID` | 从 Dock 图标的窗口拿到 owner PID | 能：`CGWindowListCopyWindowInfo` 的 `kCGWindowOwnerPID` + `NSRunningApplication` 做映射 |
| WindowServer hover 兜底 | AX 拿不到窗口时的退路 | 能：Wins 日志里 `decision=windowserver-fallback mode=` 说明这就是**降级路径**，用 `CGWindowListCopyWindowInfo` 做兜底即可 |
| `com.apple.WindowManager` / `com.apple.dock` 偏好读写 | 读系统分屏边距、Dock 位置 | 公开：`UserDefaults(suiteName:)`。我们的 `SystemWindowTilingSetting` 已在做 |

**结论：对齐 Wins 的窗口管理，一个私有 API 都不需要。** 二进制里对 SkyLight 的使用只有 1 个符号，且带 dlsym 降级（`sls-symbol-missing` / `sls-owner-pid-failed`）——连他们自己都把它当可选项。这不代表禁用私有 API；只是说**当前这份功能清单走公开路径就能全部做到**，没有必须跨过的槛。

---

## 二、权限

| 权限 | Wins 用来干什么 | 我们的处置 |
|------|---------------|-----------|
| **Accessibility** | 全窗口操作、读 AX 树 | 必需。我们已有 |
| **Screen Recording** | Dock 预览 / Cmd-Tab Plus 的**真缩略图**（`reason=screenRecordingPermission`，跳 `Privacy_ScreenCapture`） | 只有缩略图类功能需要。悬浮分屏岛、边缘吸附、布局全部不需要——岛上的 tile 是矢量图形（`Assets.car` 里的 `Floating*Color`），不是截图 |

二进制里**没有** `CGWindowListCreateImage`、**没有** ScreenCaptureKit 符号，但有 `_screenRecordingGranted` 状态和授权页——所以缩略图必定走系统截图 API 且受该权限门控。

**已做**：`ScreenRecordingPermission`（形态与 `AccessibilityPermission` 对称）+ `ScreenRecordingAuthorization` 三态。
按产品判断落定为：**独立子开关**（`isWindowThumbnailsEnabled`，默认关），只有它会触发授权；Dock 预览与 Cmd-Tab Plus 默认开，无权限时用标题降级而不是消失。

---

## 三、必须自己写对的三件事（都不是 API 问题，是判断问题）

### 3.1 什么算"一个真窗口"

Wins 用三层过滤，Wins 用三层过滤。我们早期只有"有没有 frame"这一条；现在已按同一结构实现（`SnapWindowEligibility`）： [A]：

```
第一层  子角色白名单：AXStandardWindow | AXDocumentWindow | AXFloatingWindow
第二层  内部黑名单（见 05 文档第五节）+ 正则 ^com\.(jetbrains\.|google\.android\.studio).*?$
        以及进程名 wine64-preloader
第三层  几何/标题启发式：
          skip untitled non-standard window (size=
          skip dialog-like popup (untitled, size=
          skip electron modal widget (title="
          modalwebviewwidget
          AXDialog 角色
```

**不实现这三层的结果**：用户拖动 Chrome 的某个内部弹窗、或某个 App 的工具栏浮层时，我们会对它做吸附，行为不可预测。这是"磕磕绊绊"最密集的来源。

### 3.2 被拖窗口的 CGWindowID 要重试

`SnappingManager` 有 `windowIdAttempt: Int32` 和 `lastWindowIdAttempt: Double?` [A]。
原因：mouseDown 那一刻，AX 树可能还没把窗口标出来，或 `kAXWindowNumberAttribute` 返回 0（我们自己的 `WindowSnappingService.WindowKey` 注释里已经记过同一个坑）。

**要做的事**：**已做**：解析被拖窗口是一条带重试与时间戳的惰性过程（`WindowDragMonitorService` 的 attempt 字段），不是 mouseDown 里同步取一次；AX 命中失败时再走一次 WindowServer → 对应应用窗口的解析路径。

### 3.3 取窗口 frame 有四条路径

`dragWindowRectAX → dragWindowRectAXFallback → dragWindowRectWindowServer → dragWindowListFallback` [A]。

不同 App 在不同条件下各有各的失败方式。**要做的事**：`WindowFrameResolver` 做成一条链，**已做**：`WindowFrameResolver` 做成一条链（`ax → ax-window → window-server → window-list`），每级带稳定的 path 标签，全部失败就放弃而不猜。

---

## 四、必须提前决定的架构选择

### 4.1 摆放：自己写 frame，不走系统菜单项

Wins 四个 mover：`StandardWindowMover`（内含 `bestEffortWindowMover`）、`QuantizedWindowMover`、`BestEffortWindowMover`、`CenteringFixedSizedWindowMover`；`WindowManager` 持有**两条链**：`standardWindowMoverChain` 与 `fixedSizeWindowMoverChain` [A]。

我们曾经是 native-first，代价见主文档。**已改**：自己写 `AXPosition`/`AXSize` 是默认路径；系统菜单项降为 `SnapConfiguration.prefersNativeTiling`，且**只在边距为零时**才走它（系统路径自己会加边距，两者叠加会得出双倍间距）。

### 4.2 岛是 `NSPanel`，且必须重写 `constrainFrameRect`

`SnappingIslandWindow : NSPanel`，`canBecomeKeyWindow = false`、`canBecomeMainWindow = false`、`isEditorInteractive: Bool`，并重写 `constrainFrameRect(_:toScreen:)` [A]。

**不重写这个方法的后果**：AppKit 会把面板约束在菜单栏下方，"贴顶"效果做不出来。这是必踩的坑，提前知道就省一天。

### 4.3 动画自己插值，不用 `window.animator()`

见 `04-behaviour-spec.md`。`SnappingIslandWindowAnimator` 是 Timer + `startTime` + `didFinish` + `onFrameUpdate` [A]。

### 4.4 岛的三态而不是两态

`SnappingIslandState { collapsed, open }` + `SnappingIslandTransition { show, expand, collapse, hide, resize }` [A]。
**已做**：`SnapIslandState { collapsed, open }` + `SnapMotion { show, expand, collapse, hide, resize }` 分开；几何永远取当前状态的**静止** frame，`resize` 不重放 show；收起路径现在真的会走 `.collapse` 动画。

### 4.5 还原要区分"上次是谁动的"

`WindowHistory { restoreRects, restoreCenterRects, lastRectangleActions, lastSystemActions }` [A]。
**已做**：`WindowSnapHistory` 在两条摆放路径分支之前记还原点；窗口被别人挪动后拒绍还原（`stale`），并把新位置变成新还原点。
`updateRestoreRect` 的等价决定做成了**自动判定**而非显式参数，是有意偏离（有单测）。

---

## 五、系统集成点（要持续观察，不是一次性调用）

| 观察对象 | Wins 里的痕迹 | 为什么必须观察 |
|---------|--------------|--------------|
| 屏幕变化 | `screenObserver`、`displayConfigurationRetryDelay`、`Display` 结构体带 `uuid` | 显示器插拔会重置可见区域与 Dock 位置 |
| Dock 偏好 | `com.apple.dock.prefchanged`、`isObservingDockPreferences`、`observedDockPID`、`DockPreferences` | Dock 的自动隐藏/位置会改变可用区域 |
| 登录/解锁 | `com.apple.screenIsUnlocked`、`com.apple.loginwindow`、`unlockObserver` | 解锁后显示器配置与 Dock 状态可能变 |
| 台前调度 | `StageUtil`、`respectStageManager`、`drag.stageManager` 阶段 | 台前调度会动态改变窗口可用区域 |
| 系统自带分屏 | `tiledMarginsMonitorTimer`、`lastObservedSystemTiledMargins`、`isApplyingMarginFromSystem` | **避免自家间距与系统间距叠加** |
| Workspace 通知 | `WorkspaceEvents`、`AppActivationTracker`、`AppActivationRecord` | 前台 App 变化影响"动作作用在哪个窗口" |
| AX 通知 | `AXObserver` + 上表那一串 `AXWindow*` 通知 | 比轮询便宜得多 |

**最容易漏的一条**：`isApplyingMarginFromSystem`。macOS 15+ 的系统分屏会自己加边距，我们如果也加，用户会看到双倍间距。
**我们的选择是有意偏离**：不要协同，而是首次开启窗口管理时把系统边缘拖拽关掉一次（非偏好 flag 跟踪，之后不覆盖用户选择），并在设置页常驻冲突提示 + 一键修正。
第一个实现把系统路径降为“边距为零时才走”，从另一个方向堆上了同一层保护。

---

## 六、OS 版本差异（实测存在的分支）

```
mode=macos27 result=ordered-front windowNumber=
mode=macos27 result=no-op-same-visible windowNumber=
mode=legacy windowNumber=
dock-observer result=skipped reason=macos-27 pid=
reason=notInCGS
```

**[B]**：在 macOS 27 上，(a) 窗口置前的行为变了，(b) **Dock 观察者被整个跳过**。

对我们的意义：我们的目标是 macOS 14+，实际会跑在 26/27 上。做 Dock/窗口置前相关功能时必须实测两个版本，不能假定行为一致。
**当前状态：仍未实测。** Dock 预览与 Cmd-Tab 的“窗口置前”都只在当前这一台机器的一个系统版本上跑过。

---

## 七、会互相打架的第三方

`com.west2online.ClashX`、`io.github.clash-verge-rev.clash-verge-rev` 出现在黑名单里，说明**代理类工具会干扰**（它们有自己的全局事件处理）。
更普遍的问题是：**用户同时装 Magnet / Rectangle / Wins / 我们的 App**。Wins 用黑名单 + 系统分屏边距观测来缓解；我们应该：
1. 启动时检测已知的同类工具（`NSWorkspace.shared.runningApplications` 按 bundle id），若在跑就提示"可能冲突"。
2. 我们自己的边缘触发开启时，关掉系统自带的边缘拖拽（`SystemWindowTilingSetting` 可写）。

---

## 八、我们这边的问题清单（已核对）

本节最早是一张“动手前已确认的缺陷”表。现在逐条回写结果，并补上尚未做的事项——**已修复不等于已验证**，两列分开记。

### 8.1 已修复

| 原问题 | 现在 |
|--------|------|
| restore 在原生路径丢原始 frame | `WindowSnapHistory` 在两条路径分支**之前**记还原点；窗口被别人挪动后拒绍还原（`stale`），并自动把新位置变成新还原点 |
| 取窗口 frame 只有一条路径 | `WindowFrameResolver`：`ax → ax-window → window-server → window-list`，每级带稳定标签 |
| 预览只有 alpha，无几何插值 | `WindowSnapPreviewService`：毛玻璃 `NSVisualEffectView`，逐帧几何插值、可中断、换目标连续变形 |
| 快捷键 6/19，硬编码 | `SnapConfiguration.shortcuts` 数据化；21 个 action + 3 个可见性命令 + 自定义区域均可录制 |
| 没有窗口拖动监听 | `WindowDragMonitorService`（Shape C，listen-only 鼠标 tap） |
| 没有窗口资格过滤 | `SnapWindowEligibility` 三层：子角色白名单 → 风险/用户列表 → 几何与标题启发式 |
| 没有 AX 串行队列 | `AXCommandQueue`；拖动、摆放、窗口列表共用一条队列 |
| `AXEnhancedUserInterface` | `WindowFrameResolver.enableEnhancedUserInterface(for:)`，按目标进程懒设置一次再重试 |
| 岛未重写 `constrainFrameRect` | `SnapIslandWindow` 返回原 rect，面板可贴顶盖住菜单栏 |
| 岛“三态”里的 collapse 是死代码 | 收起路径现在真的会走 `.collapse` 动画 |
| 坐标 y 轴方向不统一 | `SnapNormalizedRect` 统一定义为左上原点、y 向下，`ScreenGeometryProvider` 是唯一翻转点 |
| 取 frame 链路无重试 | 拖动中解析被拖窗口带 attempt 与时间戳；AX 命中失败时补 WindowServer 路径 |

### 8.2 仍未做

| 事项 | 为什么还重要 |
|------|-------------|
| `EventMonitor` 统一封装 | 仍在各处手写 monitor/tap；归并后才能在一个地方管路停用与重启 |
| 逐子系统日志开关（`*VerboseLog`） | 现在只有统一日志，出问题时不能只开一个子系统而不淹没其他 |
| OS 版本分支实测（macOS 26/27） | 窗口置前与 Dock 观察者行为在 27 上不同；目前只在一个版本上跑过 |
| 性能插桩记录 max | 已有逐次 `durationMS`，但没有分阶段计时与 max 聚合；拖动卡顿是瞬时事件，平均值会掩盖它 |
| 四条 mover 链（Standard / Quantized / BestEffort / Centering） | 现在只有一条自己写 frame 的路径 + 实际尺寸校正；终端等按字符格量化的宽场景已覆盖，但不是四条具名链 |
| 台前调度避让（`respectStageManager`） | 落位已经吃 `visibleFrame`，但与台前调度应用条的交互**未实测，也未单独处理** |
| Dock 锁定 / 移动 Dock | 判断为与产品定位不符（Wins 自己也多默认关或未启用）；Dock 反转已于 2026-09 静态逆向后实现，见 `docs/dock-click-collapse.md` |

### 8.3 已实现但尚未在真机逐项验收

这一列不是“可能有问题”，是“没有证据”，不得当已完成看待：

- 悬浮岛的实际手感（展开节奏、从岛内取走窗户的手感）——动态几何已改为固定坐标，但未逐项看过。
- 边缘分区在真实桌面图标/菜单栏/台前调度下的表现。
- Electron / Java / 终端 / 游戏的窗口资格与降级链活体样本。
- Dock 图标的 AX 解析在真实 Dock 上的稳定性（含 `AXURL` 返回类型差异）。
- 截图在权限切换后的恢复、以及缩略图性能数值。
- 「立即重启」的失败保护路径。
- 摇动阈值（水平行程、换向次数、时间窗口）——推理得出，没用手调过。

已验证的范围、证据与界限见 `07-interaction-repair.md`。
