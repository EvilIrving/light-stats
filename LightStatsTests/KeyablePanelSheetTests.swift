//
//  KeyablePanelSheetTests.swift
//  LightStatsTests
//
//  回归测试：面板附着 SwiftUI `.alert` / AppKit sheet 时，焦点交接和点击弹窗按钮都不能触发自动关闭。
//

import AppKit
import SwiftUI
import XCTest
@testable import Light_Stats

@MainActor
final class KeyablePanelSheetTests: XCTestCase {

    private final class AlertProbeState: ObservableObject {
        @Published var isPresented = false
        var forceQuitTapped = false
    }

    private struct AlertProbeView: View {
        @ObservedObject var state: AlertProbeState

        var body: some View {
            Color.clear
                .frame(width: 320, height: 240)
                .alert("App Not Responding", isPresented: $state.isPresented) {
                    Button("Force Quit", role: .destructive) {
                        state.forceQuitTapped = true
                    }
                    Button("Cancel", role: .cancel) {}
                } message: {
                    Text("Force quit this app?")
                }
        }
    }

    func testOwnsWindowRecognizesAttachedSheetAndChildWindows() {
        let panel = makePanel()
        let sheet = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 220, height: 120),
            styleMask: [.titled],
            backing: .buffered,
            defer: false
        )
        let child = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 120, height: 80),
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        let unrelated = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 200, height: 200),
            styleMask: [.titled],
            backing: .buffered,
            defer: false
        )

        defer {
            panel.endAttachedSheets()
            panel.removeChildWindow(child)
            child.orderOut(nil)
            unrelated.orderOut(nil)
            panel.orderOut(nil)
        }

        panel.orderFront(nil)
        panel.addChildWindow(child, ordered: .above)
        panel.beginSheet(sheet)
        spinRunLoop(for: 0.05)

        XCTAssertTrue(panel.hasAttachedSheet)
        XCTAssertTrue(panel.ownsWindow(panel))
        XCTAssertTrue(panel.ownsWindow(sheet))
        XCTAssertTrue(panel.ownsWindow(child))
        XCTAssertFalse(panel.ownsWindow(unrelated))
        XCTAssertFalse(panel.ownsWindow(nil))

        panel.endAttachedSheets()
        spinRunLoop(for: 0.15)
        XCTAssertFalse(panel.hasAttachedSheet)
    }

    func testAppDelegateDismissGuardsAllowAttachedSheetFocusAndClicks() {
        let delegate = AppDelegate()
        let panel = makePanel()
        let sheet = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 220, height: 120),
            styleMask: [.titled],
            backing: .buffered,
            defer: false
        )
        let unrelated = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 220, height: 120),
            styleMask: [.titled],
            backing: .buffered,
            defer: false
        )
        delegate.panel = panel

        defer {
            panel.endAttachedSheets()
            unrelated.orderOut(nil)
            panel.orderOut(nil)
            delegate.panel = nil
        }

        panel.orderFront(nil)
        XCTAssertTrue(delegate.shouldDismissPanelOnResignKey(keyWindow: unrelated))
        XCTAssertTrue(delegate.shouldDismissPanelOnLocalMouseDown(in: unrelated))
        XCTAssertFalse(delegate.shouldDismissPanelOnLocalMouseDown(in: panel))

        panel.beginSheet(sheet)
        spinRunLoop(for: 0.05)

        XCTAssertFalse(
            delegate.shouldDismissPanelOnResignKey(keyWindow: sheet),
            "面板附着自家弹窗抢走 key 时不应自动隐藏面板"
        )
        XCTAssertFalse(
            delegate.shouldDismissPanelOnLocalMouseDown(in: sheet),
            "点击面板附着弹窗上的按钮不应被当成面板外点击"
        )
        XCTAssertTrue(
            delegate.shouldDismissPanelOnLocalMouseDown(in: unrelated),
            "点击本进程其它独立窗口仍应关闭面板"
        )
    }

    func testSwiftUIAlertOnKeyablePanelStaysOwnedAndButtonActionFires() {
        let delegate = AppDelegate()
        let panel = makePanel()
        let state = AlertProbeState()
        panel.contentView = HitRetainingHostingView(rootView: AlertProbeView(state: state))
        delegate.panel = panel

        var resignedDismissAttempted = false
        panel.onResignKey = {
            if delegate.shouldDismissPanelOnResignKey() {
                resignedDismissAttempted = true
            }
        }

        defer {
            panel.endAttachedSheets()
            panel.orderOut(nil)
            delegate.panel = nil
        }

        panel.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        spinRunLoop(for: 0.05)

        state.isPresented = true
        let alertWindow = waitForAttachedSheet(on: panel, timeout: 2.0)
        XCTAssertNotNil(alertWindow, "SwiftUI .alert 应以 sheet 形式附着在 KeyablePanel 上")
        guard let alertWindow else { return }

        XCTAssertFalse(resignedDismissAttempted, "弹出 SwiftUI .alert 时 resignKey 不得关闭面板")
        XCTAssertTrue(panel.ownsWindow(alertWindow))
        XCTAssertFalse(delegate.shouldDismissPanelOnResignKey(keyWindow: alertWindow))
        XCTAssertFalse(delegate.shouldDismissPanelOnLocalMouseDown(in: alertWindow))

        guard let forceQuitButton = findButton(titled: "Force Quit", in: alertWindow.contentView) else {
            XCTFail("未在 SwiftUI alert sheet 中找到 Force Quit 按钮")
            return
        }
        forceQuitButton.performClick(nil)

        let deadline = Date().addingTimeInterval(2.0)
        while !state.forceQuitTapped && Date() < deadline {
            spinRunLoop(for: 0.02)
        }

        XCTAssertTrue(state.forceQuitTapped, "点击强制退出按钮必须触发 SwiftUI 回调")
        XCTAssertFalse(state.isPresented)
    }

    func testEndAttachedSheetsDismissesSwiftUIAlertCleanly() {
        let panel = makePanel()
        let state = AlertProbeState()
        panel.contentView = HitRetainingHostingView(rootView: AlertProbeView(state: state))

        defer {
            panel.endAttachedSheets()
            panel.orderOut(nil)
        }

        panel.makeKeyAndOrderFront(nil)
        spinRunLoop(for: 0.05)

        state.isPresented = true
        let alertWindow = waitForAttachedSheet(on: panel, timeout: 2.0)
        XCTAssertNotNil(alertWindow)

        panel.endAttachedSheets()
        let deadline = Date().addingTimeInterval(2.0)
        while (panel.hasAttachedSheet || state.isPresented) && Date() < deadline {
            spinRunLoop(for: 0.02)
        }

        XCTAssertFalse(panel.hasAttachedSheet)
        XCTAssertFalse(state.isPresented)
    }

    // MARK: - Helpers

    private func makePanel() -> KeyablePanel {
        let panel = KeyablePanel(
            contentRect: NSRect(x: 200, y: 200, width: 360, height: 320),
            styleMask: [.nonactivatingPanel, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        panel.isFloatingPanel = true
        panel.level = .statusBar
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        return panel
    }

    private func waitForAttachedSheet(on panel: KeyablePanel, timeout: TimeInterval) -> NSWindow? {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if let sheet = panel.attachedSheet ?? panel.sheets.first {
                return sheet
            }
            spinRunLoop(for: 0.02)
        }
        return panel.attachedSheet ?? panel.sheets.first
    }

    private func findButton(titled title: String, in view: NSView?) -> NSButton? {
        guard let view else { return nil }
        if let button = view as? NSButton, button.title == title {
            return button
        }
        for subview in view.subviews {
            if let found = findButton(titled: title, in: subview) {
                return found
            }
        }
        return nil
    }

    private func spinRunLoop(for seconds: TimeInterval) {
        RunLoop.main.run(until: Date().addingTimeInterval(seconds))
    }
}
