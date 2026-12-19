//
//  SnapWindowPreviewPolicy.swift
//  Light Stats
//

import Foundation

/// Rollout and preference gate for the window switcher and Dock hover preview surfaces.
nonisolated enum SnapWindowPreviewPolicy {

    enum Surface: String, CaseIterable, Sendable {
        /// The panel that follows the pointer along the Dock.
        case dockPreview
        /// Replacing the system application switcher.
        case commandTab
        /// Opening the window switcher by pausing three fingers on the trackpad and swiping.
        case trackpadSwitcher

        var featureFlag: FeatureFlag {
            switch self {
            case .dockPreview: return .dockHoverPreview
            case .commandTab, .trackpadSwitcher: return .commandTabSwitcher
            }
        }

        func isEnabled(in configuration: SnapConfiguration) -> Bool {
            switch self {
            case .dockPreview: return configuration.isDockPreviewEnabled
            case .commandTab: return configuration.isCommandTabPlusEnabled
            case .trackpadSwitcher: return configuration.isTrackpadSwitcherEnabled
            }
        }
    }

    static func isAvailable(_ surface: Surface) -> Bool {
        FeatureFlagStore.isEnabledSnapshot(surface.featureFlag)
    }

    static var hasAvailableSurface: Bool {
        Surface.allCases.contains(where: isAvailable)
    }

    static func isActive(
        _ surface: Surface,
        configuration: SnapConfiguration,
        windowManagementEnabled: Bool,
        available: Bool? = nil
    ) -> Bool {
        guard available ?? isAvailable(surface), windowManagementEnabled else { return false }
        return surface.isEnabled(in: configuration)
    }

    static func isAnySurfaceActive(
        configuration: SnapConfiguration,
        windowManagementEnabled: Bool
    ) -> Bool {
        Surface.allCases.contains {
            isActive($0, configuration: configuration, windowManagementEnabled: windowManagementEnabled)
        }
    }
}
