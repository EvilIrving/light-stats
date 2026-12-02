//
//  RuntimeFeatureRegistry.swift
//  Light Stats
//

import Foundation

/// Uniform lifecycle contract for optional runtime subsystems (scroll, window management,
/// Finder menu, Find Mouse, input source, Keep Awake, display control, cleanup hotkey).
@MainActor
protocol RuntimeFeature: AnyObject {
    var id: String { get }
    var isRunning: Bool { get }
    func startOrSync()
    func handleAppDidBecomeActive()
    func stop()
}

@MainActor
final class ClosureRuntimeFeature: RuntimeFeature {
    let id: String
    private let runningProvider: () -> Bool
    private let syncHandler: () -> Void
    private let activateHandler: () -> Void
    private let stopHandler: () -> Void

    init(
        id: String,
        isRunning: @escaping () -> Bool,
        startOrSync: @escaping () -> Void,
        handleAppDidBecomeActive: @escaping () -> Void = {},
        stop: @escaping () -> Void
    ) {
        self.id = id
        self.runningProvider = isRunning
        self.syncHandler = startOrSync
        self.activateHandler = handleAppDidBecomeActive
        self.stopHandler = stop
    }

    var isRunning: Bool { runningProvider() }

    func startOrSync() {
        syncHandler()
    }

    func handleAppDidBecomeActive() {
        activateHandler()
    }

    func stop() {
        stopHandler()
    }
}

/// Owns the registered optional runtime features and publishes a thread-safe running-state
/// snapshot for diagnostics and support reports.
@MainActor
final class RuntimeFeatureRegistry {

    private static let snapshotLock = NSLock()
    nonisolated(unsafe) private static var latestStatusSnapshot: [String: Bool] = [:]

    private var features: [any RuntimeFeature] = []
    private var featuresByID: [String: any RuntimeFeature] = [:]
    private let publishesGlobalSnapshot: Bool

    init(publishesGlobalSnapshot: Bool = true) {
        self.publishesGlobalSnapshot = publishesGlobalSnapshot
    }

    var registeredIDs: [String] {
        features.map(\.id)
    }

    func register(_ feature: any RuntimeFeature) {
        if let index = features.firstIndex(where: { $0.id == feature.id }) {
            features[index] = feature
        } else {
            features.append(feature)
        }
        featuresByID[feature.id] = feature
        refreshStatusSnapshot()
    }

    func startAll() {
        for feature in features {
            feature.startOrSync()
        }
        refreshStatusSnapshot()
    }

    func handleAppDidBecomeActive() {
        for feature in features {
            feature.handleAppDidBecomeActive()
        }
        refreshStatusSnapshot()
    }

    func stopAll() {
        for feature in features.reversed() {
            feature.stop()
        }
        refreshStatusSnapshot()
    }

    func statusSnapshot() -> [String: Bool] {
        var result: [String: Bool] = [:]
        for feature in features {
            result[feature.id] = feature.isRunning
        }
        return result
    }

    func refreshStatusSnapshot() {
        guard publishesGlobalSnapshot else { return }
        let snapshot = statusSnapshot()
        Self.snapshotLock.withLock {
            Self.latestStatusSnapshot = snapshot
        }
    }

    nonisolated static func runningStatusSnapshot() -> [String: Bool] {
        snapshotLock.withLock { latestStatusSnapshot }
    }
}
