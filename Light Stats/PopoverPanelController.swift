import AppKit
import SwiftUI

@MainActor
final class PopoverPanelController {

    let panel: KeyablePanel

    private let statusItemWindowProvider: () -> NSWindow?
    private let additionalStatusItemWindowsProvider: () -> [NSWindow]
    private let activeTerminationLookup: (String?, pid_t) -> AppMemoryManager.ActiveTermination?
    private let onVisibilityChanged: (Bool) -> Void

    private struct AutoCloseRecord {
        let closedAt: Date
        let anchor: PanelAnchor?
    }

    private var isDismissingPanel = false
    private var lastAutoClose: AutoCloseRecord?
    private var globalClickMonitor: Any?
    private var localClickMonitor: Any?
    private var lastOutsideMouseDownAt: Date?
    private var panelAnchor: PanelAnchor?

    var isVisible: Bool {
        panel.isVisible
    }

    init(
        rootView: some View,
        contentSize: NSSize = PopoverContentView.canvasSize,
        statusItemWindowProvider: @escaping () -> NSWindow? = { nil },
        additionalStatusItemWindowsProvider: @escaping () -> [NSWindow] = { [] },
        activeTerminationLookup: @escaping (String?, pid_t) -> AppMemoryManager.ActiveTermination? = { _, _ in nil },
        onVisibilityChanged: @escaping (Bool) -> Void = { _ in }
    ) {
        self.statusItemWindowProvider = statusItemWindowProvider
        self.additionalStatusItemWindowsProvider = additionalStatusItemWindowsProvider
        self.activeTerminationLookup = activeTerminationLookup
        self.onVisibilityChanged = onVisibilityChanged

        let panel = KeyablePanel(
            contentRect: NSRect(origin: .zero, size: contentSize),
            styleMask: [.nonactivatingPanel, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        panel.isFloatingPanel = true
        panel.level = .statusBar
        // 自动关闭交给 resignKey 处理（见 onResignKey），无需 hidesOnDeactivate。
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.ignoresMouseEvents = false
        panel.hasShadow = true
        panel.standardWindowButton(.closeButton)?.isHidden = true
        panel.standardWindowButton(.miniaturizeButton)?.isHidden = true
        panel.standardWindowButton(.zoomButton)?.isHidden = true
        panel.contentView = HitRetainingHostingView(rootView: rootView)
        self.panel = panel

        panel.onResignKey = { [weak self] in
            guard let self, self.shouldDismissOnResignKey() else { return }
            self.dismiss(reason: .resignKey)
        }
    }

    func toggleFromStatusItem(anchorScreenRect: NSRect) {
        if panel.isVisible {
            if panelAnchor != .pointer {
                dismiss(reason: .statusItemToggle)
                return
            }
        } else if let autoClose = lastAutoClose,
                  Date().timeIntervalSince(autoClose.closedAt) < 0.25,
                  autoClose.anchor != .pointer {
            // 图标下方的面板因点图标先 resignKey 再进这里，视为关闭，不要立刻重开。
            lastAutoClose = nil
            return
        }

        lastAutoClose = nil
        let panelSize = panel.frame.size
        let origin = NSPoint(
            x: anchorScreenRect.midX - (panelSize.width / 2),
            y: anchorScreenRect.minY - panelSize.height - 6
        )
        show(at: origin, source: "statusItem")
    }

    func toggleCleanupAtPointer() {
        if panel.isVisible {
            dismiss(reason: .hotkeyToggle)
            return
        }
        let mouse = NSEvent.mouseLocation
        let screen = NSScreen.screens.first { $0.frame.contains(mouse) } ?? NSScreen.main
        let visibleFrame = screen?.visibleFrame ?? NSRect(origin: mouse, size: panel.frame.size)
        let origin = PanelPointerPlacement.origin(
            size: panel.frame.size,
            mouse: mouse,
            visibleFrame: visibleFrame
        )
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
        guard panel.isVisible else { return }
        dismiss(reason: .resignActive)
    }

    func dismiss(reason: PanelDismissReason) {
        guard panel.isVisible, !isDismissingPanel else { return }
        isDismissingPanel = true
        defer { isDismissingPanel = false }
        recordPanelClosed(reason: reason)
        panel.endAttachedSheets()
        panel.orderOut(nil)
        if reason.isAutomatic {
            lastAutoClose = AutoCloseRecord(closedAt: Date(), anchor: panelAnchor)
        }
        panelAnchor = nil
        removeOutsideClickMonitors()
        onVisibilityChanged(false)
    }

    func shouldDismissOnResignKey(keyWindow: NSWindow? = NSApp.keyWindow) -> Bool {
        guard panel.isVisible, !isDismissingPanel else { return false }
        if panel.hasAttachedSheet || panel.ownsWindow(keyWindow) {
            return false
        }
        return true
    }

    func shouldDismissOnLocalMouseDown(in window: NSWindow?) -> Bool {
        guard panel.isVisible, !isDismissingPanel else { return false }
        if panel.ownsWindow(window) { return false }
        if let statusWindow = statusItemWindowProvider(), window === statusWindow { return false }
        if let window, additionalStatusItemWindowsProvider().contains(where: { $0 === window }) { return false }
        return true
    }

    private func show(at origin: NSPoint, source: String) {
        panel.setFrameOrigin(origin)
        var fields = panelDiagnosticFields()
        fields["source"] = source
        DiagnosticLogService.record(
            category: "popover",
            action: "opened",
            fields: fields
        )
        panelAnchor = source == "hotkey" ? .pointer : .statusItem
        onVisibilityChanged(true)
        if let sheet = panel.attachedSheet {
            panel.orderFront(nil)
            sheet.makeKeyAndOrderFront(nil)
        } else {
            panel.makeKeyAndOrderFront(nil)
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
        guard shouldDismissOnLocalMouseDown(in: event.window) else { return }
        lastOutsideMouseDownAt = Date()
        dismiss(reason: .localMouseDown)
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

    private func recordPanelClosed(reason: PanelDismissReason) {
        var fields = panelDiagnosticFields()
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

    private func panelDiagnosticFields() -> [String: String] {
        let frontmostApplication = NSWorkspace.shared.frontmostApplication
        let keyWindow = NSApp.keyWindow
        let role = PanelKeyWindowRole.resolve(
            className: keyWindow.map { String(describing: type(of: $0)) },
            identifier: keyWindow?.identifier?.rawValue,
            isModal: NSApp.modalWindow != nil,
            isOwnedPanel: keyWindow === panel
        )
        return [
            "frontmostApplication": frontmostApplication?.localizedName ?? "none",
            "frontmostBundleIdentifier": frontmostApplication?.bundleIdentifier ?? "none",
            "lightStatsActive": String(NSApp.isActive),
            "panelKey": String(panel.isKeyWindow),
            "panelVisible": String(panel.isVisible),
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
