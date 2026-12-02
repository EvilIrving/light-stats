//
//  AppDelegate+RuntimeFeatures.swift
//  Light Stats
//
//  Registers optional runtime features into `featureRegistry` so launch,
//  activation retry, shutdown, and diagnostics follow one uniform lifecycle.
//

import Foundation

extension AppDelegate {
    func registerRuntimeFeatures() {
        registerInputAndWindowFeatures()
        registerSystemUtilityFeatures()
    }

    private func registerInputAndWindowFeatures() {
        featureRegistry.register(ClosureRuntimeFeature(
            id: "scrollDirection",
            isRunning: { [weak self] in self?.scrollService.isRunning ?? false },
            startOrSync: { [weak self] in self?.syncScrollService() },
            handleAppDidBecomeActive: { [weak self] in
                guard let self, self.currentScrollConfig().isActive, !self.scrollService.isRunning else { return }
                self.scrollService.updateConfig(self.currentScrollConfig())
                _ = self.scrollService.start()
            },
            stop: { [weak self] in self?.scrollService.stop() }
        ))
        featureRegistry.register(ClosureRuntimeFeature(
            id: "windowManagement",
            isRunning: { [weak self] in
                guard let self else { return false }
                return self.windowSnapHotKeyService.isRunning
                    || self.titlebarGestureService.isRunning
                    || self.windowDragMonitorService.isRunning
                    || self.appSwitcherService.isRunning
            },
            startOrSync: { [weak self] in self?.syncWindowControlServices() },
            handleAppDidBecomeActive: { [weak self] in self?.syncWindowControlServices() },
            stop: { [weak self] in
                guard let self else { return }
                self.windowSnapHotKeyService.stop()
                self.titlebarGestureService.stop()
                self.windowDragMonitorService.stop()
                self.snapIslandController.dismissImmediately()
                self.windowSnapPreview.dismissImmediately()
                self.dockHoverMonitor.stop()
                self.dockPreviewController.dismissImmediately()
                self.appSwitcherService.stop()
                self.appSwitcherController.dismissImmediately()
            }
        ))
        featureRegistry.register(ClosureRuntimeFeature(
            id: "findMouse",
            isRunning: { [weak self] in self?.settings.findMouseEnabled ?? false },
            startOrSync: { [weak self] in self?.findMouseCoordinator.start() },
            handleAppDidBecomeActive: { [weak self] in self?.findMouseCoordinator.retryIfNeeded() },
            stop: { [weak self] in self?.findMouseCoordinator.stop() }
        ))
        featureRegistry.register(ClosureRuntimeFeature(
            id: "defaultInputSource",
            isRunning: { [weak self] in self?.settings.defaultInputSourceEnabled ?? false },
            startOrSync: { [weak self] in self?.defaultInputSourceCoordinator.start() },
            stop: { [weak self] in self?.defaultInputSourceCoordinator.stop() }
        ))
    }

    private func registerSystemUtilityFeatures() {
        featureRegistry.register(ClosureRuntimeFeature(
            id: "cleanupPanelHotKey",
            isRunning: { [weak self] in self?.panelHotKeyService.isRunning ?? false },
            startOrSync: { [weak self] in self?.syncPanelHotKeyService() },
            handleAppDidBecomeActive: { [weak self] in self?.syncPanelHotKeyService() },
            stop: { [weak self] in self?.panelHotKeyService.stop() }
        ))
        featureRegistry.register(ClosureRuntimeFeature(
            id: "finderMenu",
            isRunning: { [weak self] in self?.settings.finderMenuEnabled ?? false },
            startOrSync: { [weak self] in self?.syncFinderMenuService() },
            handleAppDidBecomeActive: { [weak self] in
                guard let self, self.settings.finderMenuEnabled else { return }
                self.syncFinderMenuService()
                FinderMenuConfigStore.shared.refreshExtensionStatus()
            },
            stop: { FinderMenuHostService.shared.stop() }
        ))
        featureRegistry.register(ClosureRuntimeFeature(
            id: "keepAwake",
            isRunning: { KeepAwakeService.shared.isRunning },
            startOrSync: { [weak self] in self?.syncKeepAwakeService() },
            stop: { KeepAwakeService.shared.stop() }
        ))
        featureRegistry.register(ClosureRuntimeFeature(
            id: "displayControl",
            isRunning: { [weak self] in self?.settings.displayBrightnessControlEnabled ?? false },
            startOrSync: { [weak self] in
                guard let self else { return }
                self.displayControlManager.onHardwareUnavailable = { [weak self] in
                    guard let self, self.settings.displayBrightnessControlEnabled else { return }
                    self.settings.displayBrightnessControlEnabled = false
                }
                self.displayControlManager.setEnabled(self.settings.displayBrightnessControlEnabled)
            },
            handleAppDidBecomeActive: { [weak self] in self?.displayControlManager.applicationDidBecomeActive() },
            stop: { [weak self] in self?.displayControlManager.stop() }
        ))
    }
}
