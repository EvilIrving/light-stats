//
//  FeatureFlag.swift
//  LightStatsCore
//

import Foundation

public enum FeatureFlagStage: String, CaseIterable, Codable, Sendable {
    case internalDebug
    case experimental
    case stable
}

public enum FeatureFlag: String, CaseIterable, Codable, Identifiable, Sendable {
    case windowThumbnails
    case commandTabSwitcher
    case dockHoverPreview
    case coloredStatusBarNetwork
    case permissionGuideDemo

    public var id: String { rawValue }

    public var storageKey: String {
        "featureFlag.\(rawValue)"
    }

    public var stage: FeatureFlagStage {
        switch self {
        case .windowThumbnails, .commandTabSwitcher:
            return .stable
        case .dockHoverPreview, .coloredStatusBarNetwork, .permissionGuideDemo:
            return .experimental
        }
    }

    public var defaultEnabled: Bool {
        switch self {
        case .windowThumbnails, .commandTabSwitcher:
            return true
        case .dockHoverPreview, .coloredStatusBarNetwork, .permissionGuideDemo:
            return false
        }
    }

    public func isVisibleInLabs(isDebugBuild: Bool, includeBetaUpdates: Bool) -> Bool {
        switch stage {
        case .internalDebug:
            return isDebugBuild
        case .experimental:
            return isDebugBuild || includeBetaUpdates
        case .stable:
            return isDebugBuild
        }
    }
}
