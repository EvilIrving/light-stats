import AppKit

@MainActor
enum SettingsWindowOpener {

    static let selectedCategoryDefaultsKey = "settings.selectedCategory"

    private static var swiftUIOpenAction: (() -> Void)?

    static func register(_ action: @escaping () -> Void) {
        swiftUIOpenAction = action
    }

    static func open(category: SettingsCategory? = nil) {
        if let category {
            UserDefaults.standard.set(category.rawValue, forKey: selectedCategoryDefaultsKey)
        }
        (NSApp.delegate as? AppDelegate)?.closePanel()

        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) {
            NSApp.activate(ignoringOtherApps: true)
            if let swiftUIOpenAction {
                swiftUIOpenAction()
            } else if !performMainMenuSettingsAction() {
                NSApp.sendAction(Selector(("showSettingsWindow:")), to: nil, from: nil)
            }

            DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) {
                NSApp.activate(ignoringOtherApps: true)
                if let settingsWindow = NSApp.windows.first(where: isSettingsWindow) {
                    settingsWindow.makeKeyAndOrderFront(nil)
                }
            }
        }
    }

    @discardableResult
    static func performMainMenuSettingsAction(in mainMenu: NSMenu? = NSApp.mainMenu) -> Bool {
        guard let match = settingsMenuItem(in: mainMenu),
              let item = match.menu.item(at: match.index),
              let action = item.action else { return false }
        if NSApp.sendAction(action, to: item.target, from: item) {
            return true
        }
        if let target = item.target as? NSObject, target.responds(to: action) {
            _ = target.perform(action, with: item)
            return true
        }
        return false
    }

    static func settingsMenuItem(in mainMenu: NSMenu? = NSApp.mainMenu) -> (menu: NSMenu, index: Int)? {
        guard let mainMenu else { return nil }
        for topItem in mainMenu.items {
            guard let submenu = topItem.submenu else { continue }
            for (index, item) in submenu.items.enumerated() {
                let modifiers = item.keyEquivalentModifierMask.intersection(.deviceIndependentFlagsMask)
                if item.keyEquivalent == ",", modifiers == .command, item.action != nil {
                    return (submenu, index)
                }
            }
        }
        return nil
    }

    private static func isSettingsWindow(_ window: NSWindow) -> Bool {
        window.isVisible
            && window.level == .normal
            && !(window is NSPanel)
            && window.styleMask.contains(.titled)
            && window.identifier?.rawValue != PanelKeyWindowRole.aboutIdentifier
    }
}
