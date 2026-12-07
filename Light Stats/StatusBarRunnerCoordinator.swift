import AppKit
import Combine

@MainActor
final class StatusBarRunnerCoordinator: NSObject, RuntimeFeature, NSMenuDelegate {

    let id = "statusBarRunner"

    private let settings: SettingsManager
    private let monitor: SystemMonitor
    private let catalog: StatusBarRunnerCatalog
    private let onLeftClick: (NSRect) -> Void

    private var statusItem: NSStatusItem?
    private var canvasView: StatusBarRunnerCanvasView?
    private var activeDescriptor: StatusBarRunnerDescriptor?
    private var activeFrames: [CGImage] = []
    private var latestSnapshot: StatusBarSnapshot
    private var isSystemAsleep = false
    private var isObserving = false
    private var cancellables = Set<AnyCancellable>()
    private var workspaceObservers: [NSObjectProtocol] = []
    private var defaultObservers: [NSObjectProtocol] = []

    var isRunning: Bool { statusItem != nil }

    var statusItemWindow: NSWindow? { statusItem?.button?.window }

    init(
        settings: SettingsManager? = nil,
        monitor: SystemMonitor? = nil,
        catalog: StatusBarRunnerCatalog? = nil,
        onLeftClick: @escaping (NSRect) -> Void
    ) {
        let resolvedSettings = settings ?? .shared
        let resolvedMonitor = monitor ?? .shared
        let resolvedCatalog = catalog ?? .shared
        self.settings = resolvedSettings
        self.monitor = resolvedMonitor
        self.catalog = resolvedCatalog
        self.onLeftClick = onLeftClick
        self.latestSnapshot = resolvedMonitor.currentStatusBarSnapshot
        super.init()
    }

    func startOrSync() {
        observeIfNeeded()
        syncStatusItem()
    }

    func handleScreenParametersChanged() {
        guard isRunning else { return }
        refreshTintAndFallbackImage()
        updatePlaybackRate()
    }

    func stop() {
        cancellables.removeAll()
        removeNotificationObservers()
        isObserving = false
        teardownStatusItem()
    }

    func menuDidClose(_ menu: NSMenu) {
        statusItem?.menu = nil
    }

    private func syncStatusItem() {
        if settings.statusBarRunnerEnabled {
            ensureStatusItem()
            applyConfiguration(settings.statusBarRunner, forceReload: false)
        } else {
            teardownStatusItem()
        }
        RuntimeFeatureRegistry.refreshGlobalSnapshot()
    }

    private func ensureStatusItem() {
        guard statusItem == nil else { return }

        let item = NSStatusBar.system.statusItem(withLength: 36)
        item.autosaveName = "LightStats.StatusBarRunner"

        if let button = item.button {
            button.target = self
            button.action = #selector(handleStatusItemClick(_:))
            button.sendAction(on: [.leftMouseUp, .rightMouseUp])
            button.imagePosition = .imageOnly
            button.image = nil

            let canvas = StatusBarRunnerCanvasView(frame: button.bounds)
            canvas.allowsHitTesting = false
            canvas.autoresizingMask = [.width, .height]
            canvas.onEffectiveAppearanceChange = { [weak self] _ in
                self?.refreshTintAndFallbackImage()
            }
            button.addSubview(canvas)
            canvasView = canvas
        }

        statusItem = item
    }

    private func teardownStatusItem() {
        canvasView?.stop()
        canvasView?.removeFromSuperview()
        canvasView = nil
        activeDescriptor = nil
        activeFrames = []

        if let item = statusItem {
            item.menu = nil
            NSStatusBar.system.removeStatusItem(item)
            statusItem = nil
        }
    }

    private func applyConfiguration(_ configuration: StatusBarRunnerConfiguration, forceReload: Bool) {
        guard let canvasView, let button = statusItem?.button else { return }
        guard let descriptor = catalog.resolvedDescriptor(for: configuration.runnerID) else {
            canvasView.stop()
            button.image = nil
            activeDescriptor = nil
            activeFrames = []
            return
        }

        let needsReload = forceReload || activeDescriptor?.id != descriptor.id || activeFrames.isEmpty
        if needsReload {
            let frames = catalog.playbackFrames(for: descriptor)
            activeDescriptor = descriptor
            activeFrames = frames
            let tintColor = resolvedTintColor(for: descriptor, usesAccent: configuration.usesAccentColor)
            let rate = currentPlaybackRate(for: configuration)
            updateButtonMetrics(on: button, descriptor: descriptor)
            canvasView.configure(
                frames: frames,
                isTemplate: descriptor.isTemplate,
                displaySize: CGSize(width: descriptor.pointWidth, height: descriptor.pointHeight),
                tintColor: tintColor.cgColor,
                flippedHorizontally: configuration.isFlippedHorizontally,
                speed: isSystemAsleep ? 0 : rate.layerSpeed
            )
            canvasView.needsLayout = true
        } else {
            let tintColor = resolvedTintColor(for: descriptor, usesAccent: configuration.usesAccentColor)
            canvasView.setTintColor(tintColor.cgColor)
            canvasView.setFlippedHorizontally(configuration.isFlippedHorizontally)
            updateButtonMetrics(on: button, descriptor: descriptor)
            updatePlaybackRate()
        }
    }

    private func refreshTintAndFallbackImage() {
        guard let descriptor = activeDescriptor,
              let canvasView,
              let button = statusItem?.button else { return }
        let configuration = settings.statusBarRunner
        let tintColor = resolvedTintColor(for: descriptor, usesAccent: configuration.usesAccentColor)
        canvasView.setTintColor(tintColor.cgColor)
        updateButtonMetrics(on: button, descriptor: descriptor)
    }

    private func updatePlaybackRate() {
        guard isRunning, let canvasView else { return }
        if isSystemAsleep {
            canvasView.setSpeed(0)
            return
        }
        let rate = currentPlaybackRate(for: settings.statusBarRunner)
        canvasView.setSpeed(rate.layerSpeed)
    }

    private func currentPlaybackRate(for configuration: StatusBarRunnerConfiguration) -> RunnerPlaybackRate {
        let load = RunnerSpeedPolicy.normalizedLoad(for: configuration.driverMetric, snapshot: latestSnapshot)
        return RunnerSpeedPolicy.playbackRate(
            loadPercent: load,
            slowDownUnderLoad: configuration.slowDownUnderLoad,
            reduceMotion: ReduceMotionPreference.isEnabled
        )
    }

    private func resolvedTintColor(for descriptor: StatusBarRunnerDescriptor, usesAccent: Bool) -> NSColor {
        let appearance = statusItem?.button?.effectiveAppearance ?? NSApp.effectiveAppearance
        var resolved = NSColor.labelColor
        appearance.performAsCurrentDrawingAppearance {
            let base: NSColor
            if descriptor.isTemplate && usesAccent {
                base = .controlAccentColor
            } else {
                base = statusItem?.button?.contentTintColor ?? .labelColor
            }
            resolved = base.usingColorSpace(.sRGB) ?? base
        }
        return resolved
    }

    private func updateButtonMetrics(
        on button: NSStatusBarButton,
        descriptor: StatusBarRunnerDescriptor
    ) {
        let targetLength = ceil(descriptor.pointWidth) + 8
        if let item = statusItem, abs(item.length - targetLength) > 0.01 {
            item.length = targetLength
        }
        button.image = nil
        let localeCode = StatusBarRunnerCatalog.resolvedLocaleCode(for: settings.appLanguage)
        let localizedName = descriptor.localizedName(localeCode: localeCode)
        button.setAccessibilityLabel(localizedName)
        button.toolTip = nil
    }

    @objc private func handleStatusItemClick(_ sender: Any?) {
        guard let button = statusItem?.button else { return }
        let event = NSApp.currentEvent
        let isRightClick = event?.type == .rightMouseUp
        let isControlLeftClick = event?.type == .leftMouseUp
            && (event?.modifierFlags.contains(.control) ?? false)

        if isRightClick || isControlLeftClick {
            presentContextMenu(from: button)
            return
        }

        guard let window = button.window else { return }
        let anchorScreenRect = window.convertToScreen(button.convert(button.bounds, to: nil))
        onLeftClick(anchorScreenRect)
    }

    private func presentContextMenu(from button: NSStatusBarButton) {
        guard let statusItem else { return }
        let menu = makeContextMenu()
        menu.delegate = self
        statusItem.menu = menu
        button.performClick(nil)
        statusItem.menu = nil
    }

    private func makeContextMenu() -> NSMenu {
        let menu = NSMenu()
        menu.autoenablesItems = false

        let configuration = settings.statusBarRunner
        let descriptor = activeDescriptor ?? catalog.resolvedDescriptor(for: configuration.runnerID)
        let localeCode = StatusBarRunnerCatalog.resolvedLocaleCode(for: settings.appLanguage)
        let runnerName = descriptor?.localizedName(localeCode: localeCode) ?? configuration.runnerID
        let detail = formattedStatusDetail(for: configuration)

        let headerView = RunnerStatusMenuHeaderView(title: runnerName, detail: detail)
        let headerItem = NSMenuItem()
        headerItem.view = headerView
        menu.addItem(headerItem)

        let pickerItem = NSMenuItem()
        pickerItem.view = RunnerMetricMenuPickerView(selectedMetric: configuration.driverMetric) { [weak self, weak headerView] metric in
            guard let self else { return }
            self.selectDriverMetric(metric)
            headerView?.update(detail: self.formattedStatusDetail(for: self.settings.statusBarRunner))
        }
        menu.addItem(pickerItem)

        menu.addItem(.separator())

        let slowDownItem = NSMenuItem(
            title: "statusBarRunner.option.slowDownUnderLoad".localized,
            action: #selector(toggleSlowDownUnderLoad(_:)),
            keyEquivalent: ""
        )
        slowDownItem.target = self
        slowDownItem.state = configuration.slowDownUnderLoad ? .on : .off
        menu.addItem(slowDownItem)

        let flipItem = NSMenuItem(
            title: "statusBarRunner.option.flipHorizontally".localized,
            action: #selector(toggleFlipHorizontally(_:)),
            keyEquivalent: ""
        )
        flipItem.target = self
        flipItem.state = configuration.isFlippedHorizontally ? .on : .off
        menu.addItem(flipItem)

        let isTemplateRunner = descriptor?.isTemplate ?? true
        let accentItem = NSMenuItem(
            title: "statusBarRunner.option.useAccentColor".localized,
            action: #selector(toggleAccentColor(_:)),
            keyEquivalent: ""
        )
        accentItem.target = self
        accentItem.isEnabled = isTemplateRunner
        accentItem.state = (isTemplateRunner && configuration.usesAccentColor) ? .on : .off
        menu.addItem(accentItem)

        return menu
    }

    private func formattedStatusDetail(for configuration: StatusBarRunnerConfiguration) -> String {
        let rate = currentPlaybackRate(for: configuration)
        let metricReadout = RunnerSpeedPolicy.formattedMetricReadout(
            metric: configuration.driverMetric,
            snapshot: latestSnapshot
        )
        return "\(metricReadout) · \(String(format: "%.1f FPS", rate.framesPerSecond))"
    }

    private func selectDriverMetric(_ metric: RunnerDriverMetric) {
        var next = settings.statusBarRunner
        guard next.driverMetric != metric else { return }
        next.driverMetric = metric
        settings.statusBarRunner = next
        applyConfiguration(next, forceReload: false)
    }

    @objc private func toggleSlowDownUnderLoad(_ sender: NSMenuItem) {
        var next = settings.statusBarRunner
        next.slowDownUnderLoad.toggle()
        settings.statusBarRunner = next
    }

    @objc private func toggleFlipHorizontally(_ sender: NSMenuItem) {
        var next = settings.statusBarRunner
        next.isFlippedHorizontally.toggle()
        settings.statusBarRunner = next
    }

    @objc private func toggleAccentColor(_ sender: NSMenuItem) {
        guard activeDescriptor?.isTemplate ?? true else { return }
        var next = settings.statusBarRunner
        next.usesAccentColor.toggle()
        settings.statusBarRunner = next
    }

    private func observeIfNeeded() {
        guard !isObserving else { return }
        isObserving = true

        monitor.statusBarMetricsPublisher
            .receive(on: DispatchQueue.main)
            .sink { [weak self] snapshot in
                guard let self else { return }
                self.latestSnapshot = snapshot
                self.updatePlaybackRate()
            }
            .store(in: &cancellables)

        settings.$statusBarRunnerEnabled
            .dropFirst()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                self?.syncStatusItem()
            }
            .store(in: &cancellables)

        settings.$statusBarRunner
            .dropFirst()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] configuration in
                self?.applyConfiguration(configuration, forceReload: false)
            }
            .store(in: &cancellables)

        settings.$appLanguage
            .dropFirst()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                self?.refreshTintAndFallbackImage()
            }
            .store(in: &cancellables)

        let workspaceCenter = NSWorkspace.shared.notificationCenter
        workspaceObservers.append(
            workspaceCenter.addObserver(
                forName: NSWorkspace.willSleepNotification,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.isSystemAsleep = true
                    self?.updatePlaybackRate()
                }
            }
        )
        workspaceObservers.append(
            workspaceCenter.addObserver(
                forName: NSWorkspace.didWakeNotification,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.isSystemAsleep = false
                    self?.updatePlaybackRate()
                }
            }
        )
        workspaceObservers.append(
            workspaceCenter.addObserver(
                forName: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.updatePlaybackRate()
                }
            }
        )

        defaultObservers.append(
            NotificationCenter.default.addObserver(
                forName: NSColor.systemColorsDidChangeNotification,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.refreshTintAndFallbackImage()
                }
            }
        )
    }

    private func removeNotificationObservers() {
        let workspaceCenter = NSWorkspace.shared.notificationCenter
        for observer in workspaceObservers {
            workspaceCenter.removeObserver(observer)
        }
        workspaceObservers.removeAll()

        let defaultCenter = NotificationCenter.default
        for observer in defaultObservers {
            defaultCenter.removeObserver(observer)
        }
        defaultObservers.removeAll()
    }
}
