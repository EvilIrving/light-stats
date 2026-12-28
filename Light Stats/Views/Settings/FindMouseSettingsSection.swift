//
//  FindMouseSettingsSection.swift
//  Light Stats
//

import SwiftUI

struct FindMouseSettingsSection: View {
    @ObservedObject var settings: SettingsManager
    @ObservedObject private var license = LicenseManager.shared
    var hasAccessibility: Bool
    /// 未激活时点击「激活」跳转到激活分类。
    var onRequestActivation: () -> Void = {}

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            SettingsGroup {
                if license.isFindMouseUnlocked {
                    SettingsRow(
                        "settings.findMouse".localized,
                        subtitle: "settings.findMouse.hint".localized
                    ) {
                        HStack(spacing: 10) {
                            SettingsToggle(isOn: $settings.findMouseEnabled)

                            FindMouseTriggerRecorder(
                                selection: $settings.findMouseTriggerKey,
                                isEnabled: settings.findMouseEnabled
                            )
                        }
                    }
                    rowDivider()
                    SettingsRow("settings.presentationCursor.style".localized) {
                        PresentationCursorStylePicker(selection: $settings.presentationCursorStyle)
                    }
                } else {
                    SettingsRow(
                        "settings.findMouse".localized,
                        subtitle: "settings.findMouse.lockedHint".localized
                    ) {
                        Button("settings.activation.activate".localized, action: onRequestActivation)
                            .controlSize(.regular)
                    }
                }
            }
            if license.isFindMouseUnlocked, settings.findMouseEnabled, !hasAccessibility {
                PermissionNoticeBanner(
                    pane: .accessibility,
                    title: "settings.findMouse.permissionTitle".localized,
                    message: "settings.findMouse.permissionMessage".localized
                )
            }
        }
    }
}
