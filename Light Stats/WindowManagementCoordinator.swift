import AppKit
import Combine

@MainActor
final class WindowManagementCoordinator: NSObject, RuntimeFeature, NSMenuItemValidation, NSMenuDelegate {

    static let windowMenuActions: [(tag: Int, action: WindowSnapAction)] = [
        (1, .leftHalf), (2, .rightHalf), (3, .topHalf), (4, .bottomHalf), (5, .topLeft), (6, .topRight),
        (7, .bottomLeft), (8, .bottomRight), (9, .leftThird), (10, .leftTwoThirds), (11, .centerThird),
        (12, .rightTwoThirds), (13, .rightThird), (14, .previousDisplay), (15, .nextDisplay),
        (16, .maximize), (17, .center), (18, .restore), (19, .minimize)
    ]

    let id = "windowManagement"

    let settings: SettingsManager
    var windowControlsStatusItem: NSStatusItem?
    var windowControlPermissionAlertShown = false
    /// 用户原本所在的前台 App。原生分屏必须作用在它的窗口上，而打开我们自己的菜单会抢走前台。
    var lastExternalApplicationPID: pid_t?

    let windowSnappingService: WindowSnappingService
    let windowSnapPreview: WindowSnapPreviewService
    let windowDragMonitorService: WindowDragMonitoring
    let snapIslandController: SnapIslandController
    let windowThumbnailService: WindowThumbnailService
    let windowPreviewIndex: WindowPreviewIndex
    let dockHoverMonitor: DockHoverMonitoring
    let dockPreviewController: DockPreviewController
    let dockClickService: DockClickService
    let appSwitcherService: AppSwitcherControlling
    let trackpadSwitcherService: TrackpadSwitcherControlling
    let appSwitcherController: AppSwitcherController
    let focusedWindowObserver = FocusedWindowObserver()
    let windowSnapHotKeyService: WindowSnapHotKeyControlling
    let titlebarGestureService: TitlebarGestureControlling

    private var cancellables = Set<AnyCancellable>()
    private var isObserving = false

    init(settings: SettingsManager = .shared) {
        self.settings = settings
        let snappingService = WindowSnappingService()
        self.windowSnappingService = snappingService
        let snapPreview = WindowSnapPreviewService()
        self.windowSnapPreview = snapPreview
        self.windowSnapHotKeyService = WindowSnapHotKeyService(snappingService: snappingService)
        self.titlebarGestureService = TitlebarGestureService(
            snappingService: snappingService,
            previewService: snapPreview
        )
        self.windowDragMonitorService = WindowDragMonitorService()
        self.snapIslandController = SnapIslandController()
        self.windowThumbnailService = WindowThumbnailService()
        self.windowPreviewIndex = WindowPreviewIndex.shared
        self.dockHoverMonitor = DockHoverMonitorService()
        self.dockPreviewController = DockPreviewController()
        self.dockClickService = DockClickService()
        let switcherService = AppSwitcherService()
        self.appSwitcherService = switcherService
        self.trackpadSwitcherService = TrackpadSwitcherService(switcherService: switcherService)
        self.appSwitcherController = AppSwitcherController()
        super.init()

        configureWindowSnapPipeline()
        configureWindowPreviewPipeline()
        ApplicationActivationTracker.shared.seed(from: NSWorkspace.shared.runningApplications)
        if let frontmost = NSWorkspace.shared.frontmostApplication,
           frontmost.processIdentifier != ProcessInfo.processInfo.processIdentifier {
            lastExternalApplicationPID = frontmost.processIdentifier
        }
    }

    var isRunning: Bool {
        windowSnapHotKeyService.isRunning
            || titlebarGestureService.isRunning
            || windowDragMonitorService.isRunning
            || dockClickService.isRunning
            || dockHoverMonitor.isRunning
            || appSwitcherService.isRunning
            || trackpadSwitcherService.isRunning
    }

    var supportsSuspension: Bool { true }

    var health: RuntimeFeatureHealth {
        guard settings.windowManagementEnabled else { return .inactive }
        if isRunning { return .running }
        if !windowSnappingService.checkPermission(promptIfNeeded: false) {
            return .degraded(reason: "accessibilityMissing")
        }
        return .inactive
    }

    func startOrSync() {
        observePreferencesIfNeeded()
        syncWindowControlServices()
    }

    func handleAppDidBecomeActive() {
        refreshWindowThumbnailAuthorization()
        syncWindowControlServices()
    }

    func setSuspended(_ suspended: Bool) {
        titlebarGestureService.setSuspended(suspended)
        setWindowSnapPipelineSuspended(suspended)
        setWindowPreviewPipelineSuspended(suspended)
        windowSnapHotKeyService.setSuspended(suspended)
    }

    func handleApplicationActivated(_ pid: pid_t) {
        guard pid != ProcessInfo.processInfo.processIdentifier else { return }
        lastExternalApplicationPID = pid
        ApplicationActivationTracker.shared.record(processID: pid)
        if appSwitcherService.isRunning || dockHoverMonitor.isRunning {
            focusedWindowObserver.observeFrontmostApplication(pid)
        }
        windowPreviewIndex.invalidate()
    }

    func handleScreenParametersChanged() {
        ScreenGeometryProvider.refreshOnMainActor()
        snapIslandController.applyGeometryChange()
    }

    func stop() {
        cancellables.removeAll()
        isObserving = false
        windowSnapHotKeyService.stop()
        titlebarGestureService.stop()
        windowDragMonitorService.stop()
        dockClickService.stop()
        snapIslandController.dismissImmediately()
        windowSnapPreview.dismissImmediately()
        dockHoverMonitor.stop()
        dockPreviewController.dismissImmediately()
        trackpadSwitcherService.stop()
        appSwitcherService.stop()
        appSwitcherController.dismissImmediately()
        focusedWindowObserver.stop()
        removeWindowControlsStatusItem()
    }

    func syncWindowControlServices() {
        if settings.windowManagementEnabled {
            ensureWindowControlsStatusItem()
            startWindowSnapHotKeysOrPrompt()
            startTitlebarGesturesOrPrompt()
        } else {
            windowSnapHotKeyService.stop()
            titlebarGestureService.stop()
            removeWindowControlsStatusItem()
        }
        let configuration = settings.windowSnap
        applyWindowSnapConfiguration(configuration)
        syncWindowPreviewPipeline(configuration)
    }

    private func startWindowSnapHotKeysOrPrompt() {
        if windowSnapHotKeyService.start(shortcuts: settings.windowSnap.shortcuts) { return }
        guard settings.windowSnap.shortcuts.contains(where: \.isBound) else { return }
        if !windowSnappingService.checkPermission(promptIfNeeded: false) {
            presentWindowControlPermissionAlert()
        }
    }

    private func startTitlebarGesturesOrPrompt() {
        guard !titlebarGestureService.isRunning else { return }
        if titlebarGestureService.start() { return }
        presentWindowControlPermissionAlert()
    }

    func presentWindowControlPermissionAlert() {
        guard !windowControlPermissionAlertShown else { return }
        windowControlPermissionAlertShown = true
        AccessibilityPermission.presentSettingsAlert(
            title: "settings.windowControl.permissionTitle".localized,
            message: "settings.windowControl.permissionMessage".localized
        )
    }

    private func observePreferencesIfNeeded() {
        guard !isObserving else { return }
        isObserving = true

        settings.$windowManagementEnabled
            .dropFirst()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                self?.windowControlPermissionAlertShown = false
                self?.syncWindowControlServices()
            }
            .store(in: &cancellables)

        settings.$windowSnap
            .dropFirst()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] configuration in
                self?.applyWindowSnapConfiguration(configuration)
                self?.syncWindowPreviewPipeline(configuration)
            }
            .store(in: &cancellables)

        settings.$appLanguage
            .dropFirst()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                guard let self, self.settings.windowManagementEnabled else { return }
                self.rebuildWindowControlsMenu()
            }
            .store(in: &cancellables)

        FeatureFlagStore.shared.$overrides
            .dropFirst()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                self?.syncWindowControlServices()
            }
            .store(in: &cancellables)
    }
}
