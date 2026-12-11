# 背景 Scene 架构

产品界面背景统一由 `Light Stats/Views/Theme/`（含 `Background/` 子目录）承载。全产品只有 `instrument` 一种布局；背景统一设置 `.allowsHitTesting(false)`，不承担任何事件区域声明。

## 产品主题

用户可见 4 个预设（`AppTheme.visibleCases`，展示顺序即下方顺序），`dataPaper` 保留但隐藏：

| 产品主题 | 界面名称 | UI tokens | 背景 Scene | 布局 |
|---------|---------|-----------|-----------|------|
| `glass` | Classic | `.glass` | `.systemGlass` | `.instrument` |
| `film` | Golden Hour | `.film` | `.sunGold` | `.instrument` |
| `bar` | Amber | `.bar` | `.bar` | `.instrument` |
| `noir` | Ink Night | `.noir` | `.inkNight` | `.instrument` |
| `dataPaper`（隐藏） | Data Paper | `.dataPaper` | `.technicalPaper` | `.instrument` |

- 冷启动默认 `.noir`；`UserDefaults` 中缺失、未知或已隐藏的键值经 `AppTheme.resolve` 回落 `.noir`。
- `AppTheme` 只是产品预设 ID。组合唯一入口是 `ThemeDefinition`，固定写出 `ui + background + layout`；业务 View 只消费解析结果，禁止 `switch AppTheme`。

## 背景架构

```
Views/Theme/Background/
├── BackgroundSceneID.swift       systemGlass / sunGold / bar / inkNight / technicalPaper
├── BackgroundHost.swift          容器职责：填满尺寸、连续圆角裁切、窗口上下文转交、
│                                 .allowsHitTesting(false)；无 contentShape、无时间线、无效果
├── BackgroundSceneRouter.swift   @ViewBuilder switch 唯一 Scene 创建入口（无 AnyView）
├── Optical/                      动态光学场景（sunGold / bar / inkNight 共用 Core Animation 管线）
│   ├── OpticalSceneView.swift        NSViewRepresentable + OpticalSceneHostView（监听窗口遮挡与 Reduce Motion）
│   ├── OpticalSceneLayer.swift       CALayer 子类：baseLayer + 双焦散图层（CAAnimationGroup）+ grainLayer（离散 8 Hz）
│   ├── OpticalSceneSpec.swift        三款动态场景的画布底色、预渲染 PNG 资源名、焦散几何与周期常量
│   ├── OpticalCausticSpec.swift      单层焦散的过扫描比例、锚点偏移、旋转与呼吸振幅
│   ├── OpticalSceneMotionPolicy.swift 纯函数轨迹采样、速度映射、可见性与 Reduce Motion 门控
│   └── OpticalAssetStore.swift       Resources/Themes/*.png 独立位图解码、512×1024 平铺颗粒缓存与按需裁剪回收
└── Scenes/
    ├── SystemGlassScene.swift    AppKit 玻璃（NSGlassEffectView / NSVisualEffectView），
    │                             接收 cornerRadius / fallbackMaterial / configuresWindow
    └── TechnicalPaperScene.swift 静态 Canvas 账本网格场景（+ TechnicalPaperSceneConfiguration），无动态效果
```

关键边界：

- **Router 用结构化分支**：`(.systemGlass, _)`、`(.sunGold, .film(config))`、`(.bar, .bar(config))`、`(.inkNight, .noir(config))`、`(.technicalPaper, _)`，其余组合回落对应 Scene 的 `.defaults`。
- **动态 Scene 走 Core Animation 图层合成**：`OpticalSceneView` 以 `OpticalSceneLayer` 为宿主 layer，在合成线程运行预采样轨道的 `CAKeyframeAnimation`（焦散位移/旋转/缩放/透明度与 `512×1024 pt` 颗粒层 8 Hz 离散跳步），主线程零逐帧 Swift 回调。窗口隐藏、被完全遮挡、开启系统「减少动态效果」或 `lightFlow < pauseThreshold` 时（`OpticalSceneMotionPolicy` + `SceneAnimationPolicy.isPaused`），`OpticalSceneLayer` 立即停止动画并卸载位图纹理，`OpticalAssetStore` 只保留当前可见主题的解码资源。
- **外观设置是产品层类型化 sum type**（`ThemeAppearanceConfiguration`）：`.none` / `.film(FilmThemeAppearanceConfiguration)` / `.bar(BarThemeAppearanceConfiguration)` / `.noir(NoirThemeAppearanceConfiguration)`，每个配置含 `grainEnabled` + `lightFlow`（`0...1`）。`SettingsManager.themeAppearance(for: AppTheme)` 是唯一解析入口，持久化于 `settings.{film,bar,noir}{GrainEnabled,LightFlow}`。
- **Scene 不做 `.id(appearance)` / `.id(lightFlow)`**：调整颗粒或流动强度时，`OpticalSceneLayer` 捕获当前归一化相位并平滑重锚定 `beginTime` / `speed`，不会重置相位。设置预览与 Popover 各自拥有独立图层时钟，不共享全局相位。
- **`SystemGlassScene` 是 AppKit-backed**：不进光学图层管线；`cornerRadius` 转交给它，使 `NSGlassEffectView.cornerRadius` 与容器保持同一几何值。

## 验证

- `DynamicThemeTests`、`SceneAnimationPolicyTests` 与 `ResourceOptimizationTests` 断言纯 Scene ID、固定产品组合、外观到光学输入的映射、隐藏态停摆与纹理回收、以及 `OpticalSceneLayer.init(layer:)` 复制层安全性。
- 新增无设置的新静态 Scene 只需：新 Scene 文件、`BackgroundSceneID` case、`BackgroundSceneRouter` 分支与 `ThemeDefinition` 选用；新增光学主题只需补充 `Resources/Themes/` 预渲染资产（`script/generate_theme_optics.py`）与 `OpticalSceneSpec` 静态配置。
