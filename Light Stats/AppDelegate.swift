import AppKit
import Combine
import Darwin
import SwiftUI

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {

    private var statusItem: NSStatusItem?
    private var statusBarView: StatusBarView?
    private var statusBarRunnerCoordinator: StatusBarRunnerCoordinator?
    private(set) var popoverController: PopoverPanelController?
    private var aboutWindow: NSWindow?
    var cancellables = Set<AnyCancellable>()

    let settings: SettingsManager
    private let monitor: SystemMonitor
    let displayControlManager: DisplayControlManager
    let appMemoryManager: AppMemoryManager
    private let activationPolicyService = ActivationPolicyService()
    let featureRegistry = RuntimeFeatureRegistry()

    override init() {
        self.settings = SettingsManager.shared
        self.monitor = SystemMonitor.shared
        self.displayControlManager = DisplayControlManager.shared
        self.appMemoryManager = AppMemoryManager.shared
        super.init()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        URLCache.shared = URLCache(memoryCapacity: 0, diskCapacity: 0)
        recordApplicationLaunch()
        DiagnosticReportService.recordEnvironmentBaseline()
        ScreenGeometryProvider.refreshOnMainActor()

        setupStatusItem()
        setupPopoverController()
        startCoreMonitoring()

        SettingsWindowController.shared.installMenuHook()
        DispatchQueue.main.async {
            SettingsWindowController.shared.installMenuHook()
        }

        _ = CleaningModeOverlayController.shared
        observeCleaningMode()

        activationPolicyService.start()

        registerRuntimeFeatures()
        featureRegistry.startAll()

        PermissionGuideCenter.shared.presentReplayIfRequested { [weak self] in self?.statusItemScreenRect }

        installAppNotifications()

        DispatchQueue.main.asyncAfter(deadline: .now() + 5) {
            UpdateManager.shared.checkOnLaunch()
        }
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if !flag,
           !SettingsWindowController.shared.isWindowLoaded,
           popoverController?.isVisible != true,
           let anchorRect = statusItemScreenRect {
            popoverController?.toggleFromStatusItem(anchorScreenRect: anchorRect)
        }
        return true
    }

    func closePanel() {
        popoverController?.close()
    }

    func stopRuntimeServices() {
        CleaningModeViewModel.shared.requestEarlyStop()
        CleaningModeOverlayController.shared.dismissImmediately()
        statusBarView?.stopFanAnimation()
        monitor.flushPendingTrendBucket()
        monitor.stopMonitoring()
        appMemoryManager.stopMonitoring()
        AIUsageMonitor.shared.stop()
        UsageWarmupManager.shared.stopAll()
        featureRegistry.stopAll()
        SMCInfo.shutdown()
    }

    private var statusItemScreenRect: CGRect? {
        guard let button = statusItem?.button, let window = button.window else { return nil }
        return window.convertToScreen(button.convert(button.bounds, to: nil))
    }

    private func setupStatusItem() {
        let initialWidth = StatusBarView.calculateWidth(
            settings: settings,
            hasFanHardware: monitor.hasFanHardware,
            hasBatteryHardware: monitor.hasBatteryHardware
        )

        statusItem = NSStatusBar.system.statusItem(withLength: initialWidth)

        if let button = statusItem?.button {
            let view = StatusBarView(frame: NSRect(x: 0, y: 0, width: initialWidth, height: 22))
            statusBarView = view
            button.addSubview(view)
            view.frame = button.bounds
            view.autoresizingMask = [.width, .height]
            button.imagePosition = .imageOnly
            view.attach(to: button)

            button.action = #selector(togglePanel)
            button.target = self
        }
    }

    private func setupPopoverController() {
        let monitor = self.monitor
        let displayControlManager = self.displayControlManager

        popoverController = PopoverPanelController(
            makeRootView: {
                PopoverContentView(initialTab: monitor.activePopoverTab)
                    .environmentObject(monitor)
                    .environmentObject(AIUsageMonitor.shared)
                    .environmentObject(displayControlManager)
            },
            statusItemWindowProvider: { [weak self] in self?.statusItem?.button?.window },
            additionalStatusItemWindowsProvider: { [weak self] in
                [self?.statusBarRunnerCoordinator?.statusItemWindow].compactMap { $0 }
            },
            activeTerminationLookup: { [weak self] bundleID, pid in
                self?.appMemoryManager.activeTermination(matchingBundleIdentifier: bundleID, pid: pid)
            },
            onVisibilityChanged: { [weak self] isVisible in
                self?.handlePopoverVisibilityChanged(isVisible)
            },
            onPanelTeardown: { [weak self, weak monitor] in
                OpticalAssetStore.purge()
                SVGIconLoader.shared.purge()
                monitor?.clearPopoverOnlyState()
                self?.appMemoryManager.purgePopoverState()
                _ = malloc_zone_pressure_relief(nil, 0)
            }
        )
    }

    private func handlePopoverVisibilityChanged(_ isVisible: Bool) {
        if isVisible {
            AIUsageMonitor.shared.setPopoverVisible(true)
            monitor.setPopoverVisible(true)
            displayControlManager.setPanelVisible(true)
            appMemoryManager.setActivePopoverTab(monitor.activePopoverTab)
            appMemoryManager.setPopoverVisible(true)
        } else {
            AIUsageMonitor.shared.setPopoverVisible(false)
            monitor.setPopoverVisible(false)
            displayControlManager.setPanelVisible(false)
            appMemoryManager.setPopoverVisible(false)
        }
    }

    @objc private func togglePanel() {
#if DEBUG
        if NSEvent.modifierFlags.contains(.option) {
            popoverController?.cancelStatusItemToggleInteraction()
            DebugSnapshot.dumpPanel()
            return
        }
#endif
        guard let anchorRect = statusItemScreenRect else { return }
        popoverController?.toggleFromStatusItem(anchorScreenRect: anchorRect)
    }

    private func startCoreMonitoring() {
        monitor.startMonitoring(interval: settings.refreshRate.interval)
        AIUsageMonitor.shared.start()
        UsageWarmupManager.shared.start()

        settings.$refreshRate
            .dropFirst()
            .receive(on: DispatchQueue.main)
            .sink { [weak monitor = self.monitor] newRate in
                monitor?.startMonitoring(interval: newRate.interval)
            }
            .store(in: &cancellables)

        monitor.statusBarMetricsPublisher
            .receive(on: DispatchQueue.main)
            .sink { [weak self] snapshot in
                self?.updateStatusBarText(snapshot: snapshot)
            }
            .store(in: &cancellables)

        Publishers.MergeMany([
            settings.$showLogo.dropFirst().map { _ in () }.eraseToAnyPublisher(),
            settings.$showCPU.dropFirst().map { _ in () }.eraseToAnyPublisher(),
            settings.$showGPU.dropFirst().map { _ in () }.eraseToAnyPublisher(),
            settings.$showMemory.dropFirst().map { _ in () }.eraseToAnyPublisher(),
            settings.$showDisk.dropFirst().map { _ in () }.eraseToAnyPublisher(),
            settings.$showNetwork.dropFirst().map { _ in () }.eraseToAnyPublisher(),
            settings.$showFan.dropFirst().map { _ in () }.eraseToAnyPublisher(),
            settings.$showBattery.dropFirst().map { _ in () }.eraseToAnyPublisher(),
            settings.$showHealth.dropFirst().map { _ in () }.eraseToAnyPublisher(),
            settings.$showStatusBarSeparator.dropFirst().map { _ in () }.eraseToAnyPublisher(),
            settings.$statusBarSeparatorWidth.dropFirst().map { _ in () }.eraseToAnyPublisher(),
            FeatureFlagStore.shared.$overrides.dropFirst().map { _ in () }.eraseToAnyPublisher()
        ])
        .receive(on: DispatchQueue.main)
        .sink { [weak self] in
            guard let self else { return }
            self.updateStatusBarText(snapshot: self.monitor.currentStatusBarSnapshot)
        }
        .store(in: &cancellables)
    }

    private func updateStatusBarText(snapshot: StatusBarSnapshot) {
        statusBarView?.updateValues(
            metrics: StatusBarView.Metrics(
                cpu: snapshot.cpu,
                gpu: snapshot.gpu,
                memory: snapshot.memory,
                disk: snapshot.disk,
                upload: snapshot.upload,
                download: snapshot.download,
                fan: snapshot.fan,
                battery: snapshot.battery,
                health: snapshot.health,
                hasFanHardware: snapshot.hasFanHardware,
                hasBatteryHardware: snapshot.hasBatteryHardware
            ),
            settings: settings
        )

        let newWidth = StatusBarView.calculateWidth(
            settings: settings,
            hasFanHardware: snapshot.hasFanHardware,
            hasBatteryHardware: snapshot.hasBatteryHardware
        )
        if let item = statusItem, abs(item.length - newWidth) > 0.01 {
            item.length = newWidth
        }
        if let view = statusBarView, abs(view.frame.size.width - newWidth) > 0.01 {
            view.frame.size.width = newWidth
        }
    }

    private func registerRuntimeFeatures() {
        featureRegistry.register(ScrollDirectionFeature(settings: settings))
        featureRegistry.register(WindowManagementCoordinator(settings: settings))
        featureRegistry.register(FindMouseFeature(settings: settings))
        featureRegistry.register(DefaultInputSourceFeature(settings: settings))
        featureRegistry.register(CleanupHotKeyFeature(settings: settings) { [weak self] in
            self?.popoverController?.toggleCleanupAtPointer()
        })
        featureRegistry.register(FinderMenuFeature(settings: settings))
        featureRegistry.register(KeepAwakeFeature(settings: settings))
        featureRegistry.register(DisplayControlFeature(settings: settings, manager: displayControlManager))
        let runnerCoordinator = StatusBarRunnerCoordinator(
            settings: settings,
            monitor: monitor
        ) { [weak self] anchorRect in
            self?.popoverController?.toggleFromStatusItem(anchorScreenRect: anchorRect)
        }
        statusBarRunnerCoordinator = runnerCoordinator
        featureRegistry.register(runnerCoordinator)
    }

    @objc private func handleShowAbout() {
        DiagnosticLogService.record(category: "about", action: "opened")
        if let existing = aboutWindow {
            existing.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
            return
        }

        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 280, height: 380),
            styleMask: [.titled, .closable],
            backing: .buffered,
            defer: false
        )
        window.titleVisibility = .hidden
        window.isReleasedWhenClosed = false
        window.identifier = NSUserInterfaceItemIdentifier(PanelKeyWindowRole.aboutIdentifier)
        window.center()
        window.contentViewController = NSHostingController(rootView: AboutView())

        aboutWindow = window
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    @objc private func handleAppDidResignActive() {
        popoverController?.handleAppDidResignActive()
    }

    @objc private func handleAppDidBecomeActive() {
        SettingsWindowController.shared.installMenuHook()
        guard !CleaningModeViewModel.shared.isActive else { return }
        featureRegistry.handleAppDidBecomeActive()
    }

    @objc private func handleWindowWillClose(_ notification: Notification) {
        guard let closing = notification.object as? NSWindow, closing === aboutWindow else { return }
        closing.contentViewController = nil
        aboutWindow = nil
    }

    private func installAppNotifications() {
        let center = NotificationCenter.default
        let notifications: [(Notification.Name, Selector)] = [
            (NSApplication.didBecomeActiveNotification, #selector(handleAppDidBecomeActive)),
            (NSApplication.didResignActiveNotification, #selector(handleAppDidResignActive)),
            (NSApplication.didChangeScreenParametersNotification, #selector(handleScreenParametersChanged)),
            (NSWindow.willCloseNotification, #selector(handleWindowWillClose(_:))),
            (.showAbout, #selector(handleShowAbout)),
            (.finderMenuActionFailed, #selector(handleFinderMenuActionFailed(_:))),
            (.finderMenuFilePanelWillPresent, #selector(handleFinderMenuFilePanelWillPresent)),
            (.finderMenuFilePanelDidDismiss, #selector(handleFinderMenuFilePanelDidDismiss))
        ]
        for (name, selector) in notifications {
            center.addObserver(self, selector: selector, name: name, object: nil)
        }
        NSWorkspace.shared.notificationCenter.addObserver(
            self,
            selector: #selector(handleApplicationActivated(_:)),
            name: NSWorkspace.didActivateApplicationNotification,
            object: nil
        )
    }

    private func recordApplicationLaunch() {
        DiagnosticLogService.record(
            category: "application",
            action: "launched",
            fields: [
                "version": Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "unknown",
                "build": Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "unknown"
            ]
        )
    }
}
