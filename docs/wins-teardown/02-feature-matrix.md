# 02 · 功能矩阵与设置键

默认值全部来自 **这台机器上 Wins 真实写出的** `~/Library/Preferences/cools.wins.main.plist`（47 个键）[A]。
所有设置项都通过类型化包装器读写：`BoolDefault` / `IntDefault` / `FloatDefault` / `StringDefault` / `OptionalBoolDefault` / `IntOptionDefault` / `SubsequentExecutionDefault`（`Wins.Defaults` + `Wins.BoolDefault` 等类）[A]。

界面标签来自 `Wins.prefPane/Contents/Resources/zh-Hans.lproj/Localizable.strings`（42 个键）与用户截图 [A]。

## 一、设置页第一屏（截图实测）

> 本页第一节到第六节记录的都是 **Wins 自己的**设置键、默认值与内置数据，不描述我们的实现状态。
> 我们的现状对照统一在第七节。

| 界面标签 | 设置键 | 实测默认 | 实现要点（来自类型表） |
|---------|--------|:-------:|---------------------|
| 开启 Wins，将会在后台运行 | （总开关） | 开 | 关掉后不装任何事件监听 |
| **屏幕边缘分屏** | `edgeSnap` | **开** | `SnapAreaDetector`（marginTop/Bottom/Left/Right + ignoredSnapAreas） |
| **悬浮分屏岛** `新功能` | （随岛功能） | 开 | `SnappingIslandController` + `SnappingIslandInteractionCoordinator` |
| **摇动窗口** | `enableShakeHiddenWindows` | **开** | `DragShakeChecker`（无 ivar，纯函数） |
| **Dock 窗口预览** | `enableDockPreview` | **开** | `DockPreviewerWC` + `DockWindowPreviewController` + 缩略图缓存 |
| **调度中心 Pro** | `missionControlProStatus` | **开** | `MissionControlPro`（41 个 ivar） |
| **Dock 窗口反转** | `enableFlickDock` | **关** | `FlickDockController`（11 ivar） |
| **Cmd-Tab Plus** | `commandTabPlus` | **开** | `CommandTabPlus`（33 ivar） |
| 调度中心 Pro › 关闭窗口 | `missionControlProClosesWindowStatus` | 关 | `MissionControlCloseCoordinator` |
| 调度中心 Pro › 退出程序 | `missionControlProQuitAppStatus` | 关 | 同上 |

## 二、分屏行为细项

| 界面标签 | 设置键 | 实测默认 | 说明 |
|---------|--------|:-------:|------|
| 分屏窗口间距 | `snapMarginEnable` | **关**（opt-in） | 开启后 marginTop/Bottom/Left/Right 生效，**并且同时内缩触发区**；`applyGapsToMaximize` / `applyGapsToMaximizeHeight` 说明最大化也吃间距 |
| 显示分屏预览框 | `showSplitWindow` | **开** | 就是 `FootprintWindow` 那个蓝框；关掉则拖动无预览 |
| 窗口居中 | `centerStatus` | 开 | `CenterCalculation` + `CenteringFixedSizedWindowMover`（小窗口不拉伸，改居中） |
| 移动到下个显示器 | `nextDisplayStatus` | 开 | `NextPrevDisplayCalculation` / `moveToAdjacentDisplay` |
| 移动到上个显示器 | `prevDisplayStatus` | 开 | 同上 |
| 分屏岛配色 | `floatingColor` | `0`（灰） | 资产 `FloatingGreyColor` / `FloatingBlueColor` / `FloatingActiveColor` |
| 预留台前调度空间 | `respectStageManager` | **开** | 拖动流程里有独立的 `drag.stageManager` 阶段 |
| 排除 App | `exclusionApps` | `[]` | JSON 数组，模型是 `ExclusionAppModel { id:Int, appName, appStatus:Bool, appPath }` |

## 三、窗口可见性 / 隐藏

| 界面标签 | 设置键 | 实测默认 | 说明 |
|---------|--------|:-------:|------|
| 隐藏所有窗口 | `hiddenAllWindowStatus` | 开 | `HiddenAllRestoreSnapshot` + `HiddenAllRestoreSnapshotItem`（记 space / 轴向序 / cgWindowId / pid 以便还原） |
| 隐藏其他窗口 | `hiddenOtherWindowsStatus` | 开 | 摇动窗口触发 |
| 悬浮窗口（`Wins 会排除如下 App…`） | 随 `exclusionApps` | — | |
| 退出软件 | — | — | |

## 四、Dock 相关

| 界面标签 | 设置键 | 实测默认 | 说明 |
|---------|--------|:-------:|------|
| Dock 锁定屏幕 | `dockDisplayLock.enabled` + `dockDisplayLock.targetUUID(s)` | 未启用 | `DockDisplayLockController`（25 ivar）；`Prerequisite` = `{dockAtBottom, dockAutoHideDisabled, separateSpacesEnabled}`；`MoveError` 有 7 种失败：`prerequisitesNotMet / verificationFailed / displayDisconnected / accessibilityPermissionRequired / noReachableDockEdge / eventSourceUnavailable / dockProcessChanged` |
| （无标签，行为开关） | `moveDockToThisDisplayStatus` | 开 | 把 Dock 移到鼠标所在显示器 |
| （无标签） | `dockDisplayLock.noRestartMigrationCompleted` | `1` | 迁移标记位 |

## 五、其它

| 界面标签 | 设置键 | 实测默认 |
|---------|--------|:-------:|
| 开机启动 | `launchOnLogin` | `1` |
| 检查新版本 | Sparkle `SU*` | 自动 |
| 授权 | `purchaseActived` / `purchaseRemainDays` | `0` / `1`（试用中） |
| 解绑设备 | Paddle `Paddle-Wins-781505-SD` | — |
| 各功能详细日志 | `*VerboseLog`（edgeSnap 无、dockLock/dockPreview/flickDock/hiddenAllWindow/hiddenOtherWindows/missionControlPro/commandTabPlus/windowDragPerf） | 全 `0` |

**`*VerboseLog` 是一组很好的设计参考**：每个子系统一个开关，默认关，出问题时让用户单独打开而不淹没日志。我们的 `DiagnosticLogService` 可以直接沿用这个模式。

## 六、内置布局（实测的完整内容）

`snappingIslandLayouts` 里**只有 4 个内置布局**。这修正了从类名（62 个 `*Calculation`）得出的"他们有几十种布局"的猜测——**计算类 ≠ 用户可见布局**。

```json
[{"id":"built-in-halves","title":"Halves","isBuiltIn":true,"segments":[
   {"id":"left-half","actionRawValue":0,"legacySplitTypeRawValue":0,"rect":{"x":0,"y":0,"width":0.5,"height":1}},
   {"id":"right-half","actionRawValue":1,"legacySplitTypeRawValue":1,"rect":{"x":0.5,"y":0,"width":0.5,"height":1}}]},

 {"id":"built-in-thirds","title":"Thirds","isBuiltIn":true,"segments":[
   {"id":"first-two-thirds","actionRawValue":21,"legacySplitTypeRawValue":2,"rect":{"x":0,"y":0,"width":0.66,"height":1}},
   {"id":"last-third","actionRawValue":24,"legacySplitTypeRawValue":3,"rect":{"x":0.66,"y":0,"width":0.34,"height":1}}]},

 {"id":"built-in-right-stack","title":"Right Stack","isBuiltIn":true,"segments":[
   {"id":"left-half","actionRawValue":0,...},
   {"id":"top-right","actionRawValue":16,"legacySplitTypeRawValue":5,"rect":{"x":0.5,"y":0.5,"width":0.5,"height":0.5}},
   {"id":"bottom-right","actionRawValue":14,"legacySplitTypeRawValue":6,"rect":{"x":0.5,"y":0,"width":0.5,"height":0.5}}]},

 {"id":"built-in-quadrants","title":"Quadrants","isBuiltIn":true,"segments":[
   {"id":"top-left","actionRawValue":15,"rect":{"x":0,"y":0.5,"width":0.5,"height":0.5}},
   {"id":"bottom-left","actionRawValue":13,"rect":{"x":0,"y":0,"width":0.5,"height":0.5}},
   {"id":"top-right","actionRawValue":16,"rect":{"x":0.5,"y":0.5,"width":0.5,"height":0.5}},
   {"id":"bottom-right","actionRawValue":14,"rect":{"x":0.5,"y":0,"width":0.5,"height":0.5}}]}]
```

三个必须注意的细节：

1. **`rect` 是归一化的，但 y 轴向上（Cocoa 语义）**。判定依据：`top-left` 的 `y = 0.5`，`bottom-left` 的 `y = 0`。写我们的实现时如果混用 flipped 坐标，会整体上下镜像——这是最容易踩的坑。
2. **内置的 "Thirds" 不是三等分，而是 2/3 + 1/3**（`0.66` / `0.34`）。三等分只存在于快捷动作里。
3. **`actionRawValue` 与 `legacySplitTypeRawValue` 是两套独立编号**。实测映射：

| `actionRawValue` | 语义 |
|--:|------|
| 0 / 1 | 左半 / 右半 |
| 13 / 14 / 15 / 16 | 左下 / 右下 / 左上 / 右上 |
| 21 / 24 | 前 2/3 / 后 1/3 |

`legacySplitTypeRawValue` 0–10 是旧版枚举（0=左半,1=右半,2=前2/3,3=后1/3,4=左半,5=右上,6=右下,7=左上,8=左下,9=右上,10=右下），用于兼容旧配置的读入。

`snappingIslandSavedPlacements = null` —— 用户自定义布局存这里（`SnappingIslandSavedPlacement { id, title, rect, createdAt, isBuiltIn }`）。

## 七、我们 vs Wins（现状对照）

最后核对：**2026-09-15**，依据代码工作树逐条核对，不是凭早期结论推断。
本次核对的背景：上一版「全部完成」的结论不成立，用户实测后发现多处链路未接、手感不对；
交互修复的经过与证据在 `07-interaction-repair.md`。

状态口径：

- **对齐** — 能力存在，行为与 Wins 同一意图。
- **偏离** — 有意用另一种实现达到同一目的，理由写在括号里；不是缺漏。
- **未做** — 尚未实现。
- **待实测** — 代码在，但没在真实机器/真实窗口上验证过。

### 7.1 分屏

| 能力 | Wins | 我们 | 状态 |
|------|:----:|------|:----:|
| 边缘 / 角 / 三分 / 跨屏 / 最大化 / 还原 / 居中 / 最小化 / 关窗 / 退 App | 有 | 21 个 action（`WindowSnapAction`），全部可在快捷键列表里单独录制 | 对齐 |
| 拖动到边缘触发 | `SnappingManager` 监听拖动 | `WindowDragMonitorService`（listen-only 鼠标 tap）+ 纯 `SnapZonePolicy` | 对齐 |
| 边缘分区粒度 | `SnapAreaDetector` + `SnapAreaOption`（逐区域可关）；具体分区数在拆解档案里**未确认** | `SnapEdgeRegionCatalog`：四角 4 + 左右侧边各三段（上中下）4 + 底边五段 5 + 顶部满屏 1 = 14 种落位矩形 | 对齐（我方数字已核对代码） |
| 拖动预览（footprint） | 有，可关 | 毛玻璃 `NSVisualEffectView`，从被拖窗口矩形生长到目标；换目标连续变形而非重开 | 对齐 |
| 悬浮分屏岛 | 有 | `SnapIslandController` + 直接可投放的布局窗格（无需先选布局） | 对齐 |
| 自定义布局 / 网格选择器 / 保存位置 | 有 | 8×8 编辑器：多区域、移动、缩放、删除、撤销、编辑已有布局；保存位置有创建入口 | 对齐 |
| 间距（margin） | 有，opt-in | `SnapMargins`，同时作用于落位与触发区；无间距时才走系统菜单项 | 对齐 |
| 排除 App | 有，默认排除 35 个 | 内置风险清单（可关）+ 用户列表；Wins 的 35 个改成「推荐清单，一键添加」 | 偏离（默认排除 Chrome/Finder 会让功能看起来是坏的） |
| 移动策略链（Standard / Quantized / BestEffort / Centering） | 四条 | `WindowPlacementAdjustment`：按实际接受的尺寸校正外侧边缘；不可缩放窗口改为居中 | 部分（不是四条具名链） |
| 系统分屏已施加边距的观测（`isApplyingMarginFromSystem`） | 观测后不叠加 | 首次开启时关掉系统边缘拖拽一次，并常驻冲突提示 + 一键修正 | 偏离（一套手势不该有两个实现） |
| 台前调度避让（`respectStageManager`） | 有，默认开 | 无 | **未做** |

### 7.2 窗口可见性与快捷键

| 能力 | Wins | 我们 | 状态 |
|------|:----:|------|:----:|
| 隐藏所有 / 隐藏其他窗口 | 逐窗口快照后还原 | `WindowVisibilityService`，`NSRunningApplication.hide()`，只还原自己隐藏的 | 偏离（还原后的叠放顺序由 macOS 决定） |
| 摇动窗口隐藏其他窗口 | 有，默认开 | `DragShakeDetector`（纯函数，假时钟可测），默认开 | 对齐 |
| 快捷键可录制 | 有 | 21 个动作 + 3 个可见性命令 + 自定义区域；`KeyComboRecorder` | 对齐 |
| 调度中心 Pro（关窗 / 退 App） | 有，默认关 | `closeWindow` / `quitApplication` action，无默认快捷键，走正常关闭/退出请求 | 对齐（同样默认不绑） |
| 逐子系统日志开关（`*VerboseLog`） | 每个子系统一个，默认关 | 无，只有统一的 `DiagnosticLogService` | **未做** |
| `EventMonitor` 统一封装 | 有 | 无，仍是各处手写 monitor | **未做** |

### 7.3 Dock 与切换器

| 能力 | Wins | 我们 | 状态 |
|------|:----:|------|:----:|
| 窗口列表 | **没有菜单栏图标** | 菜单栏「窗口 ▸」子菜单：聚焦 / 最小化 / 关闭 | 超出 Wins |
| Dock 悬停预览（缩略图） | 有，默认开，需屏幕录制 | `DockHoverMonitorService`（30 Hz 轮询）+ ScreenCaptureKit；无权限时仍可用，只是没有画面 | 对齐 |
| 预览里“有哪些窗口” | 每个 Dock 图标的窗口 = 该 App 的 AX 窗口列表（`DockItemWindow.axUiElement` + `cgWindowId`），再过子角色白名单等三层过滤 | `WindowListService`（AX 窗口 + 同一套 `SnapWindowEligibility`）∪ `WindowPreviewMerge`（补上 AX 看不见、但自己带标题的 WindowServer 窗口） | 对齐（本机实测：微信 9→2、Chrome 9→3、Xcode 2→1，全系统 49→21 个窗口而 App 数不变） |
| Cmd-Tab Plus | 有，默认开 | 窗口级切换器，`⌘` 松开提交；无权限时用标题降级 | 对齐 |
| Dock 窗口反转（`enableFlickDock`） | 有，默认关 | **已实现**：`DockClickPolicy`（纯决策 + 点/拖判别）+ `DockClickService`（被动 NSEvent 监视）+ `WindowMinimizeService`（AX 最小化/还原），默认开 | 对齐（有差异，见 `docs/dock-click-collapse.md`） |
| Dock 锁定屏幕 | 有，未启用 | 无 | 未做（与产品定位不符） |
| 把 Dock 移到鼠标所在显示器 | 有 | 无 | 未做（与产品定位不符） |

### 7.4 明确超出 Wins 的地方

不是对齐项，记下来以免以后被当成「和 Wins 不一致」而改回去。

- **真三等分**：Wins 的 "Thirds" 其实是 2/3 + 1/3；我们三种三分之一都有。
- **8 个内置布局**（Wins 4 个），且内置布局之外的区域可直接保存为位置。
- **菜单栏窗口列表**：Wins 是 prefpane-only，没有菜单栏图标。
- **屏幕录制三态模型**：`granted / denied / requiresRestart`，Wins 只有 granted / not。
- **Reduce Motion 贯穿**：预览、岛、动画驱动都读同一个开关。

### 7.5 与 Wins 一起跑会互相盖掉

用户机器上 Wins 与本产品可能同时在跑，且 Wins 的 `edgeSnap` 默认开。
两套实现争同一次拖动时**后完成的那一个生效**，结果与 bug 不可区分。
`SnapConflictDetector` 会点名正在运行的同类工具，设置页也只做提示与一键关闭系统自带边缘拖拽，
**不会**去关第三方 App 的开关。单独验收时必须先关掉另一方的边缘分屏。

### 7.6 授权 / 更新（不动）

| 能力 | Wins | 我们 | 状态 |
|------|:----:|------|:----:|
| 授权 | Paddle | 自研 `LicenseCodec` + `LicenseValidator`（离线 Ed25519） | **不动** |
| 更新 | Sparkle | `UpdateService` + R2 通道 + GitHub 回退 | **不动** |
