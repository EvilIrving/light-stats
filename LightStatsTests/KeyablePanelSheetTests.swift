//
//  KeyablePanelSheetTests.swift
//  LightStatsTests
//
//  回归测试：PopoverPanelController 托管的 KeyablePanel 附着 SwiftUI `.alert` / AppKit sheet 时，
//  焦点交接和点击弹窗按钮都不会触发自动关闭；外部关闭面板时会自动结束附着 sheet。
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
        let controller = PopoverPanelController(rootView: EmptyView(), contentSize: NSSize(width: 360, height: 320))
        let panel = controller.panel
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
            controller.close()
            panel.removeChildWindow(child)
            child.orderOut(nil)
            unrelated.orderOut(nil)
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

    func testPopoverControllerDismissGuardsAllowAttachedSheetAndStatusItemClicks() {
        let statusWindow = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 40, height: 22),
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        let controller = PopoverPanelController(
            rootView: EmptyView(),
            contentSize: NSSize(width: 360, height: 320),
            statusItemWindowProvider: { statusWindow }
        )
        let panel = controller.panel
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

        defer {
            controller.close()
            statusWindow.orderOut(nil)
            unrelated.orderOut(nil)
        }

        panel.orderFront(nil)
        XCTAssertTrue(controller.shouldDismissOnResignKey(keyWindow: unrelated))
        XCTAssertTrue(controller.shouldDismissOnLocalMouseDown(in: unrelated))
        XCTAssertFalse(controller.shouldDismissOnLocalMouseDown(in: panel))
        XCTAssertFalse(controller.shouldDismissOnLocalMouseDown(in: statusWindow))

        panel.beginSheet(sheet)
        spinRunLoop(for: 0.05)

        XCTAssertFalse(
            controller.shouldDismissOnResignKey(keyWindow: sheet),
            "面板附着自家弹窗抢走 key 时不应自动隐藏面板"
        )
        XCTAssertFalse(
            controller.shouldDismissOnLocalMouseDown(in: sheet),
            "点击面板附着弹窗上的按钮不应被当成面板外点击"
        )
        XCTAssertTrue(
            controller.shouldDismissOnLocalMouseDown(in: unrelated),
            "点击本进程其它独立窗口仍应关闭面板"
        )
    }

    func testSwiftUIAlertInsidePopoverControllerStaysOpenAndButtonActionFires() {
        let state = AlertProbeState()
        var visibilityEvents: [Bool] = []
        let controller = PopoverPanelController(
            rootView: AlertProbeView(state: state),
            contentSize: NSSize(width: 360, height: 320),
            onVisibilityChanged: { visibilityEvents.append($0) }
        )
        let panel = controller.panel

        defer {
            controller.close()
        }

        panel.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        spinRunLoop(for: 0.05)

        state.isPresented = true
        let alertWindow = waitForAttachedSheet(on: panel, timeout: 2.0)
        XCTAssertNotNil(alertWindow, "SwiftUI .alert 应以 sheet 形式附着在 KeyablePanel 上")
        guard let alertWindow else { return }

        XCTAssertTrue(panel.isVisible, "弹出 SwiftUI .alert 时 resignKey 不得关闭面板")
        XCTAssertTrue(panel.ownsWindow(alertWindow))
        XCTAssertFalse(controller.shouldDismissOnResignKey(keyWindow: alertWindow))
        XCTAssertFalse(controller.shouldDismissOnLocalMouseDown(in: alertWindow))
        XCTAssertEqual(visibilityEvents, [])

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
        XCTAssertTrue(panel.isVisible)
    }

    func testDismissingPopoverControllerEndsLiveSwiftUIAlertCleanly() {
        let state = AlertProbeState()
        var visibilityEvents: [Bool] = []
        let controller = PopoverPanelController(
            rootView: AlertProbeView(state: state),
            contentSize: NSSize(width: 360, height: 320),
            onVisibilityChanged: { visibilityEvents.append($0) }
        )
        let panel = controller.panel

        defer {
            controller.close()
        }

        panel.makeKeyAndOrderFront(nil)
        spinRunLoop(for: 0.05)

        state.isPresented = true
        let alertWindow = waitForAttachedSheet(on: panel, timeout: 2.0)
        XCTAssertNotNil(alertWindow)

        controller.dismiss(reason: .globalMouseDown)
        let deadline = Date().addingTimeInterval(2.0)
        while (panel.hasAttachedSheet || state.isPresented) && Date() < deadline {
            spinRunLoop(for: 0.02)
        }

        XCTAssertFalse(panel.isVisible)
        XCTAssertFalse(panel.hasAttachedSheet)
        XCTAssertFalse(state.isPresented)
        XCTAssertEqual(visibilityEvents, [false])
    }

    // MARK: - Helpers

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
