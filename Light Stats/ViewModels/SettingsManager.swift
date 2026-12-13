//
//  SettingsManager.swift
//  Light Stats
//
//  Created on 2024/12/24.
//

import Combine
import Foundation

/// User settings for the menu stats app
@MainActor
protocol SettingsManaging: ObservableObject {
    var showLogo: Bool { get set }
    var showCPU: Bool { get set }
    var showGPU: Bool { get set }
    var showMemory: Bool { get set }
    var showDisk: Bool { get set }
    var showNetwork: Bool { get set }
    var showFan: Bool { get set }
    var showBattery: Bool { get set }
    var showHealth: Bool { get set }
    var showStatusBarSeparator: Bool { get set }
    var statusBarSeparatorWidth: Double { get set }
    var cleanupPinnedApps: [String] { get set }
    var healthIncludeCPU: Bool { get set }
    var healthIncludeMemory: Bool { get set }
    var healthIncludeLoad: Bool { get set }
    var healthIncludeTemperature: Bool { get set }
    var healthIncludeGPU: Bool { get set }
    var healthIncludePower: Bool { get set }
    var useColorIndicator: Bool { get set }
    var appTheme: AppTheme { get set }
    var refreshRate: SettingsManager.RefreshRate { get set }
    var temperatureUnit: SettingsManager.TemperatureUnit { get set }
    var exitNodeDetectionEnabled: Bool { get set }
    var exitNodeProvider: ExitNodeProvider { get set }
    var autoCheckUpdates: Bool { get set }
    var includeBetaUpdates: Bool { get set }
    var windowManagementEnabled: Bool { get set }
    var defaultInputSourceEnabled: Bool { get set }
    var defaultInputSourceID: String? { get set }
    var findMouseEnabled: Bool { get set }
    var findMouseTriggerKey: FindMouseTriggerKey { get set }
    var presentationCursorStyle: PresentationCursorStyle { get set }
    var cleanupPanelHotKeyEnabled: Bool { get set }
    var cleanupPanelHotKey: PanelHotKey { get set }
    var activationCode: String? { get set }
    /// 赠送期用户或收费前老用户享有的永久 Pro 资格。
    var isGrandfathered: Bool { get }
    var displayBrightnessControlEnabled: Bool { get set }
    var finderMenuEnabled: Bool { get set }
    var statusBarRunnerEnabled: Bool { get set }
    var statusBarRunner: StatusBarRunnerConfiguration { get set }
}

@MainActor
final class SettingsManager: ObservableObject, SettingsManaging {
    private let defaults: UserDefaults

    // MARK: - Status Bar Display Settings

    @Published var showLogo: Bool {
        didSet { save(showLogo, for: .showLogo) }
    }
    @Published var showCPU: Bool {
        didSet { save(showCPU, for: .showCPU) }
    }
    @Published var showGPU: Bool {
        didSet { save(showGPU, for: .showGPU) }
    }
    @Published var showMemory: Bool {
        didSet { save(showMemory, for: .showMemory) }
    }
    @Published var showDisk: Bool {
        didSet { save(showDisk, for: .showDisk) }
    }
    @Published var showNetwork: Bool {
        didSet { save(showNetwork, for: .showNetwork) }
    }
    @Published var showFan: Bool {
        didSet { save(showFan, for: .showFan) }
    }
    @Published var showBattery: Bool {
        didSet { save(showBattery, for: .showBattery) }
    }
    @Published var showHealth: Bool {
        didSet { save(showHealth, for: .showHealth) }
    }
    /// Optional visible divider between status-bar items. Off by default.
    @Published var showStatusBarSeparator: Bool {
        didSet { save(showStatusBarSeparator, for: .showStatusBarSeparator) }
    }
    /// Gap (and line) width in points when the separator is on. Clamped 1…10.
    @Published var statusBarSeparatorWidth: Double {
        didSet {
            let clamped = Self.clampSeparatorWidth(statusBarSeparatorWidth)
            if clamped != statusBarSeparatorWidth {
                statusBarSeparatorWidth = clamped
                return
            }
            save(statusBarSeparatorWidth, for: .statusBarSeparatorWidth)
        }
    }
    /// Bundle-id (or path) keys for Cleanup's single pinned batch-quit group.
    @Published var cleanupPinnedApps: [String] {
        didSet { save(cleanupPinnedApps, for: .cleanupPinnedApps) }
    }

    // MARK: - Health Score Dimensions
    // 哪些维度参与健康分计算（逐项开关）。关闭的维度权重自动重分配到其余维度。

    @Published var healthIncludeCPU: Bool {
        didSet { save(healthIncludeCPU, for: .healthIncludeCPU) }
    }
    @Published var healthIncludeMemory: Bool {
        didSet { save(healthIncludeMemory, for: .healthIncludeMemory) }
    }
    @Published var healthIncludeLoad: Bool {
        didSet { save(healthIncludeLoad, for: .healthIncludeLoad) }
    }
    @Published var healthIncludeTemperature: Bool {
        didSet { save(healthIncludeTemperature, for: .healthIncludeTemperature) }
    }
    @Published var healthIncludeGPU: Bool {
        didSet { save(healthIncludeGPU, for: .healthIncludeGPU) }
    }
    @Published var healthIncludePower: Bool {
        didSet { save(healthIncludePower, for: .healthIncludePower) }
    }

    /// 组装供 `HealthScoreService.compute` 使用的维度开关。
    var healthDimensionToggles: HealthScoreService.DimensionToggles {
        HealthScoreService.DimensionToggles(
            cpu: healthIncludeCPU,
            memory: healthIncludeMemory,
            load: healthIncludeLoad,
            temperature: healthIncludeTemperature,
            gpu: healthIncludeGPU,
            power: healthIncludePower
        )
    }

    // MARK: - Accessibility

    /// 监控列表用颜色圆点指示等级（默认开）；关闭后回退到「低/中/高」文字。
    @Published var useColorIndicator: Bool {
        didSet { save(useColorIndicator, for: .useColorIndicator) }
    }

    /// Product theme preset. Cold-start default `.noir` (Ink Night / 墨夜).
    @Published var appTheme: AppTheme {
        didSet { save(appTheme.rawValue, for: .appTheme) }
    }

    // MARK: - Film Theme Appearance

    @Published var filmGrainEnabled: Bool {
        didSet { save(filmGrainEnabled, for: .filmGrainEnabled) }
    }
    @Published var filmLightFlow: Double {
        didSet {
            let safeValue = min(max(filmLightFlow, 0), 1)
            guard safeValue == filmLightFlow else {
                filmLightFlow = safeValue
                return
            }
            save(filmLightFlow, for: .filmLightFlow)
        }
    }

    // MARK: - Bar Theme Appearance

    @Published var barGrainEnabled: Bool {
        didSet { save(barGrainEnabled, for: .barGrainEnabled) }
    }
    @Published var barLightFlow: Double {
        didSet {
            let safeValue = min(max(barLightFlow, 0), 1)
            guard safeValue == barLightFlow else {
                barLightFlow = safeValue
                return
            }
            save(barLightFlow, for: .barLightFlow)
        }
    }

    // MARK: - Noir Theme Appearance

    @Published var noirGrainEnabled: Bool {
        didSet { save(noirGrainEnabled, for: .noirGrainEnabled) }
    }
    @Published var noirLightFlow: Double {
        didSet {
            let safeValue = min(max(noirLightFlow, 0), 1)
            guard safeValue == noirLightFlow else {
                noirLightFlow = safeValue
                return
            }
            save(noirLightFlow, for: .noirLightFlow)
        }
    }

    // MARK: - Other Settings

    /// 开机启动。真相源是系统登录项（`SMAppService`），不落 UserDefaults。
    /// `didSet` 注册/注销登录项；失败时回滚到系统实际状态，避免 UI 与登录项不一致。
    @Published var launchAtLogin: Bool {
        didSet {
            guard !isSyncingLaunchAtLogin else { return }
            do {
                try LaunchAtLoginService.setEnabled(launchAtLogin)
            } catch {
                isSyncingLaunchAtLogin = true
                launchAtLogin = LaunchAtLoginService.isEnabled
                isSyncingLaunchAtLogin = false
            }
        }
    }
    private var isSyncingLaunchAtLogin = false

    @Published var refreshRate: RefreshRate {
        didSet { save(refreshRate.rawValue, for: .refreshRate) }
    }
    @Published var temperatureUnit: TemperatureUnit {
        didSet { save(temperatureUnit.rawValue, for: .temperatureUnit) }
    }
    // MARK: - AI Usage Settings

    /// Keyed by `settings.aiMonitor.<id>.enabled`. Not a per-vendor `@Published` Bool.
    @Published private(set) var enabledAIProviders: Set<AIProvider> = []

    func isAIProviderEnabled(_ id: AIProvider) -> Bool { enabledAIProviders.contains(id) }

    func setAIProviderEnabled(_ id: AIProvider, _ enabled: Bool) {
        var next = enabledAIProviders
        if enabled { next.insert(id) } else { next.remove(id) }
        guard next != enabledAIProviders else { return }
        enabledAIProviders = next
        let key = Self.aiMonitorEnabledKey(for: id)
        defaults.set(enabled, forKey: key)
        syncPopoverSliceIfInitialized()
        DiagnosticLogService.record(category: "settings", action: "changed", fields: ["key": key, "value": String(enabled)])
    }
    /// 自动续期 5h 窗口（warmup）。默认关闭（opt-in），仅在对应 provider 监控开启时才有意义。
    /// 开 → `UsageWarmupManager` 定时发一条 headless 消息把窗口起点挪进工作时段；关 → 立即停。
    @Published var autoRefreshClaudeEnabled: Bool {
        didSet { save(autoRefreshClaudeEnabled, for: .autoRefreshClaude) }
    }
    @Published var autoRefreshCodexEnabled: Bool {
        didSet { save(autoRefreshCodexEnabled, for: .autoRefreshCodex) }
    }

    @Published var appLanguage: AppLanguage {
        didSet {
            save(appLanguage.rawValue, for: .appLanguage)
            if defaults === UserDefaults.standard {
                LocalizationManager.shared.applyLanguage(appLanguage)
            }
        }
    }

    // MARK: - Network / Exit Node Settings

    /// 出口节点探测开关。默认关闭，需用户主动开启。
    @Published var exitNodeDetectionEnabled: Bool {
        didSet { save(exitNodeDetectionEnabled, for: .exitNodeDetectionEnabled) }
    }
    /// 出口探测使用的 geo-IP 服务。
    @Published var exitNodeProvider: ExitNodeProvider {
        didSet { save(exitNodeProvider.rawValue, for: .exitNodeProvider) }
    }

    // MARK: - Software Update Settings

    /// 启动时与定时自动检查更新。默认关闭。
    @Published var autoCheckUpdates: Bool {
        didSet { save(autoCheckUpdates, for: .autoCheckUpdates) }
    }
    /// 更新通道是否纳入 GitHub prerelease（beta）。默认关闭：只收正式版。
    /// 开启后自动检查与手动「检查更新」均会接受预发布版本。
    @Published var includeBetaUpdates: Bool {
        didSet { save(includeBetaUpdates, for: .includeBetaUpdates) }
    }
    /// 独立输入设备滚动方向翻转：仅传统鼠标滚轮垂直反向，触控板保持自然滚动。
    @Published var scrollReverseEnabled: Bool {
        didSet { save(scrollReverseEnabled, for: .scrollReverseEnabled) }
    }
    /// 窗口管理总开关：单一开关同时驱动菜单栏图标、贴靠快捷键、标题栏滑动手势、拖动吸附与悬浮岛。
    /// 默认关闭（opt-in），需辅助功能权限移动其他 App 窗口。
    @Published var windowManagementEnabled: Bool {
        didSet { save(windowManagementEnabled, for: .windowManagementEnabled) }
    }
    /// 窗口管理的全部子配置（间距、触发区、悬浮岛、排除列表、快捷键、布局）。
    /// 作为单个 JSON 值存储：设置面一次只增加一个键，重置窗口管理也只是删一个键。
    @Published var windowSnap: SnapConfiguration {
        didSet { save(windowSnap.json, for: .windowSnap) }
    }
    /// 默认输入法：默认关闭（opt-in）。开 → 每个 App 激活后把输入源拉回 `defaultInputSourceID`；
    /// 关 → 立即移除激活观察者，不再触碰输入源。
    @Published var defaultInputSourceEnabled: Bool {
        didSet { save(defaultInputSourceEnabled, for: .defaultInputSourceEnabled) }
    }
    /// 默认输入法的 TIS input source ID（如 `com.tencent.inputmethod.wetype.pinyin`）。
    /// 未选择时为 nil：开关开着也视为未运行，避免误切到用户没挑过的输入源。
    @Published var defaultInputSourceID: String? {
        didSet { save(defaultInputSourceID, for: .defaultInputSourceID) }
    }
    /// 显示器硬件亮度控制：默认关闭。开启后才枚举显示器、注册拓扑观察并访问 DDC 总线。
    @Published var displayBrightnessControlEnabled: Bool {
        didSet { save(displayBrightnessControlEnabled, for: .displayBrightnessControlEnabled) }
    }
    /// 水平滚动方向翻转：与垂直独立，同样仅作用于传统鼠标滚轮。
    @Published var scrollReverseHorizontalEnabled: Bool {
        didSet { save(scrollReverseHorizontalEnabled, for: .scrollReverseHorizontalEnabled) }
    }
    /// 滚动步长倍率：缩放鼠标滚轮单次滚动的像素量，范围 0.25×–3×，默认 1×（不改变）。
    @Published var scrollStepMultiplier: Double {
        didSet { save(scrollStepMultiplier, for: .scrollStepMultiplier) }
    }
    /// 关闭鼠标滚轮加速度：开启后每次滚轮事件滚动固定 `scrollLines` 行，滚动量不再随转速放大。
    @Published var scrollDisableAcceleration: Bool {
        didSet { save(scrollDisableAcceleration, for: .scrollDisableAcceleration) }
    }
    /// 加速度关闭时每次滚轮事件滚动的行数（1–10，默认 3）。
    @Published var scrollLines: Int {
        didSet { save(scrollLines, for: .scrollLines) }
    }
    /// 触控板 / Magic Mouse 是否也参与方向反转（默认 false：仅传统鼠标滚轮）。
    @Published var scrollIncludeTrackpad: Bool {
        didSet { save(scrollIncludeTrackpad, for: .scrollIncludeTrackpad) }
    }
    /// Finder 右键菜单总开关：默认关闭（opt-in）。开 → 宿主注册 CFMessagePort、扩展出菜单；
    /// 关 → 端口注销、扩展不出菜单。值镜像写入 App Group 容器供沙盒扩展读取。
    @Published var finderMenuEnabled: Bool {
        didSet {
            save(finderMenuEnabled, for: .finderMenuEnabled)
            if defaults === UserDefaults.standard {
                FinderMenuShared.setEnabled(finderMenuEnabled)
            }
        }
    }
    /// 保持唤醒：默认关闭（opt-in）。开 → 阻止空闲息屏。
    @Published var keepAwakeEnabled: Bool {
        didSet {
            save(keepAwakeEnabled, for: .keepAwakeEnabled)
            if !keepAwakeEnabled, keepAwakeVirtualDisplayEnabled {
                keepAwakeVirtualDisplayEnabled = false
            }
        }
    }
    /// 保持唤醒虚拟屏幕：默认关闭（opt-in）。仅在开启「保持唤醒」时可用，插电且无外接屏时挂虚拟屏以支持合盖。
    @Published var keepAwakeVirtualDisplayEnabled: Bool {
        didSet { save(keepAwakeVirtualDisplayEnabled, for: .keepAwakeVirtualDisplayEnabled) }
    }
    /// 找到我的鼠标：默认关闭（opt-in，需辅助功能权限）。开 → 双按所选快捷键全屏聚光指针。
    @Published var findMouseEnabled: Bool {
        didSet { save(findMouseEnabled, for: .findMouseEnabled) }
    }
    @Published var findMouseTriggerKey: FindMouseTriggerKey {
        didSet { save(findMouseTriggerKey.rawValue, for: .findMouseTriggerKey) }
    }
    /// 演示指针配色：只换图集，不影响三按手势的开关语义。
    @Published var presentationCursorStyle: PresentationCursorStyle {
        didSet { save(presentationCursorStyle.rawValue, for: .presentationCursorStyle) }
    }
    /// 在指针处打开清理页：默认关闭（opt-in）。Carbon 全局热键，不需要辅助功能权限。
    @Published var cleanupPanelHotKeyEnabled: Bool {
        didSet { save(cleanupPanelHotKeyEnabled, for: .cleanupPanelHotKeyEnabled) }
    }
    @Published var cleanupPanelHotKey: PanelHotKey {
        didSet { save(cleanupPanelHotKey.rawValue, for: .cleanupPanelHotKey) }
    }
    /// 高级功能激活码（离线 Ed25519 签名载荷）。原始码落 UserDefaults，启动时由
    /// `LicenseManager` 重新校验；签名载荷非机密，与「不绑定机器」策略一致。
    @Published var activationCode: String? {
        didSet { save(activationCode, for: .activationCode) }
    }
    /// 赠送期用户及收费前老用户的永久 Pro 资格。标记一旦为 true，收费后仍保持有效。
    @Published private(set) var isGrandfathered: Bool
    /// 用户「忽略此版本」记录的 tag，自动检查时跳过该版本（手动检查仍会提示）。
    @Published var lastIgnoredVersion: String {
        didSet { save(lastIgnoredVersion, for: .lastIgnoredVersion) }
    }
    @Published var statusBarRunnerEnabled: Bool { didSet { save(statusBarRunnerEnabled, for: .statusBarRunnerEnabled) } }
    @Published var statusBarRunner: StatusBarRunnerConfiguration { didSet { save(statusBarRunner.json, for: .statusBarRunner) } }

    lazy var popoverSlice = PopoverSettingsSlice(
        appTheme: appTheme,
        themeAppearance: themeAppearance(for: appTheme),
        keepAwakeEnabled: keepAwakeEnabled,
        useColorIndicator: useColorIndicator,
        displayBrightnessControlEnabled: displayBrightnessControlEnabled,
        temperatureUnit: temperatureUnit,
        enabledAIProviders: enabledAIProviders,
        exitNodeDetectionEnabled: exitNodeDetectionEnabled
    )

    private var hasInitializedPopoverSlice = false

    func toggleKeepAwake() {
        keepAwakeEnabled.toggle()
    }

    private func syncPopoverSliceIfInitialized() {
        guard hasInitializedPopoverSlice else { return }
        let nextAppearance = themeAppearance(for: appTheme)
        if popoverSlice.appTheme != appTheme { popoverSlice.appTheme = appTheme }
        if popoverSlice.themeAppearance != nextAppearance { popoverSlice.themeAppearance = nextAppearance }
        if popoverSlice.keepAwakeEnabled != keepAwakeEnabled { popoverSlice.keepAwakeEnabled = keepAwakeEnabled }
        if popoverSlice.useColorIndicator != useColorIndicator { popoverSlice.useColorIndicator = useColorIndicator }
        if popoverSlice.displayBrightnessControlEnabled != displayBrightnessControlEnabled {
            popoverSlice.displayBrightnessControlEnabled = displayBrightnessControlEnabled
        }
        if popoverSlice.temperatureUnit != temperatureUnit { popoverSlice.temperatureUnit = temperatureUnit }
        if popoverSlice.enabledAIProviders != enabledAIProviders {
            popoverSlice.enabledAIProviders = enabledAIProviders
        }
        if popoverSlice.exitNodeDetectionEnabled != exitNodeDetectionEnabled {
            popoverSlice.exitNodeDetectionEnabled = exitNodeDetectionEnabled
        }
    }

    func popoverSettingsSlice() -> PopoverSettingsSlice {
        hasInitializedPopoverSlice = true
        return popoverSlice
    }

    // MARK: - Singleton

    static let shared = SettingsManager()

    // MARK: - Enums

    enum RefreshRate: String, CaseIterable {
        case low       // 5 seconds
        case medium // 2 seconds
        case high     // 1 second

        var interval: TimeInterval {
            switch self {
            case .low: return 5.0
            case .medium: return 2.0
            case .high: return 1.0
            }
        }

        var displayName: String {
            switch self {
            case .low: return "refreshRate.low".localized
            case .medium: return "refreshRate.medium".localized
            case .high: return "refreshRate.high".localized
            }
        }
    }

    enum TemperatureUnit: String, CaseIterable {
        case celsius
        case fahrenheit

        var displayName: String {
            switch self {
            case .celsius: return "°C"
            case .fahrenheit: return "°F"
            }
        }

        func format(_ celsius: Double) -> String {
            switch self {
            case .celsius:
                return String(format: "%.0f°C", celsius)
            case .fahrenheit:
                let fahrenheit = celsius * 9 / 5 + 32
                return String(format: "%.0f°F", fahrenheit)
            }
        }
    }

    // MARK: - Keys

    private enum Key: String {
        case showLogo = "settings.showLogo"
        case showCPU = "settings.showCPU"
        case showGPU = "settings.showGPU"
        case showMemory = "settings.showMemory"
        case showDisk = "settings.showDisk"
        case showNetwork = "settings.showNetwork"
        case showFan = "settings.showFan"
        case showBattery = "settings.showBattery"
        case showHealth = "settings.showHealth"
        case showStatusBarSeparator = "settings.showStatusBarSeparator"
        case statusBarSeparatorWidth = "settings.statusBarSeparatorWidth"
        case cleanupPinnedApps = "settings.cleanupPinnedApps"
        case healthIncludeCPU = "settings.healthIncludeCPU"
        case healthIncludeMemory = "settings.healthIncludeMemory"
        case healthIncludeLoad = "settings.healthIncludeLoad"
        case healthIncludeTemperature = "settings.healthIncludeTemperature"
        case healthIncludeGPU = "settings.healthIncludeGPU"
        case healthIncludePower = "settings.healthIncludePower"
        case useColorIndicator = "settings.useColorIndicator"
        case appTheme = "settings.appTheme"
        case filmGrainEnabled = "settings.filmGrainEnabled"
        case filmLightFlow = "settings.filmLightFlow"
        case barGrainEnabled = "settings.barGrainEnabled"
        case barLightFlow = "settings.barLightFlow"
        case noirGrainEnabled = "settings.noirGrainEnabled"
        case noirLightFlow = "settings.noirLightFlow"
        case refreshRate = "settings.refreshRate"
        case temperatureUnit = "settings.temperatureUnit"
        case appLanguage = "settings.appLanguage"
        case exitNodeDetectionEnabled = "settings.exitNodeDetectionEnabled"
        case exitNodeProvider = "settings.exitNodeProvider"
        case autoRefreshClaude = "settings.autoRefreshClaude"
        case autoRefreshCodex = "settings.autoRefreshCodex"
        case autoCheckUpdates = "settings.autoCheckUpdates"
        case includeBetaUpdates = "settings.includeBetaUpdates"
        case lastIgnoredVersion = "settings.lastIgnoredVersion"
        case scrollReverseEnabled = "settings.scrollReverseEnabled"
        case windowManagementEnabled = "settings.windowManagementEnabled"
        case windowSnap = "settings.windowSnap"
        case defaultInputSourceEnabled = "settings.defaultInputSourceEnabled"
        case defaultInputSourceID = "settings.defaultInputSourceID"
        case displayBrightnessControlEnabled = "settings.displayBrightnessControlEnabled"
        case finderMenuEnabled = "settings.finderMenuEnabled"
        case scrollReverseHorizontalEnabled = "settings.scrollReverseHorizontalEnabled"
        case scrollStepMultiplier = "settings.scrollStepMultiplier"
        case scrollDisableAcceleration = "settings.scrollDisableAcceleration"
        case scrollLines = "settings.scrollLines"
        case scrollIncludeTrackpad = "settings.scrollIncludeTrackpad"
        case keepAwakeEnabled = "settings.keepAwakeEnabled"
        case keepAwakeVirtualDisplayEnabled = "settings.keepAwakeVirtualDisplayEnabled"
        case findMouseEnabled = "settings.findMouseEnabled"
        case findMouseTriggerKey = "settings.findMouseTriggerKey"
        case presentationCursorStyle = "settings.presentationCursorStyle"
        case cleanupPanelHotKeyEnabled = "settings.cleanupPanelHotKeyEnabled"
        case cleanupPanelHotKey = "settings.cleanupPanelHotKey"
        case activationCode = "settings.activationCode"
        case isGrandfathered = "settings.grandfathered"
        case statusBarRunnerEnabled = "settings.statusBarRunnerEnabled"
        case statusBarRunner = "settings.statusBarRunner"
    }

    // MARK: - Init

    /// `defaults` is injectable so tests can exercise persistence in an isolated suite.
    /// Production uses `.standard` through the process-lifetime singleton.
    init(defaults: UserDefaults = .standard, proGiftEnabled: Bool = AppConfig.proGiftEnabled) {
        self.defaults = defaults

        // 赠送期开启时，无条件把永久 Pro 资格写为 true（也修正试运行版本曾写入的 false）。
        // 收费后关闭开关：已获赠的 true 永久保留；没有标记但存在历史偏好的升级用户仍
        // 获得资格；真正的收费后全新安装才写入 false。边界由发布版本决定，不依赖系统日期。
        let storedGift = defaults.object(forKey: Key.isGrandfathered.rawValue) as? Bool
        let hasHistoricalSettings = defaults.dictionaryRepresentation().keys.contains { key in
            key.hasPrefix("settings.")
                && key != Key.activationCode.rawValue
                && key != Key.isGrandfathered.rawValue
        }
        let hasPermanentPro = proGiftEnabled || storedGift == true || (storedGift == nil && hasHistoricalSettings)
        isGrandfathered = hasPermanentPro
        defaults.set(hasPermanentPro, forKey: Key.isGrandfathered.rawValue)

        // Status bar items - default all to true except disk/fan
        showLogo = defaults.object(forKey: Key.showLogo.rawValue) as? Bool ?? true
        showCPU = defaults.object(forKey: Key.showCPU.rawValue) as? Bool ?? true
        showGPU = defaults.object(forKey: Key.showGPU.rawValue) as? Bool ?? true
        showMemory = defaults.object(forKey: Key.showMemory.rawValue) as? Bool ?? true
        showDisk = defaults.object(forKey: Key.showDisk.rawValue) as? Bool ?? false
        showNetwork = defaults.object(forKey: Key.showNetwork.rawValue) as? Bool ?? false
        showFan = defaults.object(forKey: Key.showFan.rawValue) as? Bool ?? false
        // 电池：菜单栏默认关闭（沿用 disk/fan 的 toggle 模式）。
        showBattery = defaults.object(forKey: Key.showBattery.rawValue) as? Bool ?? false
        // 健康分：总门面默认关闭，避免改变现有菜单栏宽度。
        showHealth = defaults.object(forKey: Key.showHealth.rawValue) as? Bool ?? false
        showStatusBarSeparator = defaults.object(forKey: Key.showStatusBarSeparator.rawValue) as? Bool ?? false
        statusBarSeparatorWidth = Self.clampSeparatorWidth(
            defaults.object(forKey: Key.statusBarSeparatorWidth.rawValue) as? Double ?? 4
        )
        cleanupPinnedApps = defaults.stringArray(forKey: Key.cleanupPinnedApps.rawValue) ?? []

        // 健康分维度：默认全部参与计算（含 GPU）。
        healthIncludeCPU = defaults.object(forKey: Key.healthIncludeCPU.rawValue) as? Bool ?? true
        healthIncludeMemory = defaults.object(forKey: Key.healthIncludeMemory.rawValue) as? Bool ?? true
        healthIncludeLoad = defaults.object(forKey: Key.healthIncludeLoad.rawValue) as? Bool ?? true
        healthIncludeTemperature = defaults.object(forKey: Key.healthIncludeTemperature.rawValue) as? Bool ?? true
        healthIncludeGPU = defaults.object(forKey: Key.healthIncludeGPU.rawValue) as? Bool ?? true
        healthIncludePower = defaults.object(forKey: Key.healthIncludePower.rawValue) as? Bool ?? true

        // 颜色指示器：默认开启（关闭则回退到文字等级）。
        useColorIndicator = defaults.object(forKey: Key.useColorIndicator.rawValue) as? Bool ?? true
        // 主题：默认 noir（展示名「墨夜」）。未知旧键回落到 noir。
        appTheme = AppTheme.resolve(stored: defaults.string(forKey: Key.appTheme.rawValue))
        filmGrainEnabled = defaults.object(forKey: Key.filmGrainEnabled.rawValue) as? Bool ?? true
        filmLightFlow = min(max(defaults.object(forKey: Key.filmLightFlow.rawValue) as? Double ?? 0.4, 0), 1)
        barGrainEnabled = defaults.object(forKey: Key.barGrainEnabled.rawValue) as? Bool ?? true
        barLightFlow = min(max(defaults.object(forKey: Key.barLightFlow.rawValue) as? Double ?? 0.4, 0), 1)
        noirGrainEnabled = defaults.object(forKey: Key.noirGrainEnabled.rawValue) as? Bool ?? true
        noirLightFlow = min(max(defaults.object(forKey: Key.noirLightFlow.rawValue) as? Double ?? 0.4, 0), 1)
        // 开机启动：以系统登录项注册状态为唯一真相源。
        launchAtLogin = LaunchAtLoginService.isEnabled

        // Other settings
        refreshRate = defaults.string(forKey: Key.refreshRate.rawValue).flatMap(RefreshRate.init(rawValue:)) ?? .medium
        temperatureUnit = defaults.string(forKey: Key.temperatureUnit.rawValue).flatMap(TemperatureUnit.init(rawValue:)) ?? .celsius
        appLanguage = defaults.string(forKey: Key.appLanguage.rawValue).flatMap(AppLanguage.init(rawValue:)) ?? .system

        // 出口探测默认关闭，provider 默认 ip.sb。
        exitNodeDetectionEnabled = defaults.object(forKey: Key.exitNodeDetectionEnabled.rawValue) as? Bool ?? false
        exitNodeProvider = defaults.string(forKey: Key.exitNodeProvider.rawValue).flatMap(ExitNodeProvider.init(rawValue:)) ?? .ipsb

        // AI usage monitoring - opt-in, default off. Keyed by provider id.
        enabledAIProviders = Self.migrateAndReadEnabledAIProviders(from: defaults)
        // 自动续期窗口：默认关闭（opt-in）。
        autoRefreshClaudeEnabled = defaults.object(forKey: Key.autoRefreshClaude.rawValue) as? Bool ?? false
        autoRefreshCodexEnabled = defaults.object(forKey: Key.autoRefreshCodex.rawValue) as? Bool ?? false

        // 自动检查更新：默认关闭。
        autoCheckUpdates = defaults.object(forKey: Key.autoCheckUpdates.rawValue) as? Bool ?? false
        // Beta 尝鲜：默认关闭，正式用户只收稳定版。
        includeBetaUpdates = defaults.object(forKey: Key.includeBetaUpdates.rawValue) as? Bool ?? false
        // 滚动方向翻转：默认关闭（opt-in）。
        scrollReverseEnabled = defaults.object(forKey: Key.scrollReverseEnabled.rawValue) as? Bool ?? false
        // 窗口管理总开关：默认关闭（opt-in），不迁移旧的快捷键/标题栏手势子开关。
        windowManagementEnabled = defaults.object(forKey: Key.windowManagementEnabled.rawValue) as? Bool ?? false
        windowSnap = (defaults.string(forKey: Key.windowSnap.rawValue)
            .flatMap(SnapConfiguration.init(json:)) ?? .default)
            .withProductFixedPreferences()
        // 默认输入法：默认关闭（opt-in）。冷启动不注册 NSWorkspace 激活观察者、不读输入源。
        defaultInputSourceEnabled = defaults.object(forKey: Key.defaultInputSourceEnabled.rawValue) as? Bool ?? false
        defaultInputSourceID = defaults.string(forKey: Key.defaultInputSourceID.rawValue)
        // 显示器 DDC 硬件亮度：默认关闭（opt-in），冷启动不枚举、不探测、不访问 I²C。
        displayBrightnessControlEnabled =
            defaults.object(forKey: Key.displayBrightnessControlEnabled.rawValue) as? Bool ?? false
        // Finder 右键菜单：默认关闭（opt-in）。
        finderMenuEnabled = defaults.object(forKey: Key.finderMenuEnabled.rawValue) as? Bool ?? false
        scrollReverseHorizontalEnabled =
            defaults.object(forKey: Key.scrollReverseHorizontalEnabled.rawValue) as? Bool ?? false
        // 步长倍率：默认 1×；夹取到 0.25–3× 防御历史/异常值。
        let storedMultiplier = defaults.object(forKey: Key.scrollStepMultiplier.rawValue) as? Double ?? 1.0
        scrollStepMultiplier = min(max(storedMultiplier, 0.25), 3.0)
        scrollDisableAcceleration = defaults.object(forKey: Key.scrollDisableAcceleration.rawValue) as? Bool ?? false
        let storedScrollLines = defaults.object(forKey: Key.scrollLines.rawValue) as? Int ?? 3
        scrollLines = min(max(storedScrollLines, 1), 10)
        scrollIncludeTrackpad = defaults.object(forKey: Key.scrollIncludeTrackpad.rawValue) as? Bool ?? false
        // 保持唤醒：默认关闭（opt-in）；虚拟屏幕仅在保持唤醒开启时生效。
        let storedKeepAwake = defaults.object(forKey: Key.keepAwakeEnabled.rawValue) as? Bool ?? false
        keepAwakeEnabled = storedKeepAwake
        keepAwakeVirtualDisplayEnabled = storedKeepAwake
            && (defaults.object(forKey: Key.keepAwakeVirtualDisplayEnabled.rawValue) as? Bool ?? false)
        // 找到我的鼠标：默认关闭（opt-in）；触发快捷键默认左 Control。
        findMouseEnabled = defaults.object(forKey: Key.findMouseEnabled.rawValue) as? Bool ?? false
        findMouseTriggerKey = defaults.string(forKey: Key.findMouseTriggerKey.rawValue)
            .flatMap(FindMouseTriggerKey.init(rawValue:)) ?? .leftControl
        // 演示指针配色：未知/缺失值回落到出厂配色。
        presentationCursorStyle = defaults.string(forKey: Key.presentationCursorStyle.rawValue)
            .flatMap(PresentationCursorStyle.init(rawValue:)) ?? .shippedDefault
        cleanupPanelHotKeyEnabled = defaults.object(forKey: Key.cleanupPanelHotKeyEnabled.rawValue) as? Bool ?? false
        cleanupPanelHotKey = defaults.string(forKey: Key.cleanupPanelHotKey.rawValue)
            .flatMap(PanelHotKey.init(rawValue:)) ?? .default
        // 激活码：冷启动默认未激活（无高级功能解锁）。
        activationCode = defaults.string(forKey: Key.activationCode.rawValue)
        lastIgnoredVersion = defaults.string(forKey: Key.lastIgnoredVersion.rawValue) ?? ""
        statusBarRunnerEnabled = defaults.object(forKey: Key.statusBarRunnerEnabled.rawValue) as? Bool ?? false
        statusBarRunner = .decode(json: defaults.string(forKey: Key.statusBarRunner.rawValue))

        // Only mirror to the shared App Group container for the real UserDefaults store so
        // isolated unit-test instances never mutate the host machine's Finder extension state.
        if defaults === UserDefaults.standard {
            FinderMenuShared.setEnabled(finderMenuEnabled)
        }
    }

    // MARK: - Validation

    /// Returns true if at least one status bar item is enabled
    var hasAtLeastOneItem: Bool {
        showLogo || showCPU || showGPU || showMemory || showDisk || showNetwork || showFan || showBattery || showHealth
    }

    /// Ensures at least one item is shown; if all are off, enable CPU
    func ensureAtLeastOneItem() {
        if !hasAtLeastOneItem {
            showCPU = true
        }
    }
}

extension SettingsManager {
    func diagnosticSettingsSnapshot() -> [String: String] {
        [
            "theme": appTheme.rawValue,
            "refreshRate": refreshRate.rawValue,
            "temperatureUnit": temperatureUnit.rawValue,
            "language": appLanguage.rawValue,
            "exitNodeDetectionEnabled": String(exitNodeDetectionEnabled),
            "aiEnabled": enabledAIProviders.map(\.rawValue).sorted().joined(separator: ","),
            "windowManagementEnabled": String(windowManagementEnabled),
            "snapEdgeOwner": windowSnap.edgeOwner.rawValue,
            "snapTopEdgeMode": windowSnap.zones.topEdgeMode.rawValue,
            "snapShortcuts": String(windowSnap.shortcuts.count),
            "snapExclusions": String(windowSnap.exclusions.count),
            "displayBrightnessControlEnabled": String(displayBrightnessControlEnabled),
            "finderMenuEnabled": String(finderMenuEnabled),
            "scrollReverseEnabled": String(scrollReverseEnabled),
            "keepAwakeEnabled": String(keepAwakeEnabled),
            "keepAwakeVirtualDisplayEnabled": String(keepAwakeVirtualDisplayEnabled),
            "findMouseEnabled": String(findMouseEnabled),
            "presentationCursorStyle": presentationCursorStyle.rawValue,
            "statusBarRunnerEnabled": String(statusBarRunnerEnabled),
            "statusBarRunner": statusBarRunner.runnerID,
            "statusBarRunnerMetric": statusBarRunner.driverMetric.rawValue
        ]
    }
    /// True when `value` is an optional in its `.none` state.
    static func isNilOptional<T>(_ value: T) -> Bool {
        let mirror = Mirror(reflecting: value)
        return mirror.displayStyle == .optional && mirror.children.isEmpty
    }

    static func clampSeparatorWidth(_ value: Double) -> Double {
        min(max(value, 1), 10)
    }
}

// MARK: - Persistence

/// Preference writes and their journal projection live in an extension so the class body
/// stays under the lint ceiling. `private` members are visible to a same-file extension.
private extension SettingsManager {
    private func save<T>(_ value: T, for key: Key) {
        // Optional values: set(_:forKey:) boxes a nil optional as NSNull, which is not a
        // property-list type and throws NSInvalidArgumentException — remove the key instead.
        if Self.isNilOptional(value) {
            defaults.removeObject(forKey: key.rawValue)
        } else {
            defaults.set(value, forKey: key.rawValue)
        }
        let loggedValue = Self.loggedValue(for: key, value: value)
        DiagnosticLogService.record(
            category: "settings",
            action: "changed",
            fields: ["key": key.rawValue, "value": loggedValue]
        )
        if Self.popoverRelevantKeys.contains(key) {
            syncPopoverSliceIfInitialized()
        }
        if Self.statusBarItemKeys.contains(key) {
            // 延迟执行以避免在视图更新过程中修改状态
            Task { @MainActor in
                ensureAtLeastOneItem()
            }
        }
    }

    private static let statusBarItemKeys: Set<Key> = [
        .showLogo, .showCPU, .showGPU, .showMemory, .showDisk,
        .showNetwork, .showFan, .showBattery, .showHealth
    ]

    private static let popoverRelevantKeys: Set<Key> = [
        .appTheme, .filmLightFlow, .filmGrainEnabled,
        .barLightFlow, .barGrainEnabled,
        .noirLightFlow, .noirGrainEnabled,
        .keepAwakeEnabled, .useColorIndicator,
        .displayBrightnessControlEnabled, .temperatureUnit,
        .exitNodeDetectionEnabled
    ]

    /// What goes into the diagnostic journal for a preference change.
    ///
    /// The window-snap configuration is a JSON blob holding every window-management choice at once;
    /// logging it verbatim would flood the journal with kilobytes of JSON per toggle and make the
    /// journal useless for the thing it exists for. It is summarised instead.
    private static func loggedValue<T>(for key: Key, value: T) -> String {
        switch key {
        case .activationCode:
            return "<redacted>"
        case .windowSnap:
            guard let configuration = SnapConfiguration(json: value as? String ?? "") else {
                return "<unreadable>"
            }
            return String(
                format: "edgeOwner=%@ zones=%d island=%d shortcuts=%d layouts=%d exclusions=%d",
                configuration.edgeOwner.rawValue,
                configuration.zones.isActive ? 1 : 0,
                configuration.islandLayoutIDs.count,
                configuration.shortcuts.count,
                configuration.customLayouts.count,
                configuration.exclusions.count
            )
        case .cleanupPinnedApps:
            let count = (value as? [String])?.count ?? 0
            return "count=\(count)"
        case .statusBarRunner:
            return StatusBarRunnerConfiguration(json: value as? String ?? "")?.diagnosticSummary ?? "<unreadable>"
        default:
            return String(describing: value)
        }
    }
}
