//
//  PermissionSettingsOpener.swift
//  Light Stats
//

import AppKit
import FinderSync

/// Opens the System Settings pane or extension management sheet corresponding to a `PermissionPane`.
///
/// Lives in Services so `Models/PermissionPane` stays pure (`Foundation` only) with zero AppKit
/// or FinderSync imports.
@MainActor
enum PermissionSettingsOpener {

    /// Launches the target pane. Returns `false` only when no supported URL or system UI opened.
    static func open(
        _ pane: PermissionPane,
        osMajorVersion: Int = ProcessInfo.processInfo.operatingSystemVersion.majorVersion
    ) -> Bool {
        switch pane {
        case .accessibility, .screenRecording:
            return openFirstSupportedURL(pane.preferredSettingsURLs(osMajorVersion: osMajorVersion))
        case .finderExtension:
            // macOS 15+ folded `com.apple.FinderSync` into File Providers (`com.apple.fileprovider-nonui`).
            // On macOS 27.3 both `FIFinderSyncController.showExtensionManagementInterface()` and the
            // `fileprovider-nonui` URL open the secondary sheet directly; the FinderSync API is the
            // official cross-version path across macOS 14–27.
            FIFinderSyncController.showExtensionManagementInterface()
            return true
        }
    }

    private static func openFirstSupportedURL(_ urls: [URL]) -> Bool {
        for url in urls where NSWorkspace.shared.open(url) {
            return true
        }
        return false
    }
}
