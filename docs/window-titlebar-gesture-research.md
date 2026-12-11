# 窗口标题栏手势：AX 边界实测与设计约束

**标题栏手势不存在"通用精确解"。** 标题栏在 Accessibility 层根本不存在（Electron 与原生 App 实测均为 `nil`），任何跨进程工具都只能做启发式判断。现行实现（`TitlebarGestureService` + `WindowGestureTargeting` + `WindowSnapGeometry`）由四条硬规则组成：① 用每个窗口暴露的红绿灯按钮簇现算标题栏高度（无红绿灯时退回 `44pt`）；② 拒绝在交互控件或红绿灯簇内起手；③ 忽略惯性滚动阶段，且仅横向左右滑动支持免修饰键直接吸附；④ 按住 **Fn** 修饰键时切换为 `SnapGestureZone.pointer`（作用于指针下的窗口并放行纵向最大化/最小化手势），在手势 `ended` / `cancelled` 时无条件收起预览。

## 一、实测数据（macOS 26.4，5K 显示器）

### 1.1 标题栏在 Accessibility 层不存在

| App | 类型 | `AXTitlebar` | `AXTitleUIElement` | 顶带命中测试返回 |
|---|---|---|---|---|
| cmux | 原生 | nil | nil | `AXGroup` / `AXTextArea` |
| VS Code | Electron | nil | nil | `AXGroup` / `AXScrollArea` |
| ChatGPT | Electron | nil | nil | `AXGroup` / `AXTextArea` |
| Fork | 原生 | nil | nil | `AXGroup` |
| 访达（最大化窗口） | 原生 | nil | nil | — |

沿 AX 父链查找 `AXTitleBar` 角色或比对 `AXTitleUIElement` 在真实生态下永远命中不了。Electron 自定义标题栏是渲染进程里的网页 CSS `app-region: drag`（配合 `titleBarStyle: 'hidden' | 'hiddenInset' | 'customButtonsOnHover'`、`trafficLightPosition` 或 `setWindowButtonVisibility(false)`），在 AX 树里表现为 `AXGroup` / `AXScrollArea` / `AXTextArea`。跨进程没有任何 API 能直接回答"这个坐标点是不是拖拽区"。

### 1.2 固定 `44pt` 顶带在两头都失准

用红绿灯按钮簇反推每个 App 的真实标题栏高度：

```text
inset      = 红绿灯.minY − 窗口.minY
标题栏高度 ≈ 红绿灯.maxY + inset − 窗口.minY
```

| App | 红绿灯内缩 | 实测标题栏高度 | 相对固定 44pt 的偏差 |
|---|---|---:|---|
| cmux | 8pt | 32pt | 44pt 偏大 12pt，伸进内容区误触发 |
| VS Code | 9pt | 34pt | 44pt 偏大 10pt，伸进内容区误触发 |
| ChatGPT | 15pt | 46pt | 基本吻合 |
| Fork | 18pt | 52pt | 44pt 偏小 8pt，够不到统一工具栏下半部 |

### 1.3 红绿灯簇与顶带交互控件守卫

上述应用全部将 `AXCloseButton` / `AXMinimizeButton` / `AXFullScreenButton` 作为窗口子元素暴露并携带坐标，命中测试红点返回：

```text
cmux      → AXButton/AXCloseButton   （可直接识别）
VS Code   → AXButton/AXCloseButton   （可直接识别）
ChatGPT   → AXButton                 （无 subrole，但仍是按钮）
Fork      → AXGroup                  （只拿到按钮行容器）
```

因此"起手点是否在控件上"必须将命中测试（`WindowGestureTargeting.isOnControl`：`AXButton` / `AXTabGroup` / `AXSlider` 等视为控件，而 `AXScrollArea` / `AXTextArea` / `AXGroup` 不算控件以免误杀 Electron）与"是否落在红绿灯簇矩形内"结合使用。由于滚轮 tap 是 `listenOnly`（不吞事件），这道守卫确保在 VS Code 标签条、Chrome 标签栏或 Slack 搜索框上滑动时，不会出现"切换标签 + 窗口被吸附走"的叠加误触发。

### 1.4 触控板纵向滚动与纵向挥手不可分

触控板双指纵向滚动页面与纵向挥手在系统事件流里是同一串连续滚轮事件。真实使用日志统计显示，免修饰键时标题栏区域的纵向提交 100% 来自用户正常滚动页面时指针恰好停在标题栏带上（尤其是手指离开触控板后的惯性滑行尾巴继续累加位移）。

因此纵向与惯性遵循两条硬约束：

1. **惯性阶段（momentum phase）不计入手势位移**：手指离开触控板后的滑行尾巴一律忽略。
2. **免修饰键仅响应横向（左/右半屏），纵向（最大化/最小化）必须按住 Fn**：标题栏本身不消费横向滚动，左右挥手无歧义；上下挥手仅在按住 **Fn** 时生效。

## 二、行业参照与边缘所有权

- **Swish**：在标题栏/Dock/菜单栏双指滑动触发分屏，闭源且未公开自定义标题栏识别方案。
- **BetterTouchTool 社区 "Swish-Style" 预设**：正面承认标题栏识别边界，引入**按住 Fn 在屏幕任意位置操作指针下窗口**的修饰键通道；同时暴露过快速滑动时预览窗卡住不消失的通病（因此 `TitlebarGestureService.endPreviewSession()` 在 `ended` / `cancelled` 时无条件收起预览）。
- **Rectangle / Magnet**：完全不碰标题栏滚轮，仅做快捷键与拖拽到屏幕边缘（用重复快捷键在 1/2 → 2/3 → 1/3 间循环）。
- **macOS 15+ 原生边缘平铺协同**：系统 `com.apple.WindowManager` 的 `EnableTilingByEdgeDrag` 与 `EnableTopTilingByEdgeDrag` 不能与 Light Stats 边缘拖拽同时开启。`SnapConfiguration.edgeOwner` 将边缘拖拽收敛为「Light Stats / macOS 自带」二选一，由 `SystemWindowTilingSetting` 在所有权切换时同步系统开关，并在外部改动产生冲突时于设置页提示一键修复。

## 三、现行代码与诊断落点

| 职责 | 代码位置 |
|---|---|
| 红绿灯簇提取与控件守卫 | `Light Stats/Services/WindowGestureTargeting.swift` |
| 标题栏高度反推（无红绿灯回退 `44pt`） | `Light Stats/Services/WindowSnapGeometry.swift` (`titlebarHeight(windowFrame:trafficLights:)`) |
| 滚轮监听、惯性过滤、Fn 修饰键与预览收尾 | `Light Stats/Services/TitlebarGestureService.swift` |
| 边缘拖拽二选一与 `com.apple.WindowManager` 同步 | `Light Stats/Services/SystemWindowTilingSetting.swift`, `Light Stats/Models/SnapConfiguration.swift` |
| 诊断埋点 | `windowManagement` 类别携带 `zone`（`titlebar` / `pointer`）及 `gestureRejected` 原因码（`notTitlebar` / `control` / `noWindow` / `noElement` / `noWindowFrame`） |

## 四、参考来源

- Electron Custom Title Bar 文档：<https://www.electronjs.org/docs/latest/tutorial/custom-title-bar>
- Swish：<https://highlyopinionated.co/swish/> · <https://macoswm.com/wm/swish>
- BetterTouchTool "Swish-Style Window Management"：<https://community.folivora.ai/t/swish-style-window-management-for-bettertouchtool/46437>
- Rectangle：<https://rectangleapp.com/>
