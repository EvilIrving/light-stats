//
//  PermissionGuideAction.swift
//  Light Stats
//

import Foundation

/// The concrete user gesture matching what macOS actually renders in the target System Settings pane.
///
/// Keeping gestures explicit prevents telling users to drag onto a list that rejects drops (macOS 27
/// Privacy panes) or showing a drag icon on an extension toggle sheet.
nonisolated enum PermissionGuideAction: String, Sendable, Equatable, CaseIterable {
    /// macOS 14–26 Privacy lists: drag the app icon directly onto the list.
    case dragAppToList
    /// macOS 27 Accessibility (`系统与 App 保护覆盖`): click `ⓘ` on an existing row, or click `+`
    /// and drop the app icon straight into the open file dialog.
    case inspectOrAddApp
    /// macOS 27 Screen Recording: toggle an existing row's switch, or click `+` and drop the app
    /// icon into the open file dialog.
    case toggleOrAddApp
    /// Finder Sync extension management sheet: flip the switch directly.
    case toggleExtension

    /// Whether the card's trailing slot carries the draggable `.app` icon.
    var usesDraggableAppIcon: Bool {
        switch self {
        case .dragAppToList, .inspectOrAddApp, .toggleOrAddApp:
            return true
        case .toggleExtension:
            return false
        }
    }

    /// Localization key of the card's title, parameterised by pane name.
    var titleKey: String {
        self == .toggleExtension ? "permission.guide.extension.title" : "permission.guide.title"
    }

    /// Localization key of the confirmation shown once the grant lands, parameterised by pane name.
    var grantedKey: String {
        self == .toggleExtension ? "permission.guide.extension.granted" : "permission.guide.granted"
    }
}
