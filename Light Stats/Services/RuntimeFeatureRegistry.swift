import Foundation

nonisolated enum RuntimeFeatureHealth: Equatable, Sendable {
    case inactive
    case running
    case suspended
    case degraded(reason: String)

    var statusLabel: String {
        switch self {
        case .inactive: return "inactive"
        case .running: return "running"
        case .suspended: return "suspended"
        case .degraded(let reason): return "degraded:\(reason)"
        }
    }
}

@MainActor
protocol RuntimeFeature: AnyObject {
    var id: String { get }
    var isRunning: Bool { get }
    var health: RuntimeFeatureHealth { get }
    var supportsSuspension: Bool { get }
    func startOrSync()
    func handleAppDidBecomeActive()
    func setSuspended(_ suspended: Bool)
    func handleApplicationActivated(_ pid: pid_t)
    func handleScreenParametersChanged()
    func stop()
}

extension RuntimeFeature {
    var health: RuntimeFeatureHealth {
        isRunning ? .running : .inactive
    }

    var supportsSuspension: Bool { false }

    func handleAppDidBecomeActive() {}
    func setSuspended(_ suspended: Bool) {}
    func handleApplicationActivated(_ pid: pid_t) {}
    func handleScreenParametersChanged() {}
}

@MainActor
final class ClosureRuntimeFeature: RuntimeFeature {
    let id: String
    let supportsSuspension: Bool
    private let runningProvider: () -> Bool
    private let healthProvider: (() -> RuntimeFeatureHealth)?
    private let syncHandler: () -> Void
    private let activateHandler: () -> Void
    private let suspendHandler: (Bool) -> Void
    private let appActivatedHandler: (pid_t) -> Void
    private let screenChangedHandler: () -> Void
    private let stopHandler: () -> Void

    init(
        id: String,
        isRunning: @escaping () -> Bool,
        health: (() -> RuntimeFeatureHealth)? = nil,
        startOrSync: @escaping () -> Void,
        handleAppDidBecomeActive: @escaping () -> Void = {},
        setSuspended: ((Bool) -> Void)? = nil,
        handleApplicationActivated: @escaping (pid_t) -> Void = { _ in },
        handleScreenParametersChanged: @escaping () -> Void = {},
        stop: @escaping () -> Void
    ) {
        self.id = id
        self.supportsSuspension = setSuspended != nil
        self.runningProvider = isRunning
        self.healthProvider = health
        self.syncHandler = startOrSync
        self.activateHandler = handleAppDidBecomeActive
        self.suspendHandler = setSuspended ?? { _ in }
        self.appActivatedHandler = handleApplicationActivated
        self.screenChangedHandler = handleScreenParametersChanged
        self.stopHandler = stop
    }

    var isRunning: Bool { runningProvider() }

    var health: RuntimeFeatureHealth {
        healthProvider?() ?? (isRunning ? .running : .inactive)
    }

    func startOrSync() {
        syncHandler()
    }

    func handleAppDidBecomeActive() {
        activateHandler()
    }

    func setSuspended(_ suspended: Bool) {
        suspendHandler(suspended)
    }

    func handleApplicationActivated(_ pid: pid_t) {
        appActivatedHandler(pid)
    }

    func handleScreenParametersChanged() {
        screenChangedHandler()
    }

    func stop() {
        stopHandler()
    }
}

@MainActor
final class RuntimeFeatureRegistry {

    private static let snapshotLock = NSLock()
    nonisolated(unsafe) private static var latestStatusSnapshot: [String: Bool] = [:]
    nonisolated(unsafe) private static var latestHealthSnapshot: [String: String] = [:]
    private static weak var activeGlobalRegistry: RuntimeFeatureRegistry?

    private var features: [any RuntimeFeature] = []
    private var featuresByID: [String: any RuntimeFeature] = [:]
    private var suspensionReasons: Set<String> = []
    private let publishesGlobalSnapshot: Bool

    init(publishesGlobalSnapshot: Bool = true) {
        self.publishesGlobalSnapshot = publishesGlobalSnapshot
        if publishesGlobalSnapshot {
            Self.activeGlobalRegistry = self
        }
    }

    static func refreshGlobalSnapshot() {
        activeGlobalRegistry?.refreshStatusSnapshot()
    }

    var registeredIDs: [String] {
        features.map(\.id)
    }

    var isSuspended: Bool {
        !suspensionReasons.isEmpty
    }

    func feature(id: String) -> (any RuntimeFeature)? {
        featuresByID[id]
    }

    func register(_ feature: any RuntimeFeature) {
        if let index = features.firstIndex(where: { $0.id == feature.id }) {
            features[index] = feature
        } else {
            features.append(feature)
        }
        featuresByID[feature.id] = feature
        if isSuspended {
            feature.setSuspended(true)
        }
        refreshStatusSnapshot()
    }

    func startAll() {
        for feature in features {
            feature.startOrSync()
            if isSuspended {
                feature.setSuspended(true)
            }
        }
        refreshStatusSnapshot()
    }

    func handleAppDidBecomeActive() {
        for feature in features {
            feature.handleAppDidBecomeActive()
        }
        refreshStatusSnapshot()
    }

    func setSuspended(_ suspended: Bool, reason: String) {
        let wasSuspended = isSuspended
        if suspended {
            suspensionReasons.insert(reason)
        } else {
            suspensionReasons.remove(reason)
        }
        let nowSuspended = isSuspended
        guard nowSuspended != wasSuspended else { return }
        for feature in features {
            feature.setSuspended(nowSuspended)
        }
        refreshStatusSnapshot()
    }

    func handleApplicationActivated(_ pid: pid_t) {
        for feature in features {
            feature.handleApplicationActivated(pid)
        }
    }

    func handleScreenParametersChanged() {
        for feature in features {
            feature.handleScreenParametersChanged()
        }
    }

    func stopAll() {
        let wasSuspended = isSuspended
        suspensionReasons.removeAll()
        for feature in features.reversed() {
            if wasSuspended && feature.supportsSuspension {
                feature.setSuspended(false)
            }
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

    func healthSnapshot() -> [String: RuntimeFeatureHealth] {
        var result: [String: RuntimeFeatureHealth] = [:]
        for feature in features {
            result[feature.id] = (isSuspended && feature.supportsSuspension && feature.isRunning)
                ? .suspended
                : feature.health
        }
        return result
    }

    func healthLabelSnapshot() -> [String: String] {
        healthSnapshot().mapValues(\.statusLabel)
    }

    func refreshStatusSnapshot() {
        guard publishesGlobalSnapshot else { return }
        let status = statusSnapshot()
        let health = healthLabelSnapshot()
        Self.snapshotLock.withLock {
            Self.latestStatusSnapshot = status
            Self.latestHealthSnapshot = health
        }
    }

    nonisolated static func runningStatusSnapshot() -> [String: Bool] {
        snapshotLock.withLock { latestStatusSnapshot }
    }

    nonisolated static func healthStatusSnapshot() -> [String: String] {
        snapshotLock.withLock { latestHealthSnapshot }
    }
}
