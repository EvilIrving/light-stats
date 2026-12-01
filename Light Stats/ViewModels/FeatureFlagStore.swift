//
//  FeatureFlagStore.swift
//  Light Stats
//
//  Central UserDefaults-backed feature-flag override store with a lock-guarded
//  read mirror for nonisolated callers (policies, status bar, diagnostics).
//

import Combine
import Foundation
import os
import SwiftUI

@MainActor
final class FeatureFlagStore: ObservableObject {
    static let shared = FeatureFlagStore()

    @Published private(set) var overrides: [FeatureFlag: Bool]

    private let defaults: UserDefaults
    private let syncsSharedSnapshot: Bool

    private struct SharedSnapshot: Sendable {
        var initialized = false
        var overrides: [String: Bool] = [:]
    }

    nonisolated private static let sharedSnapshot = OSAllocatedUnfairLock(initialState: SharedSnapshot())

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        self.syncsSharedSnapshot = defaults === UserDefaults.standard
        let loaded = Self.readOverrides(from: defaults)
        self.overrides = loaded
        if syncsSharedSnapshot {
            Self.publishSharedOverrides(loaded)
        }
    }

    func isEnabled(_ flag: FeatureFlag) -> Bool {
        overrides[flag] ?? flag.defaultEnabled
    }

    func hasOverride(_ flag: FeatureFlag) -> Bool {
        overrides[flag] != nil
    }

    var nonDefaultOverrides: [FeatureFlag: Bool] {
        overrides
    }

    func setOverride(_ enabled: Bool, for flag: FeatureFlag) {
        if enabled == flag.defaultEnabled {
            overrides.removeValue(forKey: flag)
            defaults.removeObject(forKey: flag.storageKey)
        } else {
            overrides[flag] = enabled
            defaults.set(enabled, forKey: flag.storageKey)
        }
        if syncsSharedSnapshot {
            Self.publishSharedOverrides(overrides)
        }
        DiagnosticLogService.record(
            category: "featureFlag",
            action: "changed",
            fields: [
                "flag": flag.rawValue,
                "enabled": String(enabled),
                "isDefault": String(enabled == flag.defaultEnabled)
            ]
        )
    }

    func resetAllOverrides() {
        guard !overrides.isEmpty else { return }
        for flag in FeatureFlag.allCases {
            defaults.removeObject(forKey: flag.storageKey)
        }
        overrides.removeAll()
        if syncsSharedSnapshot {
            Self.publishSharedOverrides(overrides)
        }
        DiagnosticLogService.record(category: "featureFlag", action: "resetAll")
    }

    func binding(for flag: FeatureFlag) -> Binding<Bool> {
        Binding(
            get: { [weak self] in self?.isEnabled(flag) ?? flag.defaultEnabled },
            set: { [weak self] newValue in self?.setOverride(newValue, for: flag) }
        )
    }

    nonisolated static func isEnabledSnapshot(_ flag: FeatureFlag) -> Bool {
        sharedSnapshot.withLock { state in
            ensureHydrated(&state)
            return state.overrides[flag.rawValue] ?? flag.defaultEnabled
        }
    }

    nonisolated static func nonDefaultOverridesSnapshot() -> [String: Bool] {
        sharedSnapshot.withLock { state in
            ensureHydrated(&state)
            return state.overrides
        }
    }

    nonisolated static func readOverrides(from defaults: UserDefaults) -> [FeatureFlag: Bool] {
        var loaded: [FeatureFlag: Bool] = [:]
        for flag in FeatureFlag.allCases {
            if let value = defaults.object(forKey: flag.storageKey) as? Bool, value != flag.defaultEnabled {
                loaded[flag] = value
            }
        }
        return loaded
    }

    nonisolated private static func ensureHydrated(_ state: inout SharedSnapshot) {
        guard !state.initialized else { return }
        let loaded = readOverrides(from: .standard)
        state.overrides = Dictionary(uniqueKeysWithValues: loaded.map { ($0.key.rawValue, $0.value) })
        state.initialized = true
    }

    private static func publishSharedOverrides(_ overrides: [FeatureFlag: Bool]) {
        let mapped = Dictionary(uniqueKeysWithValues: overrides.map { ($0.key.rawValue, $0.value) })
        sharedSnapshot.withLock { state in
            state.overrides = mapped
            state.initialized = true
        }
    }
}
