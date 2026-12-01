//
//  LabsSettingsSection.swift
//  Light Stats
//
//  Settings surface for toggling staged experimental feature flags in Debug
//  builds and when Beta updates are enabled.
//

import SwiftUI

struct LabsSettingsSection: View {
    @ObservedObject var settings: SettingsManager
    @ObservedObject private var featureFlags = FeatureFlagStore.shared

    private var isDebugBuild: Bool {
        #if DEBUG
        return true
        #else
        return false
        #endif
    }

    private var visibleFlags: [FeatureFlag] {
        FeatureFlag.allCases.filter { flag in
            flag.isVisibleInLabs(isDebugBuild: isDebugBuild, includeBetaUpdates: settings.includeBetaUpdates)
                || featureFlags.hasOverride(flag)
        }
    }

    var body: some View {
        if !visibleFlags.isEmpty {
            SettingsSection("settings.labs.section".localized) {
                SettingsGroup {
                    ForEach(Array(visibleFlags.enumerated()), id: \.element.id) { index, flag in
                        if index > 0 {
                            rowDivider()
                        }
                        SettingsRow(
                            flag.localizedTitle,
                            subtitle: flag.localizedSubtitle
                        ) {
                            HStack(spacing: 8) {
                                Text(flag.stage.localizedBadge)
                                    .font(.system(size: 10, weight: .medium))
                                    .foregroundStyle(.secondary)
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 2)
                                    .background(Color.secondary.opacity(0.12), in: Capsule())
                                SettingsToggle(isOn: featureFlags.binding(for: flag))
                            }
                        }
                    }
                    rowDivider()
                    SettingsRow("settings.labs.resetHint".localized) {
                        Button("settings.labs.reset".localized) {
                            featureFlags.resetAllOverrides()
                        }
                        .controlSize(.small)
                        .disabled(featureFlags.nonDefaultOverrides.isEmpty)
                    }
                }
            }
        }
    }
}

private extension FeatureFlag {
    var localizedTitle: String {
        switch self {
        case .windowThumbnails:
            return "settings.labs.flag.windowThumbnails".localized
        case .commandTabSwitcher:
            return "settings.labs.flag.commandTabSwitcher".localized
        case .dockHoverPreview:
            return "settings.labs.flag.dockHoverPreview".localized
        case .coloredStatusBarNetwork:
            return "settings.labs.flag.coloredStatusBarNetwork".localized
        case .permissionGuideDemo:
            return "settings.labs.flag.permissionGuideDemo".localized
        }
    }

    var localizedSubtitle: String {
        switch self {
        case .windowThumbnails:
            return "settings.labs.flag.windowThumbnails.hint".localized
        case .commandTabSwitcher:
            return "settings.labs.flag.commandTabSwitcher.hint".localized
        case .dockHoverPreview:
            return "settings.labs.flag.dockHoverPreview.hint".localized
        case .coloredStatusBarNetwork:
            return "settings.labs.flag.coloredStatusBarNetwork.hint".localized
        case .permissionGuideDemo:
            return "settings.labs.flag.permissionGuideDemo.hint".localized
        }
    }
}

private extension FeatureFlagStage {
    var localizedBadge: String {
        switch self {
        case .internalDebug:
            return "settings.labs.stage.debug".localized
        case .experimental:
            return "settings.labs.stage.beta".localized
        case .stable:
            return "settings.labs.stage.stable".localized
        }
    }
}
