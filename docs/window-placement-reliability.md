# 窗口摆放的可靠性：几何、写入，与"官方那条路"的关系

> 状态（2026-09-17，本机 macOS 26.4）：**几何层已加固并覆盖测试**（见"六、测试网"与"七、实施结果"）；
> **台前调度未实测**；诊断日志、原生命令优先级、超宽屏比例三项未做。
>
> 结论先行：**"官方更稳"不是因为它 bug 少，而是因为它根本不自己算几何** —— 它按下窗口自己
> AppKit 平铺代码对应的菜单项，坐标由窗口自己算。所以要比的不是稳定性，而是"自己算坐标"这件
> 事在三个层次上的可靠性。其中几何层我们可以做到和它一样、并且**能被测试证明**；App 行为层
> 我们永远赢不过它；目前已知的几何差异只剩台前调度一处，且**尚未实测**。

## 一、两条路径

摆一个窗口（例如"移到左半屏"）有两条互斥的实现：

**路径 A — 引擎自己算并写。**

```
WindowPlacementEngine.place(request)
  → resolvedFrame(for:screen:margins:currentSize:)   // 纯函数，算出目标矩形
  → 写 AXPosition / AXSize
  → 读回 achieved frame，被 App 夹住时用 WindowPlacementAdjustment 修正一次
```

**路径 B — 按 macOS 自己注入的窗口菜单项。**

```
NativeWindowTilingService.perform(command, processID:)
  → 在目标 App 的「窗口」菜单里找 AXIdentifier 为 _zoomLeft: / _zoomFill: 之类的项
  → AXUIElementPerformAction(item, kAXPressAction)
  → 坐标由 macOS 自己算、自己动画
```

路径 B **不接受任何几何参数** —— 系统只有固定的十几条命令，没有"把窗口摆到矩形 R"这种 API。
"把我们的布局交给 macOS 去摆"在技术上不成立。

`NativeTilingCommand.matching(_:)` 的覆盖范围正好 11 个动作：左半、右半、上半、下半、四角、
`_zoomFill:`（最大化）、`_zoomCenter:`（居中）、`_zoomUntile:`（还原）。三分、切显示器、最小化
以及**所有 `.region` 目标**（布局的每个格子、网格编辑器建的自定义布局、保存的区域）都返回 `nil`
—— 它们没有原生版本，永远走引擎。

**什么时候会走路径 B**：`WindowSnappingService.nativeCommand(for:)` 要求
`configuration.prefersNativeTiling`，而该值当前是 `edgeOwner == .system` 的**推导值**
（`SnapConfiguration`，没有单独设置项）。也就是说，只有把"拖到边缘由谁处理"交给 macOS 时，
快捷键的那 11 个动作才会走系统命令；其余情况下连这 11 个也走引擎。

## 二、出错只可能发生在三个地方

| 层 | 症状 | 现状 |
|---|---|---|
| **几何：算得对不对** | 窗口摆到别的屏、整体偏移一块屏的高度、左半屏盖住 Dock、越出可视区 | 引擎以 `NSScreen.visibleFrame` 为唯一来源；系统那条路由 macOS 自己算（同一份规则，但含我们看不到的因素）；**唯一可疑的差异是台前调度**（见五） |
| **写入：写进去有没有生效** | 数字发出去了，窗口没动 | 写完读回，被夹住时修正一次；仍不动则报 `unmoved` / `localClamped` 进诊断 |
| **App 自身限制** | App 有最小尺寸、拒绝平铺、自绘窗口 | 赢不过，只能"由 App 自己决定"（即路径 B）。这是路径 B 存在的全部理由 |

## 三、分辨率不是变量

Accessibility 坐标与 `NSScreen` 坐标都是**点**，不是像素：

- 4K 屏在默认缩放下是 1920×1080 点，"更多空间"下是 2560×1440 点；
- 2x / 1x 只改变 `backingScaleFactor`，不影响 `frame` / `visibleFrame` 的数值。

算法始终是"可视区宽度除以 2"，与点数大小无关。**8K 屏不会比 1080P 屏更容易算错。** 像素世界
只出现在窗口缩略图那边（`WindowThumbnailService.pixelWidth(for:)` 已把截取宽度夹在 120–720px）。

## 四、多屏才是真风险

### 4.1 坐标原点不是"这块屏幕的左上角"

它是**整个桌面空间的原点**，位于主屏（带菜单栏那块）左上角。所以主屏左边那块屏的 `x` 是负数，
主屏上方那块屏的 `y` 是负数。每次 Accessibility ↔ Cocoa 转换都要问"以哪块屏的高度为基准"。

### 4.2 曾经的缺陷与既往 bug

历史上这里出过一次真实故障：有外接屏排在主屏上方时，基准取成了"最高的那块屏"，于是**所有窗口
整体偏移了那块屏的高度**（`WindowSnapGeometryTests` 的注释记录了这次故障）。规则随后被写死为
"必须是主屏的 `frame.maxY`"。

但同一个事实仍有两处独立写法（本次修复前）：

```swift
// 一：找原点在 (0,0) 的那块屏，找不到就兜底 0
static func flipReferenceMaxY() -> CGFloat {
    cachedScreens().first { $0.frame.origin == .zero }?.frame.height ?? 0
}
// 二：系统列表里的第一块屏
let reference = systemScreens.first?.frame.maxY ?? 0
```

正常配置下两者相等（主屏原点就是 `(0,0)`），所以一直没暴露。风险在于：兜底值 `0` 一旦真的走到，
**所有坐标翻转全错**，而它是 `toCocoa` / `toAccessibility` 的唯一来源 —— 错一次预览框和实际落点
就会分家。

## 五、台前调度：未实测

**这一节记录的是“未做”，不是“决定不做”。** 台前调度只在开启时才会改变可见区域，关闭时测不出来，
所以到现在还没有数字。

**本机当前状态**（2026-09-17 读取）：

```
com.apple.WindowManager:
  EnableTilingByEdgeDrag      = 0
  EnableTopTilingByEdgeDrag   = 0
  GloballyEnabled             = 缺失 → 台前调度当前关闭
```

**尚未确认、也尚未能确认的两件事**（台前调度关闭时无法测量）：

1. 台前调度开启时，`NSScreen.visibleFrame` **是否已经扣掉**那条侧边条。如果扣了，就什么都不用做。
2. 如果没有扣，差多少、差在哪条边。

**要测就按这个顺序：**

1. 打开台前调度（会改变桌面行为，需用户同意）；
2. 打印每块屏的 `frame` / `visibleFrame`，与开启前对比；
3. 对同一个窗口分别用引擎摆左半、用 `_zoomLeft:` 摆左半，各读回 frame 比较；
4. 结论写回本文档，再决定是补偿、自动切原生命令，还是仅在设置里提示。

**在测出数字之前，这条差异只能算假设，不应写进任何面向用户的文案。**

## 六、测试网：显示器排列可以穷举

几何在本项目里是纯函数，输入全是值：

```
WindowSnapGeometry.flip(_:aboutMaxY:)
SnapGridGeometry.frame(for:in:margins:)
WindowPlacementEngine.resolvedFrame(for:screen:margins:currentSize:preferredSize:)
ScreenGeometryProvider.referenceMaxY(cocoaFrames:)
ScreenGeometryProvider.snapshot(cocoaFrames:)          // 本次新增
```

所以"接四块屏"不是测试的前提。`LightStatsTests/ScreenGeometryMatrixTests.swift` 用一组虚构排列
覆盖矩阵：

```
排列（Cocoa）: 4K 主屏(菜单栏 + 左侧 Dock) + 上方 5K + 左 1080p + 右 32:9 带鱼屏
× 动作: 对半 / 四角 / 三分 / 最大化 / 居中 / 跨屏转移
× 不变量: 落在本屏可视区内、相邻半屏相接、三分覆盖整宽、翻转后可视区仍在物理屏内
```

11 个用例，每个对应一条产品规则：

| 用例 | 钉住的规则 |
|---|---|
| `testReferenceFollowsTheFirstDisplayWhateverItsOrigin` | 参考是系统列表第一块屏，与它是否在原点无关 |
| `testReferenceWithoutDisplaysIsZero` | 无显示器 → 0（原兜底值，现在只有一条规则） |
| `testThePrimaryDisplaySitsAtAccessibilityOrigin` | 主屏落在坐标原点；用最高屏当参考会把它推到 y=2880 |
| `testAnArrangementOrdersTopToBottomThenLeftToRight` | 排序与四块屏的 AX 矩形 |
| `testVisibleFrameFlipsWithItsMenuBarAndDockInsets` | 菜单栏 / Dock 内缩翻转后完好，且不越出物理屏 |
| `testEveryActionLandsInsideTheVisibleFrameOnEveryDisplay` | 15 个动作 × 4 块屏全部在可视区内 |
| `testHalvesAndThirdsDivideTheVisibleFrameNotTheDisplay` | Dock 在左时左半从可视区左边界开始，不是 0 |
| `testHalvesAndQuartersHoldOnAnUltrawideAndOnAFullDisplay` | 32:9 与 5K 上的对半 / 四角 / 最大化 |
| `testCenteringUsesTheVisibleMiddle` | 居中用可视区中点 |
| `testTransferBetweenDisplaysWithDifferentAspectRatios` | 16:9 → 32:9 保比例且不越界 |
| `testDragBoundariesUseTheVisibleTopAndThePhysicalSides` | 顶边量可视区、左右量物理边 |

官方那条路是黑盒，测不了。这是"能不能更稳"里唯一我们占优的部分。

## 七、实施结果（2026-09-17）

**已做**：统一翻转参考高度。

- `ScreenGeometryProvider` 新增 `Snapshot { screens, referenceMaxY }`，缓存连参考高度一起存 ——
  消除"同一事实两处独立假设"。
- 新增纯函数 `referenceMaxY(cocoaFrames:)`：**系统列表第一块屏的 `frame.maxY`**，刻意不看 origin。
- 新增纯函数 `snapshot(cocoaFrames:)`：Cocoa 矩形数组 → Accessibility 空间排序快照，不再依赖
  `NSScreen`。
- 删除无调用方的 `screens()`，以及只为它服务的 `SnapScreenGeometry.init(screen:referenceMaxY:index:)`。

**验证**：`ScreenGeometryMatrixTests` 11/11 通过；全量 `./script/test.sh` 675/675 通过；两个文件
`swiftlint lint --strict` 干净。

## 八、未做项

| 项 | 不做的后果 |
|---|---|
| 台前调度避让 | 开启它的用户在用引擎摆放时，结果可能与系统差一条（**差异量级未实测**） |
| 诊断日志补三个矩形（目标 / achieved / 该屏 visibleFrame） | 收到"窗口摆歪了"的报告时，无法区分是几何错还是 App 夹的 |
| 原生命令改"可用即优先"（**仅快捷键路径**） | "和系统完全一致"只在把拖拽整个交给 macOS 时才拿得到 |
| 超宽屏角落比例加下限 / 上限 | `cornerWidthRatio = 0.18` 在 5120pt 宽的屏上是 921pt，边角判定手感怪（数学无误） |

### 为什么原生命令不能用于拖拽路径

`NativeWindowTilingService.perform` 第一行是 `guard isActive(processID)`：那个菜单项作用于目标
App **自己的 key window**，AX 可以对后台 App 的菜单项返回 `.success` 却什么都不做。而拖拽一个
后台窗口到边缘时，窗口所属 App 往往不是前台 —— 要用原生命令就得先激活它，那是用户没要求的可见
副作用。其次，按下不代表生效（灰掉的项也接受按下），系统又是真的带动画移动窗口，所以要等约
600ms 再回读 frame 才能判断，失败则回落引擎（`WindowSnappingService.confirmNativePlacement`）。
这两条决定了它只能当加速器，而不是默认路径。

## 附：代码位置

```
Light Stats/Services/ScreenGeometryProvider.swift     翻转、参考高度、快照
Light Stats/Services/WindowSnapGeometry.swift         纯几何 + flip + transferredFrame
Light Stats/Services/SnapGridGeometry.swift           归一化矩形 → 屏幕矩形 + 间距规则
Light Stats/Services/WindowPlacementEngine.swift      唯一写别人家窗口 frame 的地方
Light Stats/Services/WindowSnappingService.swift      编排、原生/引擎分支、600ms 确认
Light Stats/Services/NativeWindowTilingService.swift  窗口菜单项查找与按下
LightStatsTests/ScreenGeometryMatrixTests.swift       显示器排列矩阵（本文档的对象）
```
