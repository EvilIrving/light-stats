//
//  AppSwitcherController.swift
//  Light Stats
//

import AppKit
import OSLog
import SwiftUI

/// Owns the ⌘Tab switcher panel.
///
/// Draws whatever session the service reports and nothing else: the selection model, the key
/// handling, and the commit all live in `AppSwitcherService` and `AppSwitcherSession`. This class is
/// the part that has to touch a window, which is exactly the part that cannot be unit tested, so it
/// is kept as thin as it can be.
@MainActor
final class AppSwitcherController {

    private let logger = AppLogger(category: "AppSwitcher")
    private var window: PreviewOverlayWindow?
    private var hostingView: NSHostingView<AnyView>?
    private var thumbnailService: WindowThumbnailService?

    private var generation: UInt64 = 0
    private var isShowing = false

    /// The pointer's half of the interaction: hovering selects, clicking switches. Both go straight
    /// to the service, which owns the session — the panel never keeps a selection of its own.
    var onHover: ((AppSwitcherPointerTarget) -> Void)?
    var onChoose: ((AppSwitcherPointerTarget) -> Void)?
    /// Where the panel ended up, in screen coordinates, or `nil` when it is gone. The event tap uses
    /// it so a click on the panel reaches the panel and a click anywhere else does not reach at all.
    var onFrameChanged: ((CGRect?) -> Void)?

    var isPanelVisible: Bool { isShowing }

    func update(thumbnailService: WindowThumbnailService?, configuration: SnapConfiguration) {
        self.thumbnailService = configuration.isWindowThumbnailsEnabled ? thumbnailService : nil
    }

    /// Draws `session`. Called on every Tab, so it must be cheap after the first frame.
    func show(session: AppSwitcherSession, on screen: NSScreen?) {
        let screen = screen ?? NSScreen.main
        guard let screen else { return }

        let frame: CGRect
        let content: AnyView
        switch session.mode {
        case .twoLevel:
            guard let group = session.selectedGroup else {
                dismiss()
                return
            }
            let metrics = AppSwitcherLayout.metrics(
                windowCount: group.windows.count,
                appCount: session.groups.count,
                available: screen.visibleFrame.size,
                showsAppRow: session.groups.count > 1
            )
            frame = AppSwitcherLayout.panelFrame(size: metrics.panelSize, available: screen.visibleFrame)
            content = AnyView(AppSwitcherView(
                session: session,
                metrics: metrics,
                thumbnailService: thumbnailService,
                onHover: { [weak self] target in self?.onHover?(target) },
                onChoose: { [weak self] target in self?.onChoose?(target) }
            ))
        case .grid:
            guard !session.flatWindows.isEmpty else {
                dismiss()
                return
            }
            let metrics = AppSwitcherGridLayout.metrics(
                windowCount: session.flatWindows.count,
                available: screen.visibleFrame.size
            )
            frame = AppSwitcherLayout.panelFrame(size: metrics.panelSize, available: screen.visibleFrame)
            content = AnyView(AppSwitcherGridView(
                session: session,
                metrics: metrics,
                thumbnailService: thumbnailService,
                onHover: { [weak self] target in self?.onHover?(target) },
                onChoose: { [weak self] target in self?.onChoose?(target) }
            ))
        }

        let activeWindow = ensureWindow()
        rebuildContent(content, in: activeWindow)

        let wasShowing = isShowing
        if !isShowing {
            generation += 1
            activeWindow.alphaValue = 0
            activeWindow.orderFrontRegardless()
        }
        isShowing = true
        if wasShowing, activeWindow.frame != frame {
            NSAnimationContext.runAnimationGroup { context in
                context.duration = 0.12
                context.timingFunction = CAMediaTimingFunction(name: .easeOut)
                activeWindow.animator().setFrame(frame, display: true)
            }
        } else {
            activeWindow.setFrame(frame, display: true)
        }
        onFrameChanged?(ScreenGeometryProvider.toAccessibility(frame))
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.08
            context.timingFunction = CAMediaTimingFunction(name: .easeOut)
            activeWindow.animator().alphaValue = 1
        }
    }

    func dismiss() {
        guard isShowing else { return }
        generation += 1
        isShowing = false
        onFrameChanged?(nil)
        guard let activeWindow = window else { return }
        let token = generation
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.08
            activeWindow.animator().alphaValue = 0
        } completionHandler: { [weak self] in
            Task { @MainActor in
                guard let self, self.generation == token else { return }
                self.releaseWindow()
            }
        }
    }

    func dismissImmediately() {
        generation += 1
        isShowing = false
        onFrameChanged?(nil)
        releaseWindow()
    }

    private func ensureWindow() -> PreviewOverlayWindow {
        if let window { return window }
        let created = PreviewOverlayWindow(contentRect: .zero, acceptsMouse: true)
        created.appearance = NSAppearance(named: .darkAqua)
        window = created
        return created
    }

    private func releaseWindow() {
        hostingView = nil
        window?.contentView = nil
        window?.alphaValue = 0
        window?.orderOut(nil)
        window = nil
        AppSwitcherView.clearIconCache()
        WindowThumbnailView.clearIconCache()
    }

    private func rebuildContent(_ content: AnyView, in activeWindow: PreviewOverlayWindow) {
        if let hostingView {
            hostingView.rootView = content
            return
        }
        let hosting = NSHostingView(rootView: content)
        hosting.sizingOptions = []
        hosting.autoresizingMask = [.width, .height]
        hosting.frame = activeWindow.contentLayoutRect
        hosting.wantsLayer = true
        hosting.layer?.backgroundColor = NSColor.clear.cgColor
        activeWindow.contentView = hosting
        hostingView = hosting
    }
}
