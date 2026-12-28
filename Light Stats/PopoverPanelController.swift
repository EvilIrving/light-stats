import AppKit
import CoreGraphics
import SwiftUI

@MainActor
final class PopoverPanelController {

    struct EventProbe {
        var mouseLocation: NSPoint
        var modifierFlags: NSEvent.ModifierFlags
        var pressedMouseButtons: Int
        var secondsSinceLeftMouseDown: TimeInterval
        var secondsSinceRightMouseDown: TimeInterval
        var secondsSinceKeyDown: TimeInterval

        static func live() -> EventProbe {
            EventProbe(
                mouseLocation: NSEvent.mouseLocation,
                modifierFlags: NSEvent.modifierFlags,
                pressedMouseButtons: NSEvent.pressedMouseButtons,
                secondsSinceLeftMouseDown: CGEventSource.secondsSinceLastEventType(
                    .combinedSessionState,
                    eventType: .leftMouseDown
                ),
                secondsSinceRightMouseDown: CGEventSource.secondsSinceLastEventType(
                    .combinedSessionState,
                    eventType: .rightMouseDown
                ),
                secondsSinceKeyDown: CGEventSource.secondsSinceLastEventType(
                    .combinedSessionState,
                    eventType: .keyDown
                )
            )
        }
    }

    struct StatusItemHooks {
        var primaryRectOverride: (() -> NSRect?)?
        var additionalRectsOverride: (() -> [NSRect])?
        var eventProbeProvider: () -> EventProbe = { .live() }
        var clickSettleMilliseconds: Int = PopoverPanelController.defaultStatusItemSettleMilliseconds

        static let live = StatusItemHooks()
    }

    private static let idleTeardownDelayMilliseconds = 1_500
    private static let defaultStatusItemSettleMilliseconds = 180
    private static let recentDisqualifyingInputWindowSeconds: TimeInterval = 0.1

    var panel: KeyablePanel {
        ensurePanel()
    }

    var hasLoadedPanel: Bool {
        existingPanel != nil
    }

    private var existingPanel: KeyablePanel?
    private var idleTeardownTask: Task<Void, Never>?
    private var statusItemToggleSettleTask: Task<Void, Never>?
    private let makeRootView: () -> AnyView
    private let contentSize: NSSize
    private let statusItemWindowProvider: () -> NSWindow?
    private let additionalStatusItemWindowsProvider: () -> [NSWindow]
    private let statusItemHooks: StatusItemHooks
    private let activeTerminationLookup: (String?, pid_t) -> AppMemoryManager.ActiveTermination?
    private let onVisibilityChanged: (Bool) -> Void
    private let onPanelTeardown: () -> Void

    private var isDismissingPanel = false
    private var deferredStatusItemDismissReason: PanelDismissReason?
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
        statusItemHooks: StatusItemHooks = .live,
        activeTerminationLookup: @escaping (String?, pid_t) -> AppMemoryManager.ActiveTermination? = { _, _ in nil },
        onVisibilityChanged: @escaping (Bool) -> Void = { _ in },
        onPanelTeardown: @escaping () -> Void = {}
    ) {
        self.makeRootView = { AnyView(makeRootView()) }
        self.contentSize = contentSize
        self.statusItemWindowProvider = statusItemWindowProvider
        self.additionalStatusItemWindowsProvider = additionalStatusItemWindowsProvider
        self.statusItemHooks = statusItemHooks
        self.activeTerminationLookup = activeTerminationLookup
        self.onVisibilityChanged = onVisibilityChanged
        self.onPanelTeardown = onPanelTeardown
    }

    convenience init(
        rootView: some View,
        contentSize: NSSize = PopoverContentView.canvasSize,
        statusItemWindowProvider: @escaping () -> NSWindow? = { nil },
        additionalStatusItemWindowsProvider: @escaping () -> [NSWindow] = { [] },
        statusItemHooks: StatusItemHooks = .live,
        activeTerminationLookup: @escaping (String?, pid_t) -> AppMemoryManager.ActiveTermination? = { _, _ in nil },
        onVisibilityChanged: @escaping (Bool) -> Void = { _ in },
        onPanelTeardown: @escaping () -> Void = {}
    ) {
        self.init(
            makeRootView: { rootView },
            contentSize: contentSize,
            statusItemWindowProvider: statusItemWindowProvider,
            additionalStatusItemWindowsProvider: additionalStatusItemWindowsProvider,
            statusItemHooks: statusItemHooks,
            activeTerminationLookup: activeTerminationLookup,
            onVisibilityChanged: onVisibilityChanged,
            onPanelTeardown: onPanelTeardown
        )
    }

    func toggleFromStatusItem(anchorScreenRect: NSRect) {
        cancelStatusItemToggleInteraction()

        if existingPanel?.isVisible == true, panelAnchor != .pointer {
            dismiss(reason: .statusItemToggle)
            return
        }

        let panelSize = existingPanel?.frame.size ?? contentSize
        let origin = NSPoint(
            x: anchorScreenRect.midX - (panelSize.width / 2),
            y: anchorScreenRect.minY - panelSize.height - 6
        )
        show(at: origin, source: "statusItem")
    }

    func cancelStatusItemToggleInteraction() {
        statusItemToggleSettleTask?.cancel()
        statusItemToggleSettleTask = nil
        deferredStatusItemDismissReason = nil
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

    func handleGlobalMouseDown(
        eventType: NSEvent.EventType,
        modifierFlags: NSEvent.ModifierFlags? = nil
    ) {
        guard existingPanel?.isVisible == true, !isDismissingPanel else { return }
        let probe = statusItemHooks.eventProbeProvider()
        let resolvedFlags = modifierFlags ?? probe.modifierFlags
        if eventType == .leftMouseDown,
           isStatusItemToggleTarget(at: probe.mouseLocation, modifierFlags: resolvedFlags) {
            beginStatusItemToggleInteraction(deferredReason: .globalMouseDown)
            return
        }
        cancelStatusItemToggleInteraction()
        lastOutsideMouseDownAt = Date()
        dismiss(reason: .globalMouseDown)
    }

    func handlePanelDidResignKey(keyWindow: NSWindow? = NSApp.keyWindow) {
        guard shouldDismissOnResignKey(keyWindow: keyWindow) else { return }
        if shouldDeferAutoDismissForStatusItemToggle() {
            beginStatusItemToggleInteraction(deferredReason: .resignKey)
            return
        }
        cancelStatusItemToggleInteraction()
        dismiss(reason: .resignKey)
    }

    func handleAppDidResignActive() {
        guard existingPanel?.isVisible == true, !isDismissingPanel else { return }
        if shouldDeferAutoDismissForStatusItemToggle() {
            beginStatusItemToggleInteraction(deferredReason: .resignActive)
            return
        }
        cancelStatusItemToggleInteraction()
        dismiss(reason: .resignActive)
    }

    func dismiss(reason: PanelDismissReason) {
        guard let activePanel = existingPanel, activePanel.isVisible, !isDismissingPanel else { return }
        isDismissingPanel = true
        defer { isDismissingPanel = false }
        cancelStatusItemToggleInteraction()
        recordPanelClosed(panel: activePanel, reason: reason)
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
}

private extension PopoverPanelController {

    func resolvedPrimaryStatusItemRect() -> NSRect? {
        if let primaryRectOverride = statusItemHooks.primaryRectOverride {
            return primaryRectOverride()
        }
        return statusItemWindowProvider()?.frame
    }

    func resolvedAdditionalStatusItemRects() -> [NSRect] {
        if let additionalRectsOverride = statusItemHooks.additionalRectsOverride {
            return additionalRectsOverride()
        }
        return additionalStatusItemWindowsProvider().map(\.frame)
    }

    func isStatusItemWindow(_ window: NSWindow?) -> Bool {
        guard let window else { return false }
        if let statusWindow = statusItemWindowProvider(), window === statusWindow { return true }
        return additionalStatusItemWindowsProvider().contains(where: { $0 === window })
    }

    func isAdditionalStatusItemWindow(_ window: NSWindow?) -> Bool {
        guard let window else { return false }
        return additionalStatusItemWindowsProvider().contains(where: { $0 === window })
    }

    func isStatusItemToggleWindow(
        _ window: NSWindow?,
        modifierFlags: NSEvent.ModifierFlags
    ) -> Bool {
        guard let window else { return false }
        if let primary = statusItemWindowProvider(), window === primary {
            return true
        }
        guard !modifierFlags.contains(.control) else {
            return false
        }
        return additionalStatusItemWindowsProvider().contains(where: { $0 === window })
    }

    func isStatusItemToggleTarget(
        at point: NSPoint,
        modifierFlags: NSEvent.ModifierFlags
    ) -> Bool {
        if let primaryRect = resolvedPrimaryStatusItemRect(),
           primaryRect.width > 0,
           primaryRect.height > 0,
           primaryRect.insetBy(dx: -2, dy: -4).contains(point) {
            return true
        }
        guard !modifierFlags.contains(.control) else {
            return false
        }
        return resolvedAdditionalStatusItemRects().contains { rect in
            rect.width > 0 && rect.height > 0 && rect.insetBy(dx: -2, dy: -4).contains(point)
        }
    }

    func shouldDeferAutoDismissForStatusItemToggle() -> Bool {
        if deferredStatusItemDismissReason != nil {
            return true
        }
        let probe = statusItemHooks.eventProbeProvider()
        guard isStatusItemToggleTarget(at: probe.mouseLocation, modifierFlags: probe.modifierFlags) else {
            return false
        }
        if (probe.pressedMouseButtons & 1) != 0 {
            return true
        }
        let wasJustRightClicked = probe.secondsSinceRightMouseDown < Self.recentDisqualifyingInputWindowSeconds
            && probe.secondsSinceRightMouseDown < probe.secondsSinceLeftMouseDown
        if wasJustRightClicked {
            return false
        }
        let wasTriggeredByKeyboardShortcut = probe.secondsSinceKeyDown < Self.recentDisqualifyingInputWindowSeconds
            && probe.secondsSinceKeyDown < probe.secondsSinceLeftMouseDown
        if wasTriggeredByKeyboardShortcut {
            return false
        }
        return true
    }

    func beginStatusItemToggleInteraction(deferredReason: PanelDismissReason) {
        if deferredStatusItemDismissReason == nil {
            deferredStatusItemDismissReason = deferredReason
        }
        scheduleStatusItemToggleSettlement()
    }

    func scheduleStatusItemToggleSettlement() {
        statusItemToggleSettleTask?.cancel()
        let settleMilliseconds = max(20, statusItemHooks.clickSettleMilliseconds)
        let pollMilliseconds = max(10, min(40, settleMilliseconds / 3))
        statusItemToggleSettleTask = Task { @MainActor [weak self] in
            let holdDeadline = ContinuousClock.now + .seconds(10)
            while !Task.isCancelled, ContinuousClock.now < holdDeadline {
                guard let self else { return }
                if (self.statusItemHooks.eventProbeProvider().pressedMouseButtons & 1) == 0 {
                    break
                }
                try? await Task.sleep(for: .milliseconds(pollMilliseconds))
            }
            guard !Task.isCancelled else { return }
            try? await Task.sleep(for: .milliseconds(settleMilliseconds))
            guard !Task.isCancelled, let self else { return }
            guard let reason = self.deferredStatusItemDismissReason else { return }
            self.deferredStatusItemDismissReason = nil
            self.statusItemToggleSettleTask = nil
            if self.existingPanel?.isVisible == true {
                self.dismiss(reason: reason)
            }
        }
    }

    func ensurePanel() -> KeyablePanel {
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
            self?.handlePanelDidResignKey()
        }
        existingPanel = created
        return created
    }

    func scheduleIdleTeardown() {
        idleTeardownTask?.cancel()
        idleTeardownTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(Self.idleTeardownDelayMilliseconds))
            guard !Task.isCancelled, let self else { return }
            self.performIdleTeardownIfEligible()
        }
    }

    func performIdleTeardownIfEligible() {
        idleTeardownTask = nil
        guard !isDismissingPanel,
              let activePanel = existingPanel,
              !activePanel.isVisible,
              !activePanel.hasAttachedSheet else {
            return
        }
        autoreleasepool {
            cancelStatusItemToggleInteraction()
            activePanel.onResignKey = nil
            activePanel.contentView = nil
            activePanel.close()
        }
        existingPanel = nil
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(200))
            guard !Task.isCancelled, let self, self.existingPanel == nil else { return }
            self.onPanelTeardown()
        }
    }

    func show(at origin: NSPoint, source: String) {
        idleTeardownTask?.cancel()
        idleTeardownTask = nil
        cancelStatusItemToggleInteraction()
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

    func installOutsideClickMonitors() {
        removeOutsideClickMonitors()
        globalClickMonitor = NSEvent.addGlobalMonitorForEvents(
            matching: [.leftMouseDown, .rightMouseDown]
        ) { [weak self] event in
            self?.handleGlobalMouseDown(eventType: event.type, modifierFlags: event.modifierFlags)
        }
        localClickMonitor = NSEvent.addLocalMonitorForEvents(
            matching: [.leftMouseDown, .rightMouseDown]
        ) { [weak self] event in
            self?.handleLocalMouseDown(event)
            return event
        }
    }

    func handleLocalMouseDown(_ event: NSEvent) {
        if event.type == .leftMouseDown,
           isStatusItemToggleWindow(event.window, modifierFlags: event.modifierFlags) {
            beginStatusItemToggleInteraction(deferredReason: .localMouseDown)
            return
        }
        let isRunnerContextMenuClick = isAdditionalStatusItemWindow(event.window)
            && (event.type == .rightMouseDown
                || (event.type == .leftMouseDown && event.modifierFlags.contains(.control)))
        let isPrimaryRightClick = (event.window != nil && event.window === statusItemWindowProvider())
            && event.type == .rightMouseDown
        guard isRunnerContextMenuClick || isPrimaryRightClick || shouldDismissOnLocalMouseDown(in: event.window) else {
            return
        }
        cancelStatusItemToggleInteraction()
        lastOutsideMouseDownAt = Date()
        dismiss(reason: .localMouseDown)
    }

    func removeOutsideClickMonitors() {
        if let globalClickMonitor {
            NSEvent.removeMonitor(globalClickMonitor)
            self.globalClickMonitor = nil
        }
        if let localClickMonitor {
            NSEvent.removeMonitor(localClickMonitor)
            self.localClickMonitor = nil
        }
    }

    func recordPanelClosed(panel activePanel: KeyablePanel, reason: PanelDismissReason) {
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

    func panelDiagnosticFields(for activePanel: KeyablePanel) -> [String: String] {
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

    func isRecentOutsideClick() -> Bool {
        guard let lastOutsideMouseDownAt else { return false }
        return Date().timeIntervalSince(lastOutsideMouseDownAt) < 0.25
    }
}
