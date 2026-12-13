import Combine
import Foundation
import SwiftUI

@MainActor
final class ScrollDirectionFeature: RuntimeFeature {
    let id = "scrollDirection"

    private let settings: SettingsManager
    private let service: ScrollReversing
    private var cancellables = Set<AnyCancellable>()
    private var isObserving = false

    init(settings: SettingsManager = .shared, service: ScrollReversing = ScrollDirectionService()) {
        self.settings = settings
        self.service = service
    }

    var isRunning: Bool { service.isRunning }
    var supportsSuspension: Bool { true }

    var health: RuntimeFeatureHealth {
        let config = currentConfig()
        guard config.isActive else { return .inactive }
        if service.isRunning { return .running }
        return service.checkPermission(promptIfNeeded: false)
            ? .degraded(reason: "tapStartFailed")
            : .degraded(reason: "accessibilityMissing")
    }

    func startOrSync() {
        observePreferencesIfNeeded()
        sync()
    }

    func handleAppDidBecomeActive() {
        let config = currentConfig()
        guard config.isActive, !service.isRunning else { return }
        service.updateConfig(config)
        _ = service.start()
    }

    func setSuspended(_ suspended: Bool) {
        service.setSuspended(suspended)
    }

    func stop() {
        cancellables.removeAll()
        isObserving = false
        service.stop()
    }

    private func currentConfig() -> ScrollConfig {
        ScrollConfig(
            reverseVertical: settings.scrollReverseEnabled,
            reverseHorizontal: settings.scrollReverseHorizontalEnabled,
            stepMultiplier: settings.scrollStepMultiplier,
            disableAcceleration: settings.scrollDisableAcceleration,
            scrollLines: settings.scrollLines,
            includeTrackpad: settings.scrollIncludeTrackpad
        )
    }

    private func sync() {
        let config = currentConfig()
        service.updateConfig(config)
        guard config.isActive else {
            service.stop()
            return
        }
        guard !service.isRunning else { return }
        if service.start() { return }
        guard service.checkPermission(promptIfNeeded: false) else {
            AccessibilityPermission.presentSettingsAlert(
                title: "settings.scrollReverse.permissionTitle".localized,
                message: "settings.scrollReverse.permissionMessage".localized
            )
            return
        }
    }

    private func observePreferencesIfNeeded() {
        guard !isObserving else { return }
        isObserving = true
        Publishers.MergeMany([
            settings.$scrollReverseEnabled.dropFirst().map { _ in () }.eraseToAnyPublisher(),
            settings.$scrollReverseHorizontalEnabled.dropFirst().map { _ in () }.eraseToAnyPublisher(),
            settings.$scrollStepMultiplier.dropFirst().map { _ in () }.eraseToAnyPublisher(),
            settings.$scrollDisableAcceleration.dropFirst().map { _ in () }.eraseToAnyPublisher(),
            settings.$scrollLines.dropFirst().map { _ in () }.eraseToAnyPublisher(),
            settings.$scrollIncludeTrackpad.dropFirst().map { _ in () }.eraseToAnyPublisher()
        ])
        .receive(on: DispatchQueue.main)
        .sink { [weak self] in self?.sync() }
        .store(in: &cancellables)
    }
}

@MainActor
final class FindMouseFeature: RuntimeFeature {
    let id = "findMouse"

    private let settings: SettingsManager
    private let coordinator: FindMouseCoordinator

    init(settings: SettingsManager = .shared) {
        self.settings = settings
        let service = FindMouseService(presentationPointer: PresentationPointerService())
        self.coordinator = FindMouseCoordinator(settings: settings, service: service)
    }

    var isRunning: Bool { settings.findMouseEnabled }
    var supportsSuspension: Bool { true }

    func startOrSync() {
        coordinator.start()
    }

    func handleAppDidBecomeActive() {
        coordinator.retryIfNeeded()
    }

    func setSuspended(_ suspended: Bool) {
        coordinator.setSuspended(suspended)
    }

    func stop() {
        coordinator.stop()
    }
}

@MainActor
final class DefaultInputSourceFeature: RuntimeFeature {
    let id = "defaultInputSource"

    private let settings: SettingsManager
    private let coordinator: DefaultInputSourceCoordinator

    init(
        settings: SettingsManager = .shared,
        coordinator: DefaultInputSourceCoordinator = .shared
    ) {
        self.settings = settings
        self.coordinator = coordinator
    }

    var isRunning: Bool { settings.defaultInputSourceEnabled }

    func startOrSync() {
        coordinator.start()
    }

    func stop() {
        coordinator.stop()
    }
}

@MainActor
final class CleanupHotKeyFeature: RuntimeFeature {
    let id = "cleanupPanelHotKey"

    private let settings: SettingsManager
    private let service: PanelHotKeyControlling
    private var cancellables = Set<AnyCancellable>()
    private var isObserving = false

    init(
        settings: SettingsManager = .shared,
        service: PanelHotKeyControlling = PanelHotKeyService(),
        onPressed: @escaping () -> Void
    ) {
        self.settings = settings
        self.service = service
        service.onPressed = onPressed
    }

    var isRunning: Bool { service.isRunning }
    var supportsSuspension: Bool { true }

    var health: RuntimeFeatureHealth {
        guard settings.cleanupPanelHotKeyEnabled else { return .inactive }
        return service.isRunning ? .running : .degraded(reason: "hotkeyRegisterFailed")
    }

    func startOrSync() {
        observePreferencesIfNeeded()
        sync(announceFailure: false)
    }

    func handleAppDidBecomeActive() {
        guard settings.cleanupPanelHotKeyEnabled, !service.isRunning else { return }
        sync(announceFailure: false)
    }

    func setSuspended(_ suspended: Bool) {
        service.setSuspended(suspended)
    }

    func stop() {
        cancellables.removeAll()
        isObserving = false
        service.stop()
    }

    private func sync(announceFailure: Bool) {
        guard settings.cleanupPanelHotKeyEnabled else {
            service.stop()
            return
        }
        if service.start(hotKey: settings.cleanupPanelHotKey) { return }
        guard announceFailure else { return }
        ToastCenter.shared.show(
            message: "settings.cleanupHotKey.registerFailed".localized,
            systemImage: "exclamationmark.triangle.fill",
            tint: .orange,
            duration: 3
        )
    }

    private func observePreferencesIfNeeded() {
        guard !isObserving else { return }
        isObserving = true
        Publishers.Merge(
            settings.$cleanupPanelHotKeyEnabled.dropFirst().map { _ in () }.eraseToAnyPublisher(),
            settings.$cleanupPanelHotKey.dropFirst().map { _ in () }.eraseToAnyPublisher()
        )
        .receive(on: DispatchQueue.main)
        .sink { [weak self] in self?.sync(announceFailure: true) }
        .store(in: &cancellables)
    }
}

@MainActor
final class FinderMenuFeature: RuntimeFeature {
    let id = "finderMenu"

    private let settings: SettingsManager
    private var cancellables = Set<AnyCancellable>()
    private var isObserving = false

    init(settings: SettingsManager = .shared) {
        self.settings = settings
    }

    var isRunning: Bool { settings.finderMenuEnabled }

    func startOrSync() {
        observePreferencesIfNeeded()
        sync()
    }

    func handleAppDidBecomeActive() {
        guard settings.finderMenuEnabled else { return }
        sync()
        FinderMenuConfigStore.shared.refreshExtensionStatus()
    }

    func stop() {
        cancellables.removeAll()
        isObserving = false
        FinderMenuHostService.shared.stop()
    }

    private func sync() {
        FinderMenuShared.setEnabled(settings.finderMenuEnabled)
        if settings.finderMenuEnabled {
            FinderMenuHostService.shared.publishLabels()
            FinderMenuHostService.shared.start()
        } else {
            FinderMenuHostService.shared.stop()
        }
    }

    private func observePreferencesIfNeeded() {
        guard !isObserving else { return }
        isObserving = true

        settings.$finderMenuEnabled
            .dropFirst()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.sync() }
            .store(in: &cancellables)

        settings.$appLanguage
            .dropFirst()
            .receive(on: DispatchQueue.main)
            .sink { _ in FinderMenuHostService.shared.publishLabels() }
            .store(in: &cancellables)
    }
}

@MainActor
final class KeepAwakeFeature: RuntimeFeature {
    let id = "keepAwake"

    private let settings: SettingsManager
    private var cancellables = Set<AnyCancellable>()
    private var isObserving = false

    init(settings: SettingsManager = .shared) {
        self.settings = settings
    }

    var isRunning: Bool { KeepAwakeService.shared.isRunning }

    func startOrSync() {
        observePreferencesIfNeeded()
        sync()
    }

    func stop() {
        cancellables.removeAll()
        isObserving = false
        KeepAwakeService.shared.stop()
    }

    private func sync() {
        KeepAwakeService.shared.usesClamshellDisplay =
            settings.keepAwakeEnabled && settings.keepAwakeVirtualDisplayEnabled
        if settings.keepAwakeEnabled {
            KeepAwakeService.shared.start()
        } else {
            KeepAwakeService.shared.stop()
        }
    }

    private func observePreferencesIfNeeded() {
        guard !isObserving else { return }
        isObserving = true
        Publishers.Merge(
            settings.$keepAwakeEnabled.dropFirst(),
            settings.$keepAwakeVirtualDisplayEnabled.dropFirst()
        )
        .receive(on: DispatchQueue.main)
        .sink { [weak self] _ in self?.sync() }
        .store(in: &cancellables)
    }
}

@MainActor
final class DisplayControlFeature: RuntimeFeature {
    let id = "displayControl"

    private let settings: SettingsManager
    private let manager: DisplayControlManager
    private var cancellables = Set<AnyCancellable>()
    private var isObserving = false

    init(
        settings: SettingsManager = .shared,
        manager: DisplayControlManager = .shared
    ) {
        self.settings = settings
        self.manager = manager
    }

    var isRunning: Bool { settings.displayBrightnessControlEnabled }

    func startOrSync() {
        observePreferencesIfNeeded()
        manager.onHardwareUnavailable = { [weak self] in
            guard let self, self.settings.displayBrightnessControlEnabled else { return }
            self.settings.displayBrightnessControlEnabled = false
        }
        manager.setEnabled(settings.displayBrightnessControlEnabled)
    }

    func handleAppDidBecomeActive() {
        manager.applicationDidBecomeActive()
    }

    func stop() {
        cancellables.removeAll()
        isObserving = false
        manager.stop()
    }

    private func observePreferencesIfNeeded() {
        guard !isObserving else { return }
        isObserving = true
        settings.$displayBrightnessControlEnabled
            .dropFirst()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] enabled in
                self?.manager.setEnabled(enabled)
            }
            .store(in: &cancellables)
    }
}
