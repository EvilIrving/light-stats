# Project Memory

## 实机验证统一使用本机正式版与 M5 Pro 传感器回退边界 · 2026-12-19 23:12 · Antigravity

用户明确规定：本机一切实机构建与交互验证统一运行 `./script/local-run.sh`（Developer ID Release 签名，直接安装并启动 `/Applications/Light Stats.app`，复用已授予的生产版 TCC 与 Finder 扩展身份），不再使用 `./script/dev-run.sh` 或 `Light Stats Dev.app` 做验证（本条取代此前「本地开发版与生产同构包运行边界」中日常跑 `dev-run.sh` 的旧约定；单元测试仍走 `./script/test.sh`）。

本机 M5 Pro 硬件采集实测结论与长期约束：
1. **M4/M5 系芯片 CPU 温度回退（`HIDThermalSensorService` + `HIDThermalSensorPolicy`）**：M5 Pro 的 `AppleSMC` 对既有 13 个 `Tp*`/`Te*`/`Tf*` 温度键全部返回 `kSMCKeyNotFound`（`132`）。`SMCInfo.getCPUTemperatureProbe()` 在 SMC 无有效读数时回退到 `dlsym` 惰性解析的 `IOHIDEventSystemClient`（`PrimaryUsagePage: 0xff00, PrimaryUsage: 5`，事件类型 `15`、浮点字段 `15 << 16`，诊断原因码 `hidThermalRead`，复用持久会话与预筛服务句柄避免每轮重复 IPC 枚举）。白名单前缀严格限定为芯片核心热敏通道（`pmu tdie`、`pacc/eacc/soc/cpu mtr temp sensor`），剔除恒定 `51.82°C` 校准通道 `PMU tcal`、断连负值通道 `PMU tdev*`、SSD `NAND*` 与电池电量计温度。
2. **接电源停充时的整机功耗（`PowerService.resolvePowerWatts` + SMC `PSTR`）**：开启 80% 充电上限（`acNotCharging`）或充满插电时，电芯电流 `InstantAmperage` 为 `0`，若按 `|InstantAmperage| × Voltage` 计算并接受 `>= 0` 会错误显示 `0.0W`。解析顺序固定为 `PowerTelemetryData["SystemLoad"]`（mW → W）→ `SystemPowerIn` → 非零电芯充放电功率（`> 0.05W`）→ `BatteryPower` → SMC `PSTR` 整机总功耗键。
3. **`libIOReport.dylib` 非特权限制与可变字典陷阱**：M5 Pro 非 root 下 `Energy Model` 仅 `GPU Energy` 非零（`CPU Energy`、`ANE0`、`DRAM0` 恒为 `0`），不能替代 `SystemLoad` / `PSTR`；且 `IOReportChannelGetChannelName` 内部会向入参字典写入缓存键值，若把 `CFDictionary` 先桥接成 Swift `[String: Any]` 再传回 C 函数会触发不可变 `_SwiftDeferredNSDictionary` 异常崩溃。

## 开发版与生产版双通道物理隔离及本地持久签名锚点 · 2026-12-19 03:42 · Antigravity

macOS 的 TCC（辅助功能、屏幕录制、输入监控）以 `Bundle ID` 为主键校验签名 `csreq`，`pkd`（FinderSync 扩展）与 `CFMessagePort` 按扩展 ID 和 App Group 端口名全局互斥。开发版若与生产版共用 `cain.com.light-stats`，任何无 Developer ID 证书的构建或 Xcode Debug 运行都会冲掉 `/Applications/Light Stats.app` 已授予的生产版权限、导致系统权限列表出现同名重复项并使 Finder 扩展失效；而裸 ad-hoc（`codesign -s -`）签名会把 Designated Requirement 绑死在二进制 `cdhash` 上，每次改代码重编都会使开发版自身权限失效。

全链路隔离与持久授权机制：
1. **双通道身份完全隔离**：
   - **生产通道（`Release` / `build.sh` / `local-run.sh`）**：`cain.com.light-stats`（显示名 `Light Stats`）、扩展 `cain.com.light-stats.FinderMenuExtension`、App Group `QZZ878S3NS.com.light-stats.shared`（`LightStats.entitlements` / `FinderMenuExtension.entitlements`）、数据目录 `Application Support/Light Stats`。
   - **开发通道（`Debug` / `./script/dev-run.sh`）**：`cain.com.light-stats.dev`（显示名 `Light Stats Dev`，安装至 `/Applications/Light Stats Dev.app`）、扩展 `cain.com.light-stats.dev.FinderMenuExtension`、App Group `QZZ878S3NS.com.light-stats.dev.shared`（`LightStats.dev.entitlements` / `FinderMenuExtension.dev.entitlements`）、数据目录 `Application Support/Light Stats Dev`。`AppRuntimeIdentity` 与 `FinderMenuShared.endpoints` 根据进程 `Bundle.main.bundleIdentifier` 自动切换 App Group、Mach 端口名、分布式通知与日志子系统，两个版本可同时并排运行且互不干扰。
2. **本机持久开发签名锚点（免 Apple 证书跨重编保权）**：`./script/dev-run.sh` 在 `~/.config/light-stats-dev/signing.keychain-db`（独立 keychain，不污染全局 `security list-keychains`，永不入库）首次生成并永久复用 10 年期代码签名证书 `Light Stats Dev Signing`。签名产物的 Designated Requirement 恒定为 `identifier "cain.com.light-stats.dev" and certificate leaf = H"<固定证书指纹>"`（不含 `cdhash`），首次在系统设置给 `Light Stats Dev` 授权后，后续无限次重编（含 `--release` 优化构建）均自动继承权限；进程重启按完整安装路径匹配，绝不杀死正在运行的生产版。

## 全窗口居中网格切换器与触控板停顿切屏架构 · 2026-12-19 03:42 · Antigravity

窗口切换器（`⌘Tab` 与触控板切屏共用）仅保留全窗口居中网格一种形态（`AppSwitcherGridLayout` + `AppSwitcherGridView` + `@Observable` `AppSwitcherPanelState`）：

- **跨应用真实窗口叠放排序（`ApplicationOrdering.orderedWindows`）**：`WindowPreviewCatalog` 从 `WindowServerInventory.allWindows()` 注入全局从前到后 `zOrderRank`。当前前台焦点窗口固定在 `index 0`，其余非最小化窗口按真实跨应用 `zOrderRank` 排列（最小化窗口殿后），确保在多窗口应用与另一应用间往返时 `index 1` 始终是刚离开的那个跨应用窗口。
- **零首帧闪烁与停顿期提前预热**：`WindowThumbnailService` 维护 `OSAllocatedUnfairLock` 保护的 `nonisolated` 同步读镜像（`cachedThumbnail`），`WindowThumbnailView` 首帧同步直读内存位图并以 Retina `2x` 渲染，后台刷新原地替换像素而不置 `nil`；触控板多指刚落板进入 `holding` 计时的第 `0ms` 即触发前 12 个窗口并发预热，面板弹出瞬间缩略图已就绪。
- **原生多点触控流与按需事件吸收（`MultitouchTrackpadMonitor` + `TrackpadSwitcherService` + `TrackpadSwitcherGestureKernel`）**：WindowServer 在手指静止贴板时不派发 `CGEvent` `.gesture` 事件，且系统开启「三指拖移」时会把三指移动合成为 `leftMouseDown`/`leftMouseDragged` 并拉高全局左键状态。`MultitouchTrackpadMonitor` 通过 `dlsym` 惰性绑定 `MultitouchSupport.framework`（`96` 字节 `RawMTTouch` arm64 ABI，排除 Magic Mouse `familyID 112/113` 与 `majorAxis > 32` 掌根触点），平时零常驻 `CGEventTap` 直接收取 120 Hz 硬件触点；手指在 `holdRadius`（`3.2%` 板宽）内静止满内部配置的 `holdDuration`（默认 `0.35s`，手指数量固定 `3` 指且不在设置界面暴露指法或停顿参数）后，才在独立 `.userInteractive` 线程开启 `absorbTap`（成对吞掉会话内滚动与合成的三指拖移鼠标按下/抬起）并弹出网格。到点前一旦滑出静止半径即置入 `rejectedUntilLift` 直至抬手，日常三指拖移中途停顿不误触发；滑动阶段仅累加相邻两帧共有手指 ID 的增量位移，消除单指虚浮导致的重心跳格。

## 全量文案本土化与设计规范拆分 · 2026-10-11 · agent

全工程面向用户（可见）与面向研发设计（非可见）的文案遵循自然本土化与无说教原则：

1. **四语言 native 本土化原则**：各语言（`en`、`zh-Hans`、`ja`、`ko`）严格以 Apple HIG 规范和母语习惯为准，禁止逐字硬译：
   - 鼠标高亮定位：`快速定位光标` / `Locate Pointer` / `ポインタをハイライト` / `포인터 위치 찾기`
   - 额度折叠：`仅显示主额度` / `Show primary quota only` / `直近の利用枠のみ表示` / `주요 쿼터만 표시`
   - Dock 图标点击：`点击图标最小化` / `Click Icon to Minimize` / `アイコンクリックでウインドウを最小化` / `아이콘 클릭으로 윈도우 최소화`
   - 早期赠送特权：`一路同行` / `Early Supporter` / `早期サポーター特典` / `초기 서포터 혜택`
2. **用户视角文案**：不把硬件总线细节、竞争防御逻辑或工程师内心独白写进设置说明与界面文案，保持简明、客观。
3. **设计规范拆分**：官网视觉规范独立置于 `website/DESIGN.md`；客户端产品与 UI/UX 规范（无嵌套内容底板、等宽数字、`360×780` 几何与完整目录树）集中于 `docs/ui-layout-and-design.md`。

## macOS 隐藏与恢复必须读回状态，不能相信请求返回值 · 2026-09-17 01:16 · Codex

本机 macOS 26.4 实测：对无窗口的普通 App 调用 `NSRunningApplication.hide()` 返回 `false`，主 run loop 推进后 `isHidden` 却变为 `true`；`unhide()` 同样返回 `false`，实际又恢复可见。

`WindowVisibilityService` 以请求后的真实可见状态确认结果，在 `@MainActor` 串行处理操作并异步让出 run loop 等待 AppKit 刷新：请求返回 `false` 但状态到位算成功；返回 `true` 但状态未到位不算成功。恢复失败保留记录供重试；操作前已经隐藏的 App 不纳入恢复集合。恢复记录存于 `Application Support/Light Stats/WindowVisibility/hidden-applications.json`，校验 `(PID, BSD start time)`，既支持 App 重启后清理失配项，也防止 PID 复用误操作。关闭窗口管理则清除所有权记录但不主动恢复已隐藏应用。

单元测试用注入的应用快照和请求结果覆盖返回值与实际状态不一致的路径，不触碰用户真实窗口。诊断日志同时记录 `attempted`、`confirmed`、`requestReturnedFalse` 和 `tracked`。

## 私有 API 不做全局禁用 · 2026-09-14 · pi

产品规则：**私有 API 不是限制**。需要就用，按收益与稳定性单独评估，不设「尽量走公开 API」的隐含门槛，也不写辩护式注释——文档和代码注释只写它做什么、为什么非它不可、失败时怎么退化。处理方式固定为：`dlsym` 惰性解析、不直接链接、符号缺失时优雅退化。

当前两处核心应用：Apple Silicon 的 DDC 显示器亮度（`Services/DisplayControl/`），以及演示指针后台隐藏系统光标的 `SetsCursorInBackground`（`Services/BackgroundCursorControl.swift`）。

## 演示指针：钻石动态光标、三按手势与系统光标隐藏 · 2026-09-14 · pi

常驻演示指针直接替换光标本体，复用「快速定位光标」（Find My Mouse）的总开关、用户录制的触发键（左/右修饰键、`fn`、F 键或组合键，`FindMouseTriggerKey`）、Accessibility 权限与专用线程 listen-only `CGEventTap`：双按触发全屏聚光（第二次按下进入 `0.3s` 待定窗口，超时未三按才提交双按，避免三按时先闪出聚光；聚光 `4s` 静止自动淡出），三按切换常驻演示指针，再次三按、关闭开关、失权、会话失活或显示器睡眠时立即关闭。

素材采用 `Resources/Cursors/PresentationCursor<风格>.png` 五款配色（`768×1024` = 6 列 × 8 行 × `128px` 行主序单元格，48 帧，`50ms`/帧，`2.4s` 循环）。动画由 `CALayer` + `CAKeyframeAnimation(keyPath: "contents")`（`.discrete`，48 个 `keyTimes`）驱动，Swift 侧只在指针移动时挪动窗口。配色通过 `settings.presentationCursorStyle`（`PresentationCursorStyle` 五个 case）持久化，设置页展示裁自共用 `previewRect`（`96×128`，经 `StandaloneBitmap.croppedCopy` 独立拷贝，每款仅解码一次）的纯缩略图。

非显然约束（改动前必读）：
- **窗口盖不住系统光标**：WindowServer 将系统光标画在所有窗口层级之上，必须配 `CGDisplayHideCursor`。它是会话级引用计数，所有停止路径、`sessionDidResignActive` 与显示器休眠都必须配对 `CGDisplayShowCursor`。
- **后台 `LSUIElement` 必须开启 `SetsCursorInBackground`**：未设置该连接属性时，`LSUIElement` 后台进程调用 `CGDisplayHideCursor` 返回 `.success` 但屏幕上系统箭头不消失。`BackgroundCursorControl` 通过 `dlsym` 惰性解析 `CGSMainConnectionID` + `CGSSetConnectionProperty`（每进程仅执行一次），符号失效时退化为箭头叠加在钻石之上而不崩溃。
- **节流成对重宣示**：Dock 或窗口边缘缩放光标会无通知地夺回光标可见性并消费掉之前的 hide。指针移动按 `0.5s` 节流执行 `show + hide` **成对**调用，既恢复隐藏又保证全局 hide 计数恒定不漂移（严禁单调 `hide`）。
- **坐标系与透明度特征**：每款配色带独立的 `热点_128像素` 坐标，渲染尺寸 `64pt`（Retina 2x 像素对齐），窗口原点 `y = pointer.y - renderSize + hotspot.y`。48 帧仅钻面 RGB 高光变化，alpha 通道逐帧恒定，校验动画帧差异须比较 RGB 而非 alpha。
- **Bundle 资源防撞名**：同步文件夹资源会扁平拷贝进 bundle 根目录，光标致谢文件固定命名为 `ATTRIBUTION-PresentationCursor.txt`，避免与 `Resources/Icons/ATTRIBUTION.txt` 冲突。
- **`SettingsManager` 类体长度边界**：`SettingsManager` 主类体受 SwiftLint `type_body_length`（warning `500`，`--strict` 下即上限）约束，私有持久化与辅助逻辑放在同文件 `private extension` 中。

## Grok 统一计费省略 0% 标量的解析语义 · 2026-09-13 · grok

SuperGrok（`isUnifiedBillingUser: true`）通过 `GET https://cli-chat-proxy.grok.com/v1/billing?format=credits` 返回周窗口 `currentPeriod`（`USAGE_PERIOD_TYPE_WEEKLY`）与重置时间，但在用量为 0 时 proto3 JSON 会省略默认标量 `creditUsagePercent`（`0.0`），且 `onDemandCap.val` 为 `0`。不能把"有进行中周期但省略百分比"当成未知值，否则刚重置的账户会显示空条与 `—`。

同时不能拿 `/v1/billing` 中 `monthlyLimit.val == 0` 时的历史非零 `used.val` 去填充周进度条。解析优先级固定为：credits 已发布百分比（含 `productUsage`）→ 月度 `monthlyLimit > 0` 的 `used / limit` → 处于活跃周/月 `currentPeriod` 内推断为 `0%` 已用。

## 清理快捷键在指针处召唤面板 · 2026-09-13 · grok

面板默认锚定在菜单栏状态项下方。「输入设备 → 清理快捷键」使用 Carbon `RegisterEventHotKey`（默认 `⌃⌥⌘U`，可录制且必须含修饰键，默认关闭，无需辅助功能权限、不挂 `CGEventTap`）在当前鼠标指针处召唤同一块面板并切换到清理页；再按一次热键或点击面板外部即关闭。当面板处于指针锚点（`PanelAnchor.pointer`）时，点击菜单栏图标会将面板移回菜单栏图标下方而非直接关闭；已在图标下方时再次点击才关闭。位置由 `PanelPointerPlacement` 计算：顶边对齐指针、水平居中，并夹入当前屏幕 `visibleFrame`。

## 本地开发版与生产同构包运行边界 · 2026-12-19 · Antigravity

日常开发与实机交互验证统一运行 `./script/dev-run.sh`（独立安装 `/Applications/Light Stats Dev.app`，不触碰生产包进程与 TCC 权限）；仅在验证与线上 DMG 完全同构的 Developer ID 签名行为（且本机登录钥匙串已挂载 Developer ID 证书）时才运行 `./script/local-run.sh` 覆盖 `/Applications/Light Stats.app`。单元测试统一执行 `./script/test.sh`（无 Apple 证书时自动回退无签名 Debug 宿主，并在结束后清理非 `/Applications/` 与 `~/Applications/` 的临时 `FinderMenuExtension.appex` 注册），严禁裸跑 `xcodebuild test`。面板调试截图统一通过 DEBUG 构建下按住 `⌥Option` 点击菜单栏图标（`DebugSnapshot`）导出。

## 默认输入法只纠正切换后的短期漂移 · 2026-09-13 · grok

产品边界：在系统已安装的输入源中指定一个全局默认输入源，仅在切换应用后将漂移的输入源拉回默认；不做按应用/按网站规则，不做菜单栏输入法指示器，不改系统输入源列表。

`DefaultInputSourceService` 监听 `NSWorkspace.didActivateApplicationNotification`（无需辅助功能权限，默认关闭），核心判定收敛在纯函数 `DefaultInputSourcePolicy`：**仅在应用激活后的 `1.2s` 窗口内调用 `TISSelectInputSource` 纠正漂移**，激活窗口之外用户主动按 `Ctrl+Space` 的切换以及任何安全输入框（Secure Input）均不干预。未选定 `defaultInputSourceID` 时即使开关开启也不执行切换；已选输入源被系统移除时，设置页选择器保留占位项。

## 窗口摆放引擎、边缘拖拽所有权与标题栏手势边界 · 2026-09-17 · agent

- **自有引擎为主，系统菜单为可选加速**：`WindowPlacementEngine` 是全仓唯一允许写其他应用窗口 `AXPosition` / `AXSize` 的出口（写前临时挂起 `AXEnhancedUserInterface` 以免 Finder/Electron 静默忽略 `AXSize`，按 `size → position → size` 写入并读回校验，边距固定为 `SnapMargins.zero`）。拖拽分屏始终走自有引擎；快捷键与菜单仅在 `SnapConfiguration.edgeOwner == .system`（`prefersNativeTiling`）时才尝试通过 `NativeWindowTilingService` 按 `AXIdentifier`（如 `_zoomLeft:`、`_zoomFill:`，绝不匹配本地化菜单标题）触发系统平铺，等待约 `600ms` 动画落定后读回确认，未生效则回退自有引擎。
- **边缘拖拽单一所有者**：Light Stats 与 macOS 15+ `com.apple.WindowManager` 不能同时处理边缘拖拽。`SnapConfiguration.edgeOwner` 提供二选一，`SystemWindowTilingSetting.reconcile` 在所有权切换时同步系统开关，并在检测到外部手动修改冲突时提供一键修复。
- **坐标系唯一翻转基准**：Accessibility ↔ Cocoa 的 Y 轴翻转集中在 `ScreenGeometryProvider`，翻转基准高度固定取**主显示器（系统列表第一块屏）的 `frame.maxY`**，绝不取最高外接屏的 `maxY`。
- **标题栏手势启发式与 Fn 修饰键**：AppKit 与 Electron 窗口在 AX 层均无 `AXTitlebar`。`WindowGestureTargeting` 从窗口红绿灯按钮簇反推顶带高度（无红绿灯回退 `44pt`），拒绝在 `AXButton` / `AXTabGroup` 等交互控件上起手，忽略触控板惯性滚动阶段；免修饰键仅响应左右半屏横滑，纵向（最大化/最小化）及自定义无红绿灯窗口均需按住 **Fn**（`SnapGestureZone.pointer`）。详见 `docs/window-titlebar-gesture-research.md`。

## 右键菜单高频定位与独立文件模板副本 · 2026-09-12 12:12 · Codex

右键菜单的目标是用精炼的高频动作覆盖独立右键工具的日常需求：新建文件（含内置最小 OOXML 的 Word / Excel / PowerPoint 空白文档与用户自定义文件模板）、移动/复制到常用目录或指定目录、常用目录直达、拷贝路径/名称、在指定终端或应用中打开、cmux 窗口/工作区动作、以及切换选中项或全局隐藏文件显示。明确不做「剪切」（系统原生 `⌘C` + `⌘⌥V` 已完备）。

自定义文件模板保存独立二进制副本并保留原始文件名、扩展名与内容（兼容早期内联文本配置），原文件移动或删除不影响模板；内置办公空白模板由 `python3 script/generate_finder_templates.py` 确定性生成（`--check` 校验一致性）。

架构与运行边界：
- **扩展上下文缓存与投递失败可观测**：`FinderMenuCommand` 在 `menu(for:)` 阶段即拍下 `paths` 与经 `isDirectory` 校验的 `container`，避免子菜单点击时 `FIFinderSyncController` 上下文失效；扩展向宿主 `CFMessagePort` 发送两次均失败时写入 App Group pending failure 并广播通知，宿主在启动与运行期消费并弹出四语言失败 Toast。
- **文件选择面板期间挂起全局滚轮/手势 tap**：宿主或设置页弹出 `NSOpenPanel` 期间发送 `willPresent` / `didDismiss` 通知，临时 `setSuspended(true/false)` 挂起 `ScrollDirectionService` 与 `TitlebarGestureService`，防止面板内滚动被反转或误触发窗口手势。
- **覆盖范围**：FinderSync 注册主目录、外接卷与用户收藏目录（自动去重嵌套根目录）；云盘目录仍受第三方同步扩展抢占及系统 `pkd` 注册状态（`FinderMenuHostService.extensionStatus()` 经 `pluginkit` 实时探测）制约。

## 故障诊断与性能记录永久分离 · 2026-09-08 17:38 · Codex

故障诊断日志（`DiagnosticLogService`，schema v3）始终开启，不设开关等级。高频连续指标按时间采样或通过 `recordThrottled` 附带 `suppressedCount`；硬件能力与采集 probe 在首次观察和状态变化时立即写入，稳态仅留稀疏心跳；任何缺失读数必须在数据源边界记录稳定 `reasonCode`，禁止到 ViewModel 层才折叠为无语义 `nil`。用户主动导出的诊断 ZIP（`DiagnosticReportService`，最近 7 天 / 50 MB 上限）自动脱敏序列号、凭据、激活码、用户名与完整 home/bundle 路径。

48 小时性能记录（`PerformanceLogService`）是完全独立的显式开关能力，仅记录本软件自身 CPU、physical footprint、唤醒率、磁盘 I/O 与配套系统负载，独立保存在 `Performance Recordings` 目录（保留 14 天），永不混入故障诊断日志或诊断导出包。

## 离线激活码体系与永久赠送策略 · 2026-08-28 · grok

产品保持 MIT 开源，「快速定位光标」是首个由离线激活码（Ed25519 本地验签、零网络请求、不绑机器、终身有效）解锁的 Pro 功能。发码私钥仅存于发码机 `~/.light-stats-license/private.key`（`0600`，永不入库，目标目录已有密钥时拒绝覆盖；轮换密钥须在客户端过渡期同时信任新旧公钥），公钥内嵌于 `Light Stats/Services/LicenseValidator.swift`。

**永久 Pro 赠送期**：由编译期常量 `AppConfig.proGiftEnabled` 控制（不依赖可篡改的系统时钟）。赠送期开启时启动过应用的所有用户无条件写入 `settings.grandfathered = true`；未来正式收费版将 `proGiftEnabled` 设为 `false` 后，已有 `true` 标记或存在历史 `settings.*` 偏好的老用户永久保留 Pro 资格，仅收费后的全新安装默认未解锁（`LicenseManager.isPremiumUnlocked = isGrandfathered || 激活码授予任一功能`）。

非显然实现约束：
- **`SettingsManager.save<T>` 必须用 `Mirror` 识别 `nil` Optional**：向 `UserDefaults.set(_:forKey:)` 传入泛型包装的 `nil` 会桥接成 `NSNull` 抛出 `NSInvalidArgumentException`；必须经 `isNilOptional` 检测并调用 `removeObject(forKey:)`。
- **双端编解码镜像**：`Light Stats/Services/LicenseCodec.swift` 与 `script/license-tool/Sources/license-tool/LicenseCodec.swift` 必须字节级同步，由 `LicenseValidatorTests.testGoldenFixture` 锁定。
- **Combine `@Published` 时序**：`@Published` 在 `willSet` 阶段发出事件，`FindMouseCoordinator` 必须消费 publisher 回调传入的新 payload，禁止在 `sink` 闭包内回读 `license.payload` 旧值。

## Cloudflare R2 分发、不可变缓存与自动更新 · 2026-08-28 · grok

对外安装包分发与客户端自动更新统一以 Cloudflare R2 桶 `light-stats`（绑定 `https://download.onecat.dev`，前置 Worker `script/download-redirect/`）为主源，GitHub Releases 为回退源：

- **Permalink 禁止以 `.dmg` 结尾**：对外固定下载链接为 `https://download.onecat.dev/stable` 与 `https://download.onecat.dev/beta`（Worker 读取 `latest-{stable,beta}.json` 后 302 跳转到版本化 `Light-Stats-<version>.dmg`，确保 Safari 保存带版本号的文件名）。
- **版本化产物不可变**：`Light-Stats-<version>.dmg` 与 `.sha256` 携带 1 年 `immutable` 缓存头，**严禁同名覆盖已发布版本的 DMG**；任何修复必须递增版本号重新发版。正式版发布时 `script/upload-r2.sh` 会同步刷新 `latest-beta.json`，使 Beta 通道始终不落后于最新正式版。手动从本地写入公开桶必须走 `script/upload-r2.sh`（S3 SigV4 `PUT`）或 Cloudflare REST Data API，禁止使用不落公开桶的裸 `wrangler r2 object put`。
- **防死锁子进程校验与原子回滚安装**：`UpdateService` 下载 R2 DMG 后先核对 `.sha256`，挂载并依次执行 `codesign --verify --deep --strict`、`spctl --assess` 与 `TeamIdentifier == QZZ878S3NS` 校验。所有外部命令（`hdiutil`、`codesign`、`spctl`、`ditto`）均将输出重定向到临时文件并异步超时轮询，**严禁**使用同步 `Pipe.readDataToEndOfFile() + waitUntilExit()`（`hdiutil` 写满管道缓冲区会导致永久死锁）。安装交接由 `UpdateInstallerService` + `UpdateAttemptService` 通过 `stdin` 文件锁、隐藏同级目录暂存、旧包备份回滚与重启后版本收据确认完成。

## 独立产品定位与第三方致谢边界 · 2026-08-26 · pi

Light Stats 在产品设计、对外文案、代码注释与类型命名上均作为完全独立的原生工具维护，不表述为任何其他菜单栏监控或窗口工具的衍生品。唯一保留的第三方关联为开源图标与光标素材的许可证致谢（`Resources/Icons/ATTRIBUTION.txt` 与 `Resources/Cursors/ATTRIBUTION-PresentationCursor.txt`），以及作为被集成对象的 AI 服务商 CLI、终端与 cmux。

## `CALayer` 复制初始化严禁重建子图层 · 2026-08-19 16:28 · agent

Core Animation 在生成 presentation layer 或拷贝图层树时会调用 `CALayer.init(layer: Any)`。任何持有自定义子图层的 `CALayer` 子类（如 `FanAnimationLayer`、`OpticalSceneLayer`、`StatusBarRunnerLayer`）必须严格区分两条初始化路径：
- `init()` / `init?(coder:)`：创建并 `addSublayer` 模型层子树。
- `init(layer: Any)`：调用 `super.init(layer: layer)` 后，**只允许拷贝纯值状态并将引用重新绑定到 `sublayers` 中已被系统复制好的子图层**，严禁再次调用 `addSublayer`（否则会触发 `CALayerInvalidTree: expecting model layer not copy` 导致进程崩溃）。回归测试必须将图层挂入真实 layer-backed `NSWindow`、提交动画并读取 `presentation()` 才能覆盖该路径。

## 应用图标集生成规范（`AppIcon.appiconset`） · 2026-08-18 22:32 · agent

`Light Stats/Assets.xcassets/AppIcon.appiconset/Contents.json` 必须使用 `idiom: "mac"`（10 个 PNG 槽位覆盖 `16pt` 至 `512pt@2x` `1024px`），每个条目显式指定 `filename`。替换图标资源后需清理构建缓存重新编译，避免 Xcode 复用旧 `Assets.car`。

## `ScrollDirectionService` 的专用线程与 IOHID 改写机制 · 2026-08-18 17:10 · agent

`ScrollDirectionService`（垂直/水平滚动反转、关闭鼠标滚轮加速度、可选纳入触控板/Magic Mouse）依赖三条底层事件机制，改动前必须保持：

1. **专用 `.userInteractive` 线程运行 `CFRunLoop`**：`.cgSessionEventTap` + `.defaultTap` 是同步拦截 tap，WindowServer 会等待回调返回才继续派发全系统输入。常驻主动 tap **绝不能挂在主线程 RunLoop 上**（否则主线程采样抖动会直接卡死全系统滚动），必须在独立 `.userInteractive` `Thread` 上运行专属 `CFRunLoop`，并在系统超时禁用或睡眠唤醒后自动恢复。
2. **同时改写 CGEvent 与底层 `IOHIDEvent`**：开启系统自然滚动后，滚动方向的权威来源是底层 `IOHIDEvent` 浮点字段，仅改 CGEvent delta 会被系统从 IOHID 重新派生覆盖。此外必须遵守三项 ABI/时序约束：
   - 64 位 macOS 上 `IOHIDFloat` 为 `Double`，`IOHIDEventGetFloatValue` / `IOHIDEventSetFloatValue` 必须按 `Double` 签名绑定；
   - 写入任何字段前必须一次性读出全部原始 delta（写 `DeltaAxis` 会触发系统重算 `PointDelta` / `FixedPt`）；
   - 写完 CGEvent 字段后必须**重新**调用 `CGEventCopyIOHIDEvent` 获取新底层事件再写 `ScrollX` / `ScrollY`（修改 CGEvent 会替换底层 IOHID 对象）。
3. **关闭加速度仅归一化离散滚轮垂直 `DeltaAxis1`**：固定行数（1–10 行）只作用于非连续设备（`!isContinuous`）的垂直行步进，不缩放像素级 `point/fixed/IOHID` 幅度，也不作用于连续触控板或 Magic Mouse。

## 仪表视觉层级、主题固定组合与 `macOS 26` 滚轮隔离 · 2026-08-18 · agent

- **禁止内容底板与喧宾夺主的导航件**：全产品仅保留 `instrument` 一种无卡片布局。读数直接落在背景场景上，任何主题均禁止在 section、row 或面板主体后垫半透明暗板/阅读卡片（`film` `Golden Hour` 的 `surfaceFill` 恒为 `.clear`，采用哑光黄铜/赭石色板，禁用荧光辉光）。健康分、实时读数与趋势折线拥有最高视觉优先级；分段轨道、进度槽与悬停浅洗仅作克制辅助，不得成为面板最亮或对比度最高的区域。
- **`ThemeDefinition` 固定组合**：用户可见 4 款主题预设——`noir`（Ink Night，冷启动默认与未知键回退）、`glass`（Classic）、`film`（Golden Hour）、`bar`（Amber），外加隐藏预设 `dataPaper`。`AppTheme` 仅作预设 ID，`ThemeDefinition` 是唯一组合入口（固定映射 `UITokens + BackgroundSceneID + ThemeLayout`），业务视图严禁 `switch AppTheme`。三款动态光学主题（`film`、`bar`、`noir`）统一由 `OpticalSceneLayer` 在 Core Animation 合成层驱动焦散与颗粒动画，窗口隐藏时立即停摆并回收非当前主题位图；设置窗口固定使用系统白底工具面板，不套用展示主题。
- **`HitRetainingHostingView` 滚轮穿透隔离**：macOS 26 上非透明 `NSPanel` 中未被子 `ScrollView` 消费的滚轮事件会穿透到下方桌面窗口；`HitRetainingHostingView` 在宿主根部吸收最终未处理的 `scrollWheel` 事件，不通过涂黑背景或改材质规避事件穿透。
- **自定义锚点 Tooltip**：弹窗顶部工具栏按钮弃用延迟长且配色突兀的系统 `.help()`，改用 `ToolbarIconBoundsKey`（`anchorPreference`）在根层 `.overlayPreferenceValue` 向下居中绘制轻量提示，并设置 `.allowsHitTesting(false)`。

## 便携机型擦屏模式安全边界 · 2026-07-05 · agent

- **便携机型判定（`DeviceCapabilities.isPortable`）**：通过 IOKit 检测是否存在内置 `AppleSmartBattery` 决定是否展示擦屏模式入口（Apple Silicon 台式机与笔记本均使用 `MacXX,Y` 机型标识符，不能靠 `hw.model` 字符串前缀区分）。
- **`KeyboardLockService` 零锁死保障**：拦截掩码同时包含标准按键与顶排媒体/亮度/音量功能键（`NX_SYSDEFINED`，`CGEventType(rawValue: 14)` 全量拦截）；回调对未拦截分支一律使用 `Unmanaged.passUnretained(event)`。`stop()` 必须先将 `eventTap` / `runLoopSource` 取出至局部变量并把实例属性置 `nil`，再执行 `tapEnable(false)` 与移除 source，防止并发到达的 `.tapDisabledByTimeout` 回调将已脱离 RunLoop 的 tap 重新启用导致键盘假死。`60s` 倒计时退出定时器与 tap 状态完全解耦，屏幕上仅响应鼠标点击的「结束」按钮始终可用。

## 签名、双阶段短轮询公证与 CI 发布环境 · 2026-05-03 · agent

- **证书类型红线**：直发 DMG 必须使用 **Developer ID Application**（G2 Sub-CA）证书导出含私钥的 `.p12`（对应 GitHub Actions `APPLE` 环境中的 `BUILD_CERTIFICATE_BASE64` + `P12_PASSWORD`）；导入 `Apple Development` 证书会导致签名校验阶段因找不到 Developer ID 身份直接失败。
- **由内向外签名与双阶段短轮询公证（`script/build.sh`）**：先以 `CODE_SIGNING_ALLOWED=NO` 编译 `Release`（`ARCHS = arm64`）并立即清理 `DerivedData` 中的 `.app`/`.appex` 防止污染本机 `pkd`；随后先签 `FinderMenuExtension.appex`、再签主包 `Light Stats.app`（均带 `--options runtime --timestamp`）；开启公证时严禁使用长连接易超时的 `notarytool submit --wait`，统一走 `--no-wait` 提交后每 `30s` 短轮询 `notarytool info`，依次完成 `.app`（先 staple 再封入 DMG，确保挂载即通过离线 Gatekeeper）与最终压缩 `UDZO` DMG 的两轮公证与 staple。
- **版本号单一来源**：发布版本号唯一来自 git tag（`vX.Y.Z` 或 `vX.Y.Z-beta.N`，连字符自动判定为 `prerelease`）；非 tag 本地构建由 `git describe` 计算 `<lastTag>-dev.<commitsAhead>[.dirty]`。`project.pbxproj` 中的 `MARKETING_VERSION = 1.0.2` 仅作裸构建兜底常量，禁止手改。
