//
//  SettingsWindowController.swift
//  Light Stats
//
//  Owns the Settings NSWindow on demand and destroys its SwiftUI hosting tree
//  and preview caches when closed so Settings never lingers in memory.
//

import AppKit
import Darwin
import SwiftUI

@MainActor
final class SettingsWindowController: NSObject, NSWindowDelegate {

    static let shared = SettingsWindowController()
    static let windowIdentifier = "LightStatsSettings"

    private static let contentSize = NSSize(width: 980, height: 640)
    private static let originDefaultsKey = "settings.windowOrigin"

    private var window: NSWindow?

    override private init() {
        super.init()
    }

    var isWindowLoaded: Bool {
        window != nil
    }

    func installMenuHook(in mainMenu: NSMenu? = NSApp.mainMenu) {
        guard let match = SettingsWindowOpener.settingsMenuItem(in: mainMenu),
              let item = match.menu.item(at: match.index) else {
            return
        }
        item.target = self
        item.action = #selector(handleMenuOpen(_:))
    }

    @objc func handleMenuOpen(_ sender: Any?) {
        show(category: nil)
    }

    func show(category: SettingsCategory? = nil) {
        if let category {
            UserDefaults.standard.set(
                category.rawValue,
                forKey: SettingsWindowOpener.selectedCategoryDefaultsKey
            )
        }
        (NSApp.delegate as? AppDelegate)?.closePanel()

        if let existing = window {
            existing.title = "popover.action.settings".localized
            if existing.isMiniaturized {
                existing.deminiaturize(nil)
            }
            NSApp.activate(ignoringOtherApps: true)
            existing.makeKeyAndOrderFront(nil)
            return
        }

        let created = NSWindow(
            contentRect: NSRect(origin: .zero, size: Self.contentSize),
            styleMask: [.titled, .closable, .miniaturizable],
            backing: .buffered,
            defer: false
        )
        created.title = "popover.action.settings".localized
        created.isReleasedWhenClosed = false
        created.identifier = NSUserInterfaceItemIdentifier(Self.windowIdentifier)
        created.delegate = self

        let hosting = NSHostingController(rootView: SettingsView())
        hosting.sizingOptions = []
        created.contentViewController = hosting
        created.setContentSize(Self.contentSize)
        restoreOriginOrCenter(created)

        window = created
        NSApp.activate(ignoringOtherApps: true)
        created.makeKeyAndOrderFront(nil)
    }

    func windowDidMove(_ notification: Notification) {
        guard let moved = notification.object as? NSWindow, moved === window else { return }
        saveOrigin(of: moved)
    }

    func windowWillClose(_ notification: Notification) {
        guard let closing = notification.object as? NSWindow, closing === window else { return }
        saveOrigin(of: closing)
        closing.delegate = nil
        closing.contentViewController = nil
        window = nil

        StatusBarRunnerCatalog.shared.clearThumbnailCache()
        PresentationCursorAtlas.clearPreviewCache()
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(200))
            guard self?.window == nil else { return }
            let popoverVisible = (NSApp.delegate as? AppDelegate)?.popoverController?.isVisible == true
            if !popoverVisible {
                OpticalAssetStore.purge()
                SVGIconLoader.shared.purge()
            }
            WindowSnapIconProvider.purge()
            _ = malloc_zone_pressure_relief(nil, 0)
        }
    }

    private func saveOrigin(of targetWindow: NSWindow) {
        UserDefaults.standard.set(
            NSStringFromPoint(targetWindow.frame.origin),
            forKey: Self.originDefaultsKey
        )
    }

    private func restoreOriginOrCenter(_ targetWindow: NSWindow) {
        if let rawOrigin = UserDefaults.standard.string(forKey: Self.originDefaultsKey) {
            let origin = NSPointFromString(rawOrigin)
            let candidateFrame = NSRect(origin: origin, size: targetWindow.frame.size)
            let intersectsScreen = NSScreen.screens.contains { screen in
                screen.visibleFrame.intersects(candidateFrame)
            }
            if intersectsScreen {
                targetWindow.setFrameOrigin(origin)
                return
            }
        }
        targetWindow.center()
    }
}
