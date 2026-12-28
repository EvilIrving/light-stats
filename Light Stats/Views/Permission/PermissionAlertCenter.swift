//
//  PermissionAlertCenter.swift
//  Light Stats
//

import AppKit

extension AccessibilityPermission {
    /// Presents the permission prompt for actions triggered outside Settings (such as Cleaning Mode
    /// from the menu bar popover) where no persistent inline banner is visible.
    ///
    /// Settings-backed features use `PermissionNoticeBanner` instead of modal alerts.
    @MainActor
    static func presentSettingsAlert(title: String, message: String, anchor: CGRect? = nil) {
        NSApp.activate(ignoringOtherApps: true)

        let alert = NSAlert()
        alert.alertStyle = .informational
        alert.messageText = title
        alert.informativeText = message
        alert.addButton(withTitle: "cleaning.permission.openSettings".localized)
        alert.addButton(withTitle: "update.action.later".localized)

        guard alert.runModal() == .alertFirstButtonReturn else { return }
        PermissionGuideCenter.shared.present(pane: .accessibility, anchor: anchor)
    }
}
