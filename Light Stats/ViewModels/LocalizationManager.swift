//
//  LocalizationManager.swift
//  Light Stats
//
//  Created on 2026/01/16.
//

import Foundation
import SwiftUI
import Combine

/// Supported app languages
enum AppLanguage: String, CaseIterable, Identifiable {
    case system = "system"
    case zhHans = "zh-Hans"
    case en = "en"
    case ja = "ja"
    case ko = "ko"

    var id: String { rawValue }

    /// Display name for the language (always in native language)
    nonisolated var displayName: String {
        switch self {
        case .system: return String(localized: "language.system")
        case .zhHans: return "简体中文"
        case .en: return "English"
        case .ja: return "日本語"
        case .ko: return "한국어"
        }
    }

    /// Compact label for the segmented language picker, where the full native
    /// names ("跟随系统" / "简体中文" / "日本語") are too wide to fit on one row.
    nonisolated var shortName: String {
        switch self {
        case .system: return String(localized: "language.system.short")
        case .zhHans: return "简体"
        case .en: return "Eng"
        case .ja: return "日本"
        case .ko: return "한국"
        }
    }

    /// Get the actual locale identifier
    nonisolated var localeIdentifier: String? {
        switch self {
        case .system: return nil
        case .zhHans: return "zh-Hans"
        case .en: return "en"
        case .ja: return "ja"
        case .ko: return "ko"
        }
    }
}

/// Manages app localization and language switching
@MainActor
final class LocalizationManager: ObservableObject {

    // MARK: - Singleton

    static let shared = LocalizationManager()

    // MARK: - Published Properties

    @Published private(set) var currentLocale: Locale
    @Published private(set) var currentLanguage: AppLanguage

    // MARK: - Private Properties

    private let userDefaultsKey = "settings.appLanguage"

    private static let bundleCache = LocalizationBundleCache()

    // MARK: - Init

    private init() {
        // Load saved language preference
        let savedLanguage = UserDefaults.standard.string(forKey: userDefaultsKey) ?? AppLanguage.system.rawValue
        let language = AppLanguage(rawValue: savedLanguage) ?? .system

        self.currentLanguage = language
        self.currentLocale = LocalizationManager.resolveLocale(for: language)
        Self.bundleCache.setLanguage(language)
    }

    // MARK: - Public Methods

    /// Set the app language and persist to UserDefaults.
    func setLanguage(_ language: AppLanguage) {
        applyLanguage(language)
        UserDefaults.standard.set(language.rawValue, forKey: userDefaultsKey)
    }

    /// Synchronizes in-memory locale and bundle cache when SettingsManager already persisted the key.
    func applyLanguage(_ language: AppLanguage) {
        currentLanguage = language
        currentLocale = LocalizationManager.resolveLocale(for: language)
        Self.bundleCache.setLanguage(language)
    }

    /// Get localized string for a key. Thread-safe: reads from cached bundle.
    nonisolated func localizedString(_ key: String) -> String {
        Self.localizedString(key)
    }

    /// Get localized string with format arguments
    nonisolated func localizedString(_ key: String, _ args: CVarArg...) -> String {
        Self.localizedString(key, args)
    }

    /// Get localized string for a key without touching MainActor state.
    nonisolated static func localizedString(_ key: String) -> String {
        guard let bundle = bundleCache.resolvedBundle() else {
            return NSLocalizedString(key, comment: "")
        }
        return bundle.localizedString(forKey: key, value: nil, table: nil)
    }

    /// Get localized string with format arguments without touching MainActor state.
    nonisolated static func localizedString(_ key: String, _ args: CVarArg...) -> String {
        let format = localizedString(key)
        return String(format: format, arguments: args)
    }

    // MARK: - Private Methods

    private static func resolveLocale(for language: AppLanguage) -> Locale {
        switch language {
        case .system:
            return Locale.current
        case .zhHans:
            return Locale(identifier: "zh-Hans")
        case .en:
            return Locale(identifier: "en")
        case .ja:
            return Locale(identifier: "ja")
        case .ko:
            return Locale(identifier: "ko")
        }
    }
}

// MARK: - Thread-safe Bundle Cache

nonisolated private final class LocalizationBundleCache: @unchecked Sendable {
    private let lock = NSLock()
    private var language: AppLanguage?
    private var bundles: [AppLanguage: Bundle] = [:]

    func setLanguage(_ newLanguage: AppLanguage) {
        lock.lock()
        language = newLanguage
        lock.unlock()
    }

    func resolvedBundle() -> Bundle? {
        lock.lock()
        defer { lock.unlock() }
        let current: AppLanguage
        if let cached = language {
            current = cached
        } else {
            let saved = UserDefaults.standard.string(forKey: "settings.appLanguage") ?? AppLanguage.system.rawValue
            let resolved = AppLanguage(rawValue: saved) ?? .system
            language = resolved
            current = resolved
        }
        guard let localeIdentifier = current.localeIdentifier else {
            return nil
        }
        if let bundle = bundles[current] {
            return bundle
        }
        guard let path = Bundle.main.path(forResource: localeIdentifier, ofType: "lproj"),
              let bundle = Bundle(path: path) else {
            return nil
        }
        bundles[current] = bundle
        return bundle
    }
}

// MARK: - SwiftUI Environment Key

private struct LocalizationManagerKey: EnvironmentKey {
    nonisolated static let defaultValue: LocalizationManager = MainActor.assumeIsolated { LocalizationManager.shared }
}

extension EnvironmentValues {
    var localizationManager: LocalizationManager {
        get { self[LocalizationManagerKey.self] }
        set { self[LocalizationManagerKey.self] = newValue }
    }
}

// MARK: - String Extension for Localization

extension String {
    /// Get localized string using LocalizationManager
    nonisolated var localized: String {
        LocalizationManager.localizedString(self)
    }

    /// Get localized string with format arguments
    nonisolated func localized(_ args: CVarArg...) -> String {
        let format = LocalizationManager.localizedString(self)
        return String(format: format, arguments: args)
    }
}

// MARK: - View Extension

extension View {
    /// Apply the current locale from LocalizationManager
    @MainActor
    func withLocalization() -> some View {
        self.environment(\.locale, LocalizationManager.shared.currentLocale)
    }
}
