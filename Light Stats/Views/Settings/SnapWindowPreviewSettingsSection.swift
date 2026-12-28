//
//  SnapWindowPreviewSettingsSection.swift
//  Light Stats
//

import AppKit
import SwiftUI

/// Settings controls for the 3-finger trackpad hold-and-swipe window switcher, Dock hover preview,
/// and ⌘Tab replacement.
struct SnapWindowPreviewSettingsSection: View {

    @ObservedObject var settings: SettingsManager
    @ObservedObject private var featureFlags = FeatureFlagStore.shared

    @State private var authorization: ScreenRecordingAuthorization = .denied

    private var showsDockPreview: Bool {
        featureFlags.isEnabled(.dockHoverPreview)
    }

    private var showsSwitcher: Bool {
        featureFlags.isEnabled(.commandTabSwitcher)
    }

    private var isAnyPreviewEnabled: Bool {
        (showsDockPreview && settings.windowSnap.isDockPreviewEnabled)
            || (showsSwitcher && (settings.windowSnap.isTrackpadSwitcherEnabled || settings.windowSnap.isCommandTabPlusEnabled))
    }

    var body: some View {
        if showsDockPreview || showsSwitcher {
            previews
        }
    }

    private var previews: some View {
        SettingsSection("settings.snap.previews".localized) {
            VStack(alignment: .leading, spacing: 10) {
                SettingsGroup {
                    if showsDockPreview {
                        SettingsRow(
                            "settings.snap.dockPreview".localized,
                            subtitle: "settings.snap.dockPreview.hint".localized
                        ) {
                            SettingsToggle(isOn: $settings.windowSnap.isDockPreviewEnabled)
                        }
                    }
                    if showsSwitcher {
                        if showsDockPreview {
                            rowDivider()
                        }
                        SettingsRow(
                            "settings.snap.trackpadSwitcher".localized,
                            subtitle: "settings.snap.trackpadSwitcher.hint".localized
                        ) {
                            SettingsToggle(isOn: $settings.windowSnap.isTrackpadSwitcherEnabled)
                        }
                        rowDivider()
                        SettingsRow(
                            "settings.snap.commandTab".localized,
                            subtitle: "settings.snap.commandTab.hint".localized
                        ) {
                            SettingsToggle(isOn: $settings.windowSnap.isCommandTabPlusEnabled)
                        }
                    }
                }

                if isAnyPreviewEnabled, authorization != .authorized {
                    screenRecordingNotice
                }

                if showsSwitcher, settings.windowSnap.isCommandTabPlusEnabled {
                    Text("settings.snap.commandTab.warning".localized)
                        .font(.system(size: 10))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        }
        .onAppear(perform: refreshAuthorization)
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            refreshAuthorization()
        }
    }

    // MARK: - Screen Recording permission notice

    private var screenRecordingNotice: some View {
        PermissionNoticeBanner(
            pane: .screenRecording,
            title: "settings.snap.screenRecording.needed".localized,
            message: message,
            systemImage: "rectangle.dashed.badge.record",
            secondaryActionTitle: authorization == .requiresRestart
                ? "settings.snap.screenRecording.relaunch".localized
                : nil,
            onSecondaryAction: authorization == .requiresRestart
                ? { ApplicationRelaunch.relaunch { _ in } }
                : nil
        )
    }

    private var message: String {
        switch authorization {
        case .requiresRestart:
            return "settings.snap.screenRecording.requiresRestart".localized
        case .authorized, .denied:
            return "settings.snap.screenRecording.denied".localized
        }
    }

    private func refreshAuthorization() {
        authorization = ScreenRecordingAuthorization.resolve(
            isGranted: ScreenRecordingPermission.isGranted,
            hasRequestedThisSession: ScreenRecordingPermission.hasBeenRequested
        )
    }
}
