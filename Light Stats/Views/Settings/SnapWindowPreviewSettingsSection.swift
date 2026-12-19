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
    @State private var guideAnchor: CGRect = .zero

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
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: "rectangle.dashed.badge.record")
                .foregroundStyle(themeWarn)
            VStack(alignment: .leading, spacing: 2) {
                Text("settings.snap.screenRecording.needed".localized)
                    .font(.system(size: 12, weight: .medium))
                Text(message)
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 8)
            if authorization == .requiresRestart {
                Button("settings.snap.screenRecording.relaunch".localized) {
                    ApplicationRelaunch.relaunch { _ in }
                }
                .controlSize(.small)
            }
            Button("cleaning.permission.openSettings".localized) {
                PermissionGuideCenter.shared.present(
                    pane: .screenRecording,
                    anchor: guideAnchor.isEmpty ? nil : guideAnchor
                )
            }
            .controlSize(.small)
            .permissionGuideAnchor { guideAnchor = $0 }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(themeWarn.opacity(0.12))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .stroke(themeWarn.opacity(0.28))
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

    private var themeWarn: Color { Color.orange }

    private func refreshAuthorization() {
        authorization = ScreenRecordingAuthorization.resolve(
            isGranted: ScreenRecordingPermission.isGranted,
            hasRequestedThisSession: ScreenRecordingPermission.hasBeenRequested
        )
    }
}
