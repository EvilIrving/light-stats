//
//  PopoverSettingsSlice.swift
//  Light Stats
//

import Foundation
import Observation

/// Domain-scoped observable projection for Popover and Overview views.
/// Isolates the popover from unrelated SettingsManager mutations (window snap, scroll, Finder, updates).
@MainActor
@Observable
final class PopoverSettingsSlice {
    var appTheme: AppTheme
    var themeAppearance: ThemeAppearanceConfiguration
    var keepAwakeEnabled: Bool
    var useColorIndicator: Bool
    var displayBrightnessControlEnabled: Bool
    var temperatureUnit: SettingsManager.TemperatureUnit
    var enabledAIProviders: Set<AIProvider>
    var exitNodeDetectionEnabled: Bool

    init(
        appTheme: AppTheme,
        themeAppearance: ThemeAppearanceConfiguration,
        keepAwakeEnabled: Bool,
        useColorIndicator: Bool,
        displayBrightnessControlEnabled: Bool,
        temperatureUnit: SettingsManager.TemperatureUnit,
        enabledAIProviders: Set<AIProvider>,
        exitNodeDetectionEnabled: Bool
    ) {
        self.appTheme = appTheme
        self.themeAppearance = themeAppearance
        self.keepAwakeEnabled = keepAwakeEnabled
        self.useColorIndicator = useColorIndicator
        self.displayBrightnessControlEnabled = displayBrightnessControlEnabled
        self.temperatureUnit = temperatureUnit
        self.enabledAIProviders = enabledAIProviders
        self.exitNodeDetectionEnabled = exitNodeDetectionEnabled
    }
}
