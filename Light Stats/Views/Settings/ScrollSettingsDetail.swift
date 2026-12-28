//
//  ScrollSettingsDetail.swift
//  Light Stats
//

import AppKit
import SwiftUI

// MARK: - Input Devices

struct ScrollDetail: View {
    @ObservedObject var settings: SettingsManager
    var onRequestActivation: () -> Void = {}

    @State private var hasAccessibility = AccessibilityPermission.isTrusted()

    var body: some View {
        SettingsDetailScaffold("settings.inputDevices".localized) {
            FindMouseSettingsSection(
                settings: settings,
                hasAccessibility: hasAccessibility,
                onRequestActivation: onRequestActivation
            )
            CleanupPanelHotKeySettingsSection(settings: settings)
            DefaultInputSourceSettingsSection(settings: settings)
            SettingsGroup {
                SettingsRow("settings.scrollReverse".localized) {
                    SettingsToggle(isOn: $settings.scrollReverseEnabled)
                }
                rowDivider()
                SettingsRow("settings.scrollReverseHorizontal".localized) {
                    SettingsToggle(isOn: $settings.scrollReverseHorizontalEnabled)
                }
                rowDivider()
                SettingsRow("settings.scrollIncludeTrackpad".localized) {
                    SettingsToggle(isOn: $settings.scrollIncludeTrackpad)
                        .disabled(!hasReversal).opacity(hasReversal ? 1 : 0.45)
                }
                rowDivider()
                SettingsRow("settings.scrollDisableAcceleration".localized) {
                    SettingsToggle(isOn: $settings.scrollDisableAcceleration)
                }
                rowDivider()
                SettingsRow("settings.scrollLines".localized) {
                    Stepper("\(settings.scrollLines)", value: $settings.scrollLines, in: 1...10)
                        .controlSize(.small).focusable(false)
                        .disabled(!settings.scrollDisableAcceleration)
                        .opacity(settings.scrollDisableAcceleration ? 1 : 0.45)
                }
                rowDivider()
                stepRow
            }
            if isScrollActive, !hasAccessibility {
                PermissionNoticeBanner(
                    pane: .accessibility,
                    title: "settings.scrollReverse.permissionTitle".localized,
                    message: "settings.scrollReverse.permissionMessage".localized
                )
            }
        }
        .onAppear { hasAccessibility = AccessibilityPermission.isTrusted() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            hasAccessibility = AccessibilityPermission.isTrusted()
        }
    }

    private var hasReversal: Bool {
        settings.scrollReverseEnabled || settings.scrollReverseHorizontalEnabled
    }

    private var isScrollActive: Bool {
        hasReversal || settings.scrollDisableAcceleration
    }

    /// 步长倍率只在方向反转开启时生效；固定行数不会与该倍率叠乘。
    private var stepRow: some View {
        let active = hasReversal
        return VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("settings.scrollStep".localized)
                    .font(.system(size: 12)).foregroundColor(.secondary)
                Spacer()
                Text(String(format: "%.2f×", settings.scrollStepMultiplier))
                    .font(.system(size: 12, weight: .medium).monospacedDigit())
                    .foregroundColor(.secondary)
            }
            Slider(value: $settings.scrollStepMultiplier, in: 0.25...3.0, step: 0.05)
                .controlSize(.small).focusable(false)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .disabled(!active).opacity(active ? 1 : 0.45)
    }
}
