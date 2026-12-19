//
//  AppRuntimeIdentity.swift
//  Light Stats
//

import Foundation

/// Separates the side-by-side development build (`cain.com.light-stats.dev` / `Light Stats Dev`)
/// from the production release (`cain.com.light-stats` / `Light Stats`) so TCC permissions,
/// `UserDefaults`, `Application Support` state, and OSLog subsystems never collide.
nonisolated enum AppRuntimeIdentity {

    static let productionBundleID = "cain.com.light-stats"
    static let developmentBundleID = "cain.com.light-stats.dev"

    static var bundleIdentifier: String {
        Bundle.main.bundleIdentifier ?? productionBundleID
    }

    static var isDevelopmentChannel: Bool {
        isDevelopment(bundleIdentifier: Bundle.main.bundleIdentifier)
    }

    static var applicationSupportFolderName: String {
        applicationSupportFolderName(forBundleIdentifier: Bundle.main.bundleIdentifier)
    }

    static func isDevelopment(bundleIdentifier: String?) -> Bool {
        guard let bundleIdentifier else { return false }
        return bundleIdentifier == developmentBundleID
            || bundleIdentifier.hasPrefix(developmentBundleID + ".")
    }

    static func applicationSupportFolderName(forBundleIdentifier bundleIdentifier: String?) -> String {
        isDevelopment(bundleIdentifier: bundleIdentifier) ? "Light Stats Dev" : "Light Stats"
    }

    static func applicationSupportDirectory(
        subpath: String,
        fileManager: FileManager = .default,
        bundleIdentifier: String? = Bundle.main.bundleIdentifier
    ) -> URL {
        let base = fileManager.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? fileManager.temporaryDirectory
        let folder = applicationSupportFolderName(forBundleIdentifier: bundleIdentifier)
        return base
            .appendingPathComponent(folder, isDirectory: true)
            .appendingPathComponent(subpath, isDirectory: true)
    }
}
