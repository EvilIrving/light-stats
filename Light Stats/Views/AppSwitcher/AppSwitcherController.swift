//
//  AppSwitcherController.swift
//  Light Stats
//

import AppKit
import OSLog
import SwiftUI

/// Owns the full-window grid switcher panel.
///
/// Reuses a single `PreviewOverlayWindow`, `NSHostingView`, and `@Observable` `AppSwitcherPanelState`
/// across sessions so summoning the panel takes sub-millisecond window ordering and swiping across
/// tiles updates only `selectedIndex` at native ProMotion frame rates.
@MainActor
final class AppSwitcherController {

    private let state = AppSwitcherPanelState()
    private var window: PreviewOverlayWindow?
    private var hostingView: NSHostingView<AppSwitcherGridView>?
    private var thumbnailService: WindowThumbnailService?

    private var generation: UInt64 = 0
    private var isShowing = false
    private var renderedWindowIDs: [String] = []
    private var renderedScreenFrame: CGRect = .zero

    var onHover: ((Int) -> Void)?
    var onChoose: ((Int) -> Void)?
    var onFrameChanged: ((CGRect?) -> Void)?
    var onGridColumnsChanged: ((Int) -> Void)?
    var onMetricsChanged: ((AppSwitcherGridLayout.Metrics?) -> Void)?

    var isPanelVisible: Bool { isShowing }

    func update(thumbnailService: WindowThumbnailService?) {
        self.thumbnailService = thumbnailService
        state.thumbnailService = thumbnailService
    }

    func show(session: AppSwitcherSession, on screen: NSScreen?) {
        guard !session.windows.isEmpty else {
            dismiss()
            return
        }
        let targetScreen = screen ?? NSScreen.main
        guard let targetScreen else { return }

        let available = targetScreen.visibleFrame
        let currentIDs = session.windows.map(\.id)
        let layoutChanged = !isShowing
            || currentIDs != renderedWindowIDs
            || available != renderedScreenFrame

        // Fast path during trackpad/keyboard stepping: nothing changed except the highlighted tile.
        if !layoutChanged {
            state.selectedIndex = session.selectedIndex
            return
        }

        let metrics = AppSwitcherGridLayout.metrics(
            windowCount: session.windows.count,
            available: available.size
        )
        let frame = AppSwitcherGridLayout.panelFrame(size: metrics.panelSize, available: available)

        state.thumbnailService = thumbnailService
        state.metrics = metrics
        state.windows = session.windows
        state.selectedIndex = session.selectedIndex
        renderedWindowIDs = currentIDs
        renderedScreenFrame = available
        onGridColumnsChanged?(metrics.columns)
        onMetricsChanged?(metrics)

        let activeWindow = ensureWindow()
        ensureHostingView(in: activeWindow)

        if !isShowing {
            generation &+= 1
            isShowing = true
            activeWindow.setFrame(frame, display: true)
            activeWindow.alphaValue = 0
            activeWindow.orderFrontRegardless()
            onFrameChanged?(ScreenGeometryProvider.toAccessibility(frame))
            NSAnimationContext.runAnimationGroup { context in
                context.duration = 0.08
                context.timingFunction = CAMediaTimingFunction(name: .easeOut)
                activeWindow.animator().alphaValue = 1
            }
        } else {
            if activeWindow.frame != frame {
                activeWindow.setFrame(frame, display: true)
            }
            onFrameChanged?(ScreenGeometryProvider.toAccessibility(frame))
        }
    }

    func dismiss() {
        guard isShowing else { return }
        generation &+= 1
        isShowing = false
        renderedWindowIDs = []
        onFrameChanged?(nil)
        onMetricsChanged?(nil)
        guard let activeWindow = window else { return }
        let token = generation
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.06
            context.timingFunction = CAMediaTimingFunction(name: .easeOut)
            activeWindow.animator().alphaValue = 0
        } completionHandler: { [weak self] in
            MainActor.assumeIsolated {
                self?.completeDismissIfCurrent(token: token)
            }
        }
    }

    private func completeDismissIfCurrent(token: UInt64) {
        guard generation == token else { return }
        parkWindow()
    }

    func dismissImmediately() {
        generation &+= 1
        isShowing = false
        renderedWindowIDs = []
        onFrameChanged?(nil)
        onMetricsChanged?(nil)
        releaseWindow()
    }

    private func ensureWindow() -> PreviewOverlayWindow {
        if let window { return window }
        let created = PreviewOverlayWindow(contentRect: .zero, acceptsMouse: true)
        created.appearance = NSAppearance(named: .darkAqua)
        window = created
        return created
    }

    private func ensureHostingView(in activeWindow: PreviewOverlayWindow) {
        guard hostingView == nil else { return }
        let root = AppSwitcherGridView(
            state: state,
            onHover: { [weak self] index in self?.onHover?(index) },
            onChoose: { [weak self] index in self?.onChoose?(index) }
        )
        let hosting = NSHostingView(rootView: root)
        hosting.sizingOptions = []
        hosting.autoresizingMask = [.width, .height]
        hosting.frame = activeWindow.contentLayoutRect
        hosting.wantsLayer = true
        hosting.layer?.backgroundColor = NSColor.clear.cgColor
        activeWindow.contentView = hosting
        hostingView = hosting
    }

    /// Hides the window and drops window-item references while keeping the warm AppKit shell ready
    /// for an instant next summon.
    private func parkWindow() {
        state.windows = []
        state.selectedIndex = 0
        window?.alphaValue = 0
        window?.orderOut(nil)
    }

    private func releaseWindow() {
        state.windows = []
        state.selectedIndex = 0
        hostingView = nil
        window?.contentView = nil
        window?.alphaValue = 0
        window?.orderOut(nil)
        window = nil
        WindowThumbnailView.clearIconCache()
    }
}
