import AppKit

extension WindowManagementCoordinator {

    func configureWindowSnapPipeline() {
        windowDragMonitorService.onUpdate = { [weak self] state in
            self?.handleWindowDragUpdate(state)
        }
        windowDragMonitorService.onDrop = { [weak self] state in
            self?.handleWindowDrop(state)
        }
        windowDragMonitorService.onCancel = { [weak self] in
            self?.tearDownDragOverlays()
        }
        windowDragMonitorService.onShake = { [weak self] window in
            self?.windowSnappingService.performShake(keeping: window.processID)
        }
    }

    func applyWindowSnapConfiguration(_ configuration: SnapConfiguration) {
        windowSnappingService.update(configuration: configuration)
        windowDragMonitorService.update(configuration: configuration)
        snapIslandController.update(configuration: configuration)
        if settings.windowManagementEnabled {
            windowSnapHotKeyService.start(shortcuts: configuration.shortcuts)
            SystemWindowTilingSetting.reconcile(owner: configuration.edgeOwner)
        } else {
            windowSnapHotKeyService.stop()
        }
        rebuildWindowControlsMenu()

        let shouldRunDragMonitor = settings.windowManagementEnabled && configuration.isDragSnappingActive
        if shouldRunDragMonitor {
            _ = windowDragMonitorService.isRunning || windowDragMonitorService.start()
        } else {
            windowDragMonitorService.stop()
            tearDownDragOverlays()
            windowSnappingService.forgetHiddenApplications()
        }

        dockClickService.update(configuration: configuration)
        let shouldRunDockClick = settings.windowManagementEnabled && configuration.isDockClickCollapseEnabled
        if shouldRunDockClick {
            _ = dockClickService.isRunning || dockClickService.start()
        } else {
            dockClickService.stop()
        }
    }

    func handleWindowDragUpdate(_ state: WindowDragState) {
        let configuration = settings.windowSnap

        guard state.isMoving else {
            tearDownDragOverlays()
            return
        }

        if state.zone.isIslandActive, !snapIslandController.isShowing {
            windowSnapPreview.hide()
            snapIslandController.present(on: state.zone.screen)
            snapIslandController.updatePointer(state.pointer)
            return
        }

        if snapIslandController.isShowing {
            snapIslandController.move(to: state.zone.screen)
            if snapIslandController.updatePointer(state.pointer) {
                showDragPreview(
                    target: snapIslandController.hoveredTarget,
                    state: state,
                    configuration: configuration
                )
                return
            }
            snapIslandController.dismiss()
        }

        showDragPreview(target: state.zone.target, state: state, configuration: configuration)
    }

    private func showDragPreview(target: SnapTarget?, state: WindowDragState, configuration: SnapConfiguration) {
        guard let target, configuration.showsPreview else {
            windowSnapPreview.hide()
            return
        }

        guard let frameAX = windowSnappingService.previewFrame(
            for: target,
            screen: state.zone.screen,
            currentSize: state.windowFrame?.size ?? .zero
        ) else {
            windowSnapPreview.hide()
            return
        }

        windowSnapPreview.show(
            frame: ScreenGeometryProvider.toCocoa(frameAX),
            cameFrom: state.windowFrame.map { ScreenGeometryProvider.toCocoa($0) }
        )
    }

    private func handleWindowDrop(_ state: WindowDragState) {
        defer { tearDownDragOverlays() }
        guard settings.windowManagementEnabled, let window = state.draggedWindow else { return }
        let islandTarget = snapIslandController.commitDrop(at: state.pointer)
        let target = SnapDropPolicy.target(
            islandOwnsDrop: snapIslandController.contains(state.pointer),
            islandTarget: islandTarget,
            edgeTarget: state.zone.target
        )
        guard let target else { return }
        windowSnappingService.perform(
            target,
            on: window.element,
            processID: window.processID,
            screen: state.zone.screen,
            originFrame: state.initialFrame
        )
    }

    func tearDownDragOverlays() {
        if snapIslandController.isShowing {
            snapIslandController.dismiss()
        }
        if windowSnapPreview.isVisible {
            windowSnapPreview.hide()
        }
    }

    func setWindowSnapPipelineSuspended(_ suspended: Bool) {
        windowDragMonitorService.setSuspended(suspended)
        dockClickService.setSuspended(suspended)
    }
}
