//
//  PermissionPane.swift
//  Light Stats
//

import Foundation

/// Every System Settings permission or extension pane the floating guide can point at.
///
/// Each case owns its OS-version-aware gesture, deep link, fallback link, polling cadence, and
/// localized service name so adapting to macOS UI changes stays in one value type.
nonisolated enum PermissionPane: String, Sendable, CaseIterable {

    case accessibility
    case screenRecording
    case finderExtension

    var action: PermissionGuideAction {
        action(osMajorVersion: ProcessInfo.processInfo.operatingSystemVersion.majorVersion)
    }

    func action(osMajorVersion: Int) -> PermissionGuideAction {
        switch self {
        case .accessibility:
            // macOS 27 redesigned Accessibility into a SwiftUI per-target pane (`ⓘ` + `+` NSOpenPanel)
            // with no list-level drag destination.
            return osMajorVersion >= 27 ? .inspectOrAddApp : .dragAppToList
        case .screenRecording:
            // macOS 27 Screen Recording lives in the same SwiftUI SecurityPrivacyExtension (`+` NSOpenPanel).
            return osMajorVersion >= 27 ? .toggleOrAddApp : .dragAppToList
        case .finderExtension:
            return .toggleExtension
        }
    }

    /// Primary `x-apple.systempreferences:` deep link.
    ///
    /// - `.accessibility` / `.screenRecording`: stable `?Privacy_...` anchors across releases.
    /// - `.finderExtension`: `LoginItems.appex` routes `com.apple.FinderSync` extensions inside the
    ///   merged File Providers group (`com.apple.fileprovider-nonui`), verified to open the
    ///   `470×465` management sheet directly on macOS 27.3.
    var settingsURLString: String {
        switch self {
        case .accessibility:
            return "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility"
        case .screenRecording:
            return "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture"
        case .finderExtension:
            return "x-apple.systempreferences:com.apple.ExtensionsPreferences?extensionPointIdentifier=com.apple.fileprovider-nonui"
        }
    }

    /// Secondary URL if the primary extension-point link is rejected by LaunchServices.
    var fallbackSettingsURLString: String? {
        switch self {
        case .accessibility, .screenRecording:
            return nil
        case .finderExtension:
            return "x-apple.systempreferences:com.apple.LoginItems-Settings.extension"
        }
    }

    var url: URL? {
        URL(string: settingsURLString)
    }

    var fallbackURL: URL? {
        fallbackSettingsURLString.flatMap(URL.init(string:))
    }

    /// Ordered candidate URLs to try for the running macOS release.
    func preferredSettingsURLs(osMajorVersion: Int = ProcessInfo.processInfo.operatingSystemVersion.majorVersion) -> [URL] {
        switch self {
        case .accessibility, .screenRecording:
            return url.map { [$0] } ?? []
        case .finderExtension:
            if osMajorVersion >= 15 {
                return [url, fallbackURL].compactMap { $0 }
            }
            return [fallbackURL, url].compactMap { $0 }
        }
    }

    /// Fast syscalls (TCC) can poll every 120 ms; `pluginkit` spawns a subprocess so it polls slower.
    var pollInterval: TimeInterval {
        switch self {
        case .accessibility, .screenRecording: return 0.12
        case .finderExtension: return 0.5
        }
    }

    /// Localized toast format string shown if the user exits Settings without granting access.
    var notGrantedToastKey: String {
        notGrantedToastKey(osMajorVersion: ProcessInfo.processInfo.operatingSystemVersion.majorVersion)
    }

    func notGrantedToastKey(osMajorVersion: Int) -> String {
        switch action(osMajorVersion: osMajorVersion) {
        case .dragAppToList:
            return "permission.guide.notGranted"
        case .inspectOrAddApp:
            return "permission.guide.accessibility.macos27.notGranted"
        case .toggleOrAddApp:
            return "permission.guide.screenRecording.macos27.notGranted"
        case .toggleExtension:
            return "permission.guide.extension.notGranted"
        }
    }

    /// Localized name of the privacy service or extension pane matching Apple's title on the
    /// running macOS release.
    var displayNameKey: String {
        displayNameKey(osMajorVersion: ProcessInfo.processInfo.operatingSystemVersion.majorVersion)
    }

    func displayNameKey(osMajorVersion: Int) -> String {
        switch self {
        case .accessibility:
            return osMajorVersion >= 27
                ? "permission.guide.pane.accessibility.macos27"
                : "permission.guide.pane.accessibility"
        case .screenRecording:
            return osMajorVersion >= 15
                ? "permission.guide.pane.screenRecording.macos27"
                : "permission.guide.pane.screenRecording"
        case .finderExtension:
            return "permission.guide.pane.finderExtension"
        }
    }

    static var accessibilityRequiredTitleKey: String {
        accessibilityRequiredTitleKey(
            osMajorVersion: ProcessInfo.processInfo.operatingSystemVersion.majorVersion
        )
    }

    static func accessibilityRequiredTitleKey(osMajorVersion: Int) -> String {
        osMajorVersion >= 27
            ? "settings.snap.permission.title.macos27"
            : "settings.snap.permission.title"
    }

    /// The System Settings bundle identifier — the reliable way to recognise the app.
    static let settingsBundleIdentifier = "com.apple.systempreferences"

    /// Fallback owner names for the moment before LaunchServices reports the process.
    static let settingsOwnerNames: Set<String> = ["System Settings", "System Preferences"]

    static func isSettingsOwner(_ ownerName: String) -> Bool {
        settingsOwnerNames.contains(ownerName)
    }
}
