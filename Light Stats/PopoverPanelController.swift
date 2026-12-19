import AppKit
import SwiftUI

@MainActor
final class PopoverPanelController {

    private static let idleTeardownDelayMilliseconds = 1_500

    var panel: KeyablePanel {
        ensurePanel()
    }

    var hasLoadedPanel: Bool {
        existingPanel != nil
    }

    private var existingPanel: KeyablePanel?
    private var idleTeardownTask: Task<Void, Never>?
    private let makeRootView: () -> AnyView
    private let contentSize: NSSize
    private let statusItemWindowProvider: () -> NSWindow?
    private let additionalStatusItemWindowsProvider: () -> [NSWindow]
    private let activeTerminationLookup: (String?, pid_t) -> AppMemoryManager.ActiveTermination?
    private let onVisibilityChanged: (Bool) -> Void
    private let onPanelTeardown: () -> Void

    private var isDismissingPanel = false
    private var pendingStatusItemCloseAnchor: PanelAnchor?
    private var statusItemMouseUpLocalMonitor: Any?
    private var statusItemMouseUpGlobalMonitor: Any?
    private var globalClickMonitor: Any?
    private var localClickMonitor: Any?
    private var lastOutsideMouseDownAt: Date?
    private var panelAnchor: PanelAnchor?

    var isVisible: Bool {
        existingPanel?.isVisible ?? false
    }

    init<Content: View>(
        makeRootView: @escaping () -> Content,
        contentSize: NSSize = PopoverContentView.canvasSize,
        statusItemWindowProvider: @escaping () -> NSWindow? = { nil },
        additionalStatusItemWindowsProvider: @escaping () -> [NSWindow] = { [] },
        activeTerminationLookup: @escaping (String?, pid_t) -> AppMemoryManager.ActiveTermination? = { _, _ in nil },
        onVisibilityChanged: @escaping (Bool) -> Void = { _ in },
        onPanelTeardown: @escaping () -> Void = {}
    ) {
        self.makeRootView = { AnyView(makeRootView()) }
        self.contentSize = contentSize
        self.statusItemWindowProvider = statusItemWindowProvider
        self.additionalStatusItemWindowsProvider = additionalStatusItemWindowsProvider
        self.activeTerminationLookup = activeTerminationLookup
        self.onVisibilityChanged = onVisibilityChanged
        self.onPanelTeardown = onPanelTeardown
    }

    convenience init(
        rootView: some View,
        contentSize: NSSize = PopoverContentView.canvasSize,
        statusItemWindowProvider: @escaping () -> NSWindow? = { nil },
        additionalStatusItemWindowsProvider: @escaping () -> [NSWindow] = { [] },
        activeTerminationLookup: @escaping (String?, pid_t) -> AppMemoryManager.ActiveTermination? = { _, _ in nil },
        onVisibilityChanged: @escaping (Bool) -> Void = { _ in },
        onPanelTeardown: @escaping () -> Void = {}
    ) {
        self.init(
            makeRootView: { rootView },
            contentSize: contentSize,
            statusItemWindowProvider: statusItemWindowProvider,
            additionalStatusItemWindowsProvider: additionalStatusItemWindowsProvider,
            activeTerminationLookup: activeTerminationLookup,
            onVisibilityChanged: onVisibilityChanged,
            onPanelTeardown: onPanelTeardown
        )
    }

    func toggleFromStatusItem(anchorScreenRect: NSRect) {
        let closedByCurrentStatusItemClick = pendingStatusItemCloseAnchor
        pendingStatusItemCloseAnchor = nil
        removeStatusItemMouseUpMonitors()

        if existingPanel?.isVisible == true {
            if panelAnchor != .pointer {
                dismiss(reason: .statusItemToggle)
                return
            }
        } else if let closedAnchor = closedByCurrentStatusItemClick,
                  closedAnchor != .pointer {
            // 图标下方的面板因点菜单栏图标在 mouseDown 先 resignKey 再进这里，视为同一次关闭点击，不立刻重开。
            return
        }

        let panelSize = existingPanel?.frame.size ?? contentSize
        let origin = NSPoint(
            x: anchorScreenRect.midX - (panelSize.width / 2),
            y: anchorScreenRect.minY - panelSize.height - 6
        )
        show(at: origin, source: "statusItem")
    }

    func recordStatusItemMouseDown() {
        guard existingPanel?.isVisible == true, !isDismissingPanel else { return }
        pendingStatusItemCloseAnchor = panelAnchor ?? .statusItem
        installStatusItemMouseUpMonitors()
    }

    func toggleCleanupAtPointer() {
        if existingPanel?.isVisible == true {
            dismiss(reason: .hotkeyToggle)
            return
        }
        let panelSize = existingPanel?.frame.size ?? contentSize
        let mouse = NSEvent.mouseLocation
        let screen = NSScreen.screens.first { $0.frame.contains(mouse) } ?? NSScreen.main
        let visibleFrame = screen?.visibleFrame ?? NSRect(origin: mouse, size: panelSize)
        let origin = PanelPointerPlacement.origin(
            size: panelSize,
            mouse: mouse,
            visibleFrame: visibleFrame
        )
        SystemMonitor.shared.setActivePopoverTab(1)
        AppMemoryManager.shared.setActivePopoverTab(1)
        NotificationCenter.default.post(
            name: .popoverSelectTab,
            object: nil,
            userInfo: ["tab": 1]
        )
        show(at: origin, source: "hotkey")
    }

    func close() {
        dismiss(reason: .externalRequest)
    }

    func handleAppDidResignActive() {
        guard existingPanel?.isVisible == true else { return }
        dismiss(reason: .resignActive)
    }

    func dismiss(reason: PanelDismissReason) {
        guard let activePanel = existingPanel, activePanel.isVisible, !isDismissingPanel else { return }
        isDismissingPanel = true
        defer { isDismissingPanel = false }
        let recordedReason: PanelDismissReason = (reason == .resignKey && pendingStatusItemCloseAnchor != nil)
            ? .statusItemToggle
            : reason
        recordPanelClosed(panel: activePanel, reason: recordedReason)
        activePanel.endAttachedSheets()
        activePanel.orderOut(nil)
        panelAnchor = nil
        removeOutsideClickMonitors()
        onVisibilityChanged(false)
        scheduleIdleTeardown()
    }

    func shouldDismissOnResignKey(keyWindow: NSWindow? = NSApp.keyWindow) -> Bool {
        guard let activePanel = existingPanel, activePanel.isVisible, !isDismissingPanel else {
            return false
        }
        if activePanel.hasAttachedSheet || activePanel.ownsWindow(keyWindow) {
            return false
        }
        return true
    }

    func shouldDismissOnLocalMouseDown(in window: NSWindow?) -> Bool {
        guard let activePanel = existingPanel, activePanel.isVisible, !isDismissingPanel else {
            return false
        }
        if activePanel.ownsWindow(window) { return false }
        if isStatusItemWindow(window) { return false }
        return true
    }

    private func isStatusItemWindow(_ window: NSWindow?) -> Bool {
        guard let window else { return false }
        if let statusWindow = statusItemWindowProvider(), window === statusWindow { return true }
        return additionalStatusItemWindowsProvider().contains(where: { $0 === window })
    }

    private func isLeftMousePressedOnStatusItem() -> Bool {
        guard (NSEvent.pressedMouseButtons & 1) != 0,
              !NSEvent.modifierFlags.contains(.control) else {
            return false
        }
        let mouseLocation = NSEvent.mouseLocation
        var candidateWindows: [NSWindow] = []
        if let primary = statusItemWindowProvider() {
            candidateWindows.append(primary)
        }
        candidateWindows.append(contentsOf: additionalStatusItemWindowsProvider())
        return candidateWindows.contains { window in
            window.frame.insetBy(dx: -2, dy: -4).contains(mouseLocation)
        }
    }

    private func ensurePanel() -> KeyablePanel {
        idleTeardownTask?.cancel()
        idleTeardownTask = nil
        if let existingPanel {
            return existingPanel
        }

        let created = KeyablePanel(
            contentRect: NSRect(origin: .zero, size: contentSize),
            styleMask: [.nonactivatingPanel, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        created.isFloatingPanel = true
        created.level = .statusBar
        // 自动关闭交给 resignKey 处理（见 onResignKey），无需 hidesOnDeactivate。
        created.hidesOnDeactivate = false
        created.isReleasedWhenClosed = false
        created.isOpaque = false
        created.backgroundColor = .clear
        created.ignoresMouseEvents = false
        created.hasShadow = true
        created.standardWindowButton(.closeButton)?.isHidden = true
        created.standardWindowButton(.miniaturizeButton)?.isHidden = true
        created.standardWindowButton(.zoomButton)?.isHidden = true
        created.contentView = HitRetainingHostingView(rootView: makeRootView())
        created.onResignKey = { [weak self] in
            guard let self, self.shouldDismissOnResignKey() else { return }
            if self.isLeftMousePressedOnStatusItem() {
                self.recordStatusItemMouseDown()
            }
            self.dismiss(reason: .resignKey)
        }
        existingPanel = created
        return created
    }

    private func scheduleIdleTeardown() {
        idleTeardownTask?.cancel()
        idleTeardownTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(Self.idleTeardownDelayMilliseconds))
            guard !Task.isCancelled, let self else { return }
            self.performIdleTeardownIfEligible()
        }
    }

    private func performIdleTeardownIfEligible() {
        idleTeardownTask = nil
        guard !isDismissingPanel,
              let activePanel = existingPanel,
              !activePanel.isVisible,
              !activePanel.hasAttachedSheet else {
            return
        }
        autoreleasepool {
            removeStatusItemMouseUpMonitors()
            pendingStatusItemCloseAnchor = nil
            activePanel.onResignKey = nil
            activePanel.contentView = nil
            activePanel.close()
        }
        existingPanel = nil
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(200))
            guard let self, self.existingPanel == nil else { return }
            self.onPanelTeardown()
        }
    }

    private func show(at origin: NSPoint, source: String) {
        idleTeardownTask?.cancel()
        idleTeardownTask = nil
        pendingStatusItemCloseAnchor = nil
        removeStatusItemMouseUpMonitors()
        let activePanel = ensurePanel()
        activePanel.setFrameOrigin(origin)
        var fields = panelDiagnosticFields(for: activePanel)
        fields["source"] = source
        DiagnosticLogService.record(
            category: "popover",
            action: "opened",
            fields: fields
        )
        panelAnchor = source == "hotkey" ? .pointer : .statusItem
        onVisibilityChanged(true)
        if let sheet = activePanel.attachedSheet {
            activePanel.orderFront(nil)
            sheet.makeKeyAndOrderFront(nil)
        } else {
            activePanel.makeKeyAndOrderFront(nil)
        }
        NSApp.activate(ignoringOtherApps: true)
        installOutsideClickMonitors()
    }

    private func installOutsideClickMonitors() {
        removeOutsideClickMonitors()
        globalClickMonitor = NSEvent.addGlobalMonitorForEvents(
            matching: [.leftMouseDown, .rightMouseDown]
        ) { [weak self] _ in
            guard let self else { return }
            self.lastOutsideMouseDownAt = Date()
            self.dismiss(reason: .globalMouseDown)
        }
        localClickMonitor = NSEvent.addLocalMonitorForEvents(
            matching: [.leftMouseDown, .rightMouseDown]
        ) { [weak self] event in
            self?.handleLocalMouseDown(event)
            return event
        }
    }

    private func handleLocalMouseDown(_ event: NSEvent) {
        if event.type == .leftMouseDown,
           !event.modifierFlags.contains(.control),
           isStatusItemWindow(event.window) {
            recordStatusItemMouseDown()
            return
        }
        guard shouldDismissOnLocalMouseDown(in: event.window) else { return }
        lastOutsideMouseDownAt = Date()
        dismiss(reason: .localMouseDown)
    }

    private func installStatusItemMouseUpMonitors() {
        removeStatusItemMouseUpMonitors()
        statusItemMouseUpLocalMonitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseUp]) { [weak self] event in
            self?.schedulePendingStatusItemCloseCleanup()
            return event
        }
        statusItemMouseUpGlobalMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseUp]) { [weak self] _ in
            self?.schedulePendingStatusItemCloseCleanup()
        }
    }

    private func schedulePendingStatusItemCloseCleanup() {
        removeStatusItemMouseUpMonitors()
        DispatchQueue.main.async { [weak self] in
            self?.pendingStatusItemCloseAnchor = nil
        }
    }

    private func removeStatusItemMouseUpMonitors() {
        if let statusItemMouseUpLocalMonitor {
            NSEvent.removeMonitor(statusItemMouseUpLocalMonitor)
            self.statusItemMouseUpLocalMonitor = nil
        }
        if let statusItemMouseUpGlobalMonitor {
            NSEvent.removeMonitor(statusItemMouseUpGlobalMonitor)
            self.statusItemMouseUpGlobalMonitor = nil
        }
    }

    private func removeOutsideClickMonitors() {
        if let globalClickMonitor {
            NSEvent.removeMonitor(globalClickMonitor)
            self.globalClickMonitor = nil
        }
        if let localClickMonitor {
            NSEvent.removeMonitor(localClickMonitor)
            self.localClickMonitor = nil
        }
    }

    private func recordPanelClosed(panel activePanel: KeyablePanel, reason: PanelDismissReason) {
        var fields = panelDiagnosticFields(for: activePanel)
        let frontmost = NSWorkspace.shared.frontmostApplication
        let frontmostBundleId = frontmost?.bundleIdentifier ?? "none"
        let frontmostPid = frontmost?.processIdentifier ?? -1

        fields["automatic"] = String(reason.isAutomatic)
        fields["reason"] = reason.rawValue
        fields["recentOutsideClick"] = String(isRecentOutsideClick())

        if let termination = activeTerminationLookup(frontmost?.bundleIdentifier, frontmostPid) {
            fields["terminationInFlight"] = "true"
            fields["terminationTarget"] = termination.appName
            fields["terminationTargetBundleId"] = termination.bundleIdentifier ?? "none"
            let matchesBundle = termination.bundleIdentifier != nil && termination.bundleIdentifier == frontmostBundleId
            let matchesPid = termination.pid == frontmostPid
            fields["frontmostMatchesTerminationTarget"] = String(matchesBundle || matchesPid)
        } else {
            fields["terminationInFlight"] = "false"
        }

        let role = PanelKeyWindowRole(rawValue: fields["keyWindowRole"] ?? "") ?? .other
        let classification = PanelCloseClassification.classify(
            reason: reason,
            keyWindowRole: role,
            recentOutsideClick: fields["recentOutsideClick"] == "true",
            terminationInFlight: fields["terminationInFlight"] == "true",
            frontmostMatchesTerminationTarget: fields["frontmostMatchesTerminationTarget"] == "true"
        )
        fields["classification"] = classification.rawValue

        DiagnosticLogService.record(
            category: "popover",
            action: "closed",
            fields: fields
        )
    }

    private func panelDiagnosticFields(for activePanel: KeyablePanel) -> [String: String] {
        let frontmostApplication = NSWorkspace.shared.frontmostApplication
        let keyWindow = NSApp.keyWindow
        let role = PanelKeyWindowRole.resolve(
            className: keyWindow.map { String(describing: type(of: $0)) },
            identifier: keyWindow?.identifier?.rawValue,
            isModal: NSApp.modalWindow != nil,
            isOwnedPanel: keyWindow === activePanel
        )
        return [
            "frontmostApplication": frontmostApplication?.localizedName ?? "none",
            "frontmostBundleIdentifier": frontmostApplication?.bundleIdentifier ?? "none",
            "lightStatsActive": String(NSApp.isActive),
            "panelKey": String(activePanel.isKeyWindow),
            "panelVisible": String(activePanel.isVisible),
            "keyWindowClass": keyWindow.map { String(describing: type(of: $0)) } ?? "none",
            "keyWindowRole": role.rawValue,
            "ownWindowKeyed": String(role.isOwnWindow)
        ]
    }

    private func isRecentOutsideClick() -> Bool {
        guard let lastOutsideMouseDownAt else { return false }
        return Date().timeIntervalSince(lastOutsideMouseDownAt) < 0.25
    }
}
