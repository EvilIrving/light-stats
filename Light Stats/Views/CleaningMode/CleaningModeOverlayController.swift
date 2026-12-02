//
//  CleaningModeOverlayController.swift
//  Light Stats
//
//  清洁模式遮罩窗口管理：为每个 NSScreen 建一个可成为 key 窗口的全屏无边框遮罩，
//  配合系统级 presentationOptions 与应用内本地按键吞噬，防止在安全输入或其他异常
//  状态下按键回流到原前台应用或触发系统快捷键。
//

import AppKit
import Carbon
import Combine
import SwiftUI

/// 可成为 key/main 的无边框遮罩窗口：
/// 普通 borderless NSWindow 的 `canBecomeKey` 默认为 false，无法真正接管键盘焦点。
/// 重写按键与等价快捷键方法作为第二道防线，吞掉任何绕过全局 tap 落入本应用的按键。
private final class CleaningOverlayWindow: NSWindow {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }

    override func keyDown(with event: NSEvent) {}
    override func keyUp(with event: NSEvent) {}
    override func flagsChanged(with event: NSEvent) {}
    override func performKeyEquivalent(with event: NSEvent) -> Bool { true }
    override func cancelOperation(_ sender: Any?) {}
}

@MainActor
final class CleaningModeOverlayController {

    static let shared = CleaningModeOverlayController()

    /// 清洁模式下的系统展示锁定选项：直接由 WindowServer/Dock 禁用 ⌘Tab、⌘⌥Esc、
    /// ⌘Q/电源会话对话框、⌘H 与 Dock/菜单栏唤出，不依赖 CGEventTap。
    static let lockedPresentationOptions: NSApplication.PresentationOptions = [
        .hideDock,
        .hideMenuBar,
        .disableProcessSwitching,
        .disableForceQuit,
        .disableSessionTermination,
        .disableHideApplication,
        .disableAppleMenu,
    ]

    private let viewModel: CleaningModeViewModel
    private let logger = AppLogger(category: "CleaningModeOverlay")
    private var windows: [NSWindow] = []
    private var cancellables = Set<AnyCancellable>()
    private var localEventMonitor: Any?
    private var savedPresentationOptions: NSApplication.PresentationOptions?

    init(viewModel: CleaningModeViewModel = .shared) {
        self.viewModel = viewModel
        observe()
    }

    private func observe() {
        viewModel.$isActive
            .removeDuplicates()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] isActive in
                isActive ? self?.showOverlays() : self?.hideOverlays()
            }
            .store(in: &cancellables)
    }

    private func showOverlays() {
        if savedPresentationOptions == nil {
            savedPresentationOptions = NSApp.presentationOptions
        }
        NSApp.presentationOptions = Self.lockedPresentationOptions
        installLocalKeyMonitor()
        rebuildWindows()

        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handleScreenChange),
            name: NSApplication.didChangeScreenParametersNotification,
            object: nil
        )
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handleAppResignActive),
            name: NSApplication.didResignActiveNotification,
            object: nil
        )

        if IsSecureEventInputEnabled() {
            logger.notice("Secure Event Input remained enabled after activating cleaning overlay")
            DiagnosticLogService.record(
                level: .warning,
                category: "cleaningMode",
                action: "secureInputActive"
            )
        }
    }

    func dismissImmediately() {
        hideOverlays()
    }

    private func hideOverlays() {
        NotificationCenter.default.removeObserver(
            self,
            name: NSApplication.didChangeScreenParametersNotification,
            object: nil
        )
        NotificationCenter.default.removeObserver(
            self,
            name: NSApplication.didResignActiveNotification,
            object: nil
        )
        removeLocalKeyMonitor()
        windows.forEach { $0.orderOut(nil) }
        windows.removeAll()
        if let saved = savedPresentationOptions {
            NSApp.presentationOptions = saved
            savedPresentationOptions = nil
        }
    }

    @objc private func handleScreenChange() {
        guard viewModel.isActive else { return }
        rebuildWindows()
    }

    @objc private func handleAppResignActive() {
        guard viewModel.isActive else { return }
        Task { @MainActor [weak self] in
            guard let self, self.viewModel.isActive else { return }
            NSApp.presentationOptions = Self.lockedPresentationOptions
            NSApp.activate(ignoringOtherApps: true)
            self.windows.first?.makeKeyAndOrderFront(nil)
            self.windows.dropFirst().forEach { $0.orderFrontRegardless() }
        }
    }

    private func installLocalKeyMonitor() {
        guard localEventMonitor == nil else { return }
        localEventMonitor = NSEvent.addLocalMonitorForEvents(
            matching: [.keyDown, .keyUp, .flagsChanged, .systemDefined]
        ) { _ in
            nil
        }
    }

    private func removeLocalKeyMonitor() {
        if let monitor = localEventMonitor {
            NSEvent.removeMonitor(monitor)
            localEventMonitor = nil
        }
    }

    private func rebuildWindows() {
        windows.forEach { $0.orderOut(nil) }
        windows = NSScreen.screens.map(makeWindow)
        NSApp.activate(ignoringOtherApps: true)
        windows.first?.makeKeyAndOrderFront(nil)
        windows.dropFirst().forEach { $0.orderFrontRegardless() }
    }

    private func makeWindow(for screen: NSScreen) -> NSWindow {
        let window = CleaningOverlayWindow(
            contentRect: screen.frame,
            styleMask: .borderless,
            backing: .buffered,
            defer: false
        )
        window.level = .screenSaver
        window.collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary]
        window.isOpaque = true
        window.backgroundColor = .black
        window.ignoresMouseEvents = false
        window.isReleasedWhenClosed = false
        window.contentViewController = NSHostingController(
            rootView: CleaningModeOverlayView(viewModel: viewModel)
        )
        window.setFrame(screen.frame, display: true)
        return window
    }
}
