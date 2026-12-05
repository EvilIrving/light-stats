import AppKit

extension WindowManagementCoordinator {

    func configureWindowPreviewPipeline() {
        windowPreviewIndex.onRefresh = { [weak self] groups in
            guard let self,
                  SnapWindowPreviewPolicy.isActive(
                      .thumbnails,
                      configuration: self.settings.windowSnap,
                      windowManagementEnabled: self.settings.windowManagementEnabled
                  ),
                  ScreenRecordingPermission.isGranted else { return }
            let recent = ApplicationOrdering.mostRecentlyUsed(groups: groups, recency: ApplicationActivationTracker.shared.order)
            let firstWindows = recent.compactMap { $0.windows.first }
            let remaining = recent.flatMap { Array($0.windows.dropFirst()) }
            let items = Array((firstWindows + remaining).prefix(6))
            Task { await self.windowThumbnailService.prewarm(items, width: 320) }
        }
        dockHoverMonitor.onHover = { [weak self] target in
            self?.presentDockPreview(for: target)
        }
        dockHoverMonitor.onWarm = { [weak self] target in
            guard let self,
                  SnapWindowPreviewPolicy.isActive(
                      .thumbnails,
                      configuration: self.settings.windowSnap,
                      windowManagementEnabled: self.settings.windowManagementEnabled
                  ),
                  ScreenRecordingPermission.isGranted else { return }
            Task { [weak self] in
                guard let self,
                      let group = await self.windowPreviewIndex.loadGroup(for: target.processID) else { return }
                await self.windowThumbnailService.prewarm(group.windows, width: 320)
            }
        }
        dockHoverMonitor.onExit = { [weak self] in
            self?.dockPreviewController.dismiss()
        }
        dockPreviewController.onFrameChanged = { [weak self] frame in
            self?.dockHoverMonitor.previewFrame = frame
            if frame == nil { self?.clearUnusedThumbnails() }
        }
        dockPreviewController.onSelect = { [weak self] item in
            guard let self else { return }
            self.lastExternalApplicationPID = item.processID
            self.dockPreviewController.dismiss()
            AXCommandQueue.shared.async { _ = WindowListService.reveal(item) }
        }

        appSwitcherService.sessionProvider = {
            let groups = WindowPreviewIndex.shared.currentGroups()
            let ordered = ApplicationOrdering.mostRecentlyUsed(
                groups: groups,
                recency: ApplicationActivationTracker.shared.order
            )
            return AppSwitcherSession(groups: ordered)
        }
        appSwitcherService.onSessionChanged = { [weak self] session in
            guard let self else { return }
            self.appSwitcherController.show(session: session, on: self.appSwitcherScreen())
        }
        appSwitcherService.onSessionEnded = { [weak self] window in
            guard let self else { return }
            self.appSwitcherController.dismiss()
            self.clearUnusedThumbnails()
            guard let window else { return }
            self.lastExternalApplicationPID = window.processID
            AXCommandQueue.shared.async { _ = WindowListService.reveal(window) }
        }
        appSwitcherController.onHover = { [weak self] target in
            self?.appSwitcherService.hover(target)
        }
        appSwitcherController.onChoose = { [weak self] target in
            self?.appSwitcherService.choose(target)
        }
        appSwitcherController.onFrameChanged = { [weak self] frame in
            self?.appSwitcherService.setPanelFrame(frame)
        }
    }

    func syncWindowPreviewPipeline(_ configuration: SnapConfiguration) {
        let windowManagement = settings.windowManagementEnabled
        let thumbnails = SnapWindowPreviewPolicy.isActive(
            .thumbnails, configuration: configuration, windowManagementEnabled: windowManagement
        )
        let dockPreview = SnapWindowPreviewPolicy.isActive(
            .dockPreview, configuration: configuration, windowManagementEnabled: windowManagement
        )
        let commandTab = SnapWindowPreviewPolicy.isActive(
            .commandTab, configuration: configuration, windowManagementEnabled: windowManagement
        )

        windowPreviewIndex.update(
            configuration: configuration,
            enabled: dockPreview || commandTab
        )
        dockPreviewController.update(
            configuration: configuration,
            thumbnailService: windowThumbnailService
        )
        appSwitcherController.update(
            thumbnailService: windowThumbnailService,
            configuration: configuration
        )
        appSwitcherService.setMode(configuration.switcherMode)

        if !thumbnails {
            Task { await windowThumbnailService.clearCache() }
        }

        if dockPreview {
            if !dockHoverMonitor.isRunning {
                _ = dockHoverMonitor.start()
            }
        } else {
            dockHoverMonitor.stop()
            dockPreviewController.dismissImmediately()
        }

        if commandTab {
            if !appSwitcherService.isRunning {
                _ = appSwitcherService.start()
            }
        } else {
            appSwitcherService.stop()
            appSwitcherController.dismissImmediately()
        }
    }

    func setWindowPreviewPipelineSuspended(_ suspended: Bool) {
        dockHoverMonitor.setSuspended(suspended)
        appSwitcherService.setSuspended(suspended)
    }

    func refreshWindowThumbnailAuthorization() {
        guard ScreenRecordingPermission.isGranted else { return }
        Task {
            await windowThumbnailService.notePermissionGranted()
        }
    }

    private func clearUnusedThumbnails() {
        guard !dockPreviewController.isPanelVisible, !appSwitcherController.isPanelVisible else { return }
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(4.2))
            guard let self, !self.dockPreviewController.isPanelVisible, !self.appSwitcherController.isPanelVisible else { return }
            await self.windowThumbnailService.purgeExpired()
        }
    }

    private func presentDockPreview(for target: DockHoverTarget) {
        Task { [weak self] in
            guard let self else { return }
            guard let group = await self.windowPreviewIndex.loadGroup(for: target.processID),
                  SnapWindowPreviewPolicy.isActive(
                      .dockPreview,
                      configuration: self.settings.windowSnap,
                      windowManagementEnabled: self.settings.windowManagementEnabled
                  ),
                  self.dockHoverMonitor.isHovering(target.processID) else { return }
            self.dockPreviewController.present(
                group: group,
                anchor: target.itemFrame,
                orientation: DockHoverMonitorService.dockOrientation()
            )
        }
    }

    private func appSwitcherScreen() -> NSScreen? {
        let pointer = NSEvent.mouseLocation
        return NSScreen.screens.first { $0.frame.contains(pointer) } ?? NSScreen.main
    }
}
