import AppKit

extension WindowManagementCoordinator {

    private static var switcherThumbnailPixelWidth: CGFloat {
        AppSwitcherGridLayout.preferredTileWidth * 2
    }

    func configureWindowPreviewPipeline() {
        focusedWindowObserver.onWindowFocusOrStructureChanged = { [weak self] _ in
            self?.windowPreviewIndex.invalidate()
        }
        windowPreviewIndex.onRefresh = { [weak self] groups in
            let activeIDs = Set(groups.flatMap(\.windows).compactMap(\.windowID))
            ApplicationActivationTracker.shared.pruneWindows(keeping: activeIDs)
            guard let self,
                  SnapWindowPreviewPolicy.isAnySurfaceActive(
                      configuration: self.settings.windowSnap,
                      windowManagementEnabled: self.settings.windowManagementEnabled
                  ),
                  ScreenRecordingPermission.isGranted else { return }
            let ordered = ApplicationOrdering.orderedWindows(
                groups: groups,
                recency: ApplicationActivationTracker.shared.order,
                windowRecency: ApplicationActivationTracker.shared.windowOrder
            )
            let width = Self.switcherThumbnailPixelWidth
            Task { await self.windowThumbnailService.prewarm(ordered, width: width) }
        }
        configureDockPreviewPipeline()
        configureAppSwitcherPipeline()
    }

    private func configureDockPreviewPipeline() {
        dockHoverMonitor.onHover = { [weak self] target in
            self?.presentDockPreview(for: target)
        }
        dockHoverMonitor.onWarm = { [weak self] target in
            guard let self,
                  SnapWindowPreviewPolicy.isActive(
                      .dockPreview,
                      configuration: self.settings.windowSnap,
                      windowManagementEnabled: self.settings.windowManagementEnabled
                  ),
                  ScreenRecordingPermission.isGranted else { return }
            Task { [weak self] in
                guard let self,
                      let group = await self.windowPreviewIndex.loadGroup(for: target.processID) else { return }
                await self.windowThumbnailService.prewarm(
                    group.windows,
                    width: DockPreviewLayout.preferredCardWidth * 2
                )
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
            if let wid = item.windowID {
                ApplicationActivationTracker.shared.recordWindow(wid)
            }
            self.dockPreviewController.dismiss()
            AXCommandQueue.shared.async { _ = WindowListService.reveal(item) }
        }
    }

    private func configureAppSwitcherPipeline() {
        appSwitcherService.sessionProvider = {
            let groups = WindowPreviewIndex.shared.currentGroups()
            return AppSwitcherSession(
                groups: groups,
                recency: ApplicationActivationTracker.shared.order,
                windowRecency: ApplicationActivationTracker.shared.windowOrder
            )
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
            if let wid = window.windowID {
                ApplicationActivationTracker.shared.recordWindow(wid)
            }
            AXCommandQueue.shared.async { _ = WindowListService.reveal(window) }
        }
        appSwitcherService.onTrackpadSessionEndedExternally = { [weak self] in
            self?.trackpadSwitcherService.resetActiveSession()
        }
        appSwitcherController.onHover = { [weak self] windowIndex in
            self?.appSwitcherService.hover(windowIndex)
        }
        appSwitcherController.onChoose = { [weak self] windowIndex in
            self?.appSwitcherService.choose(windowIndex)
        }
        appSwitcherController.onFrameChanged = { [weak self] frame in
            self?.appSwitcherService.setPanelFrame(frame)
        }
        appSwitcherController.onGridColumnsChanged = { [weak self] columns in
            self?.appSwitcherService.setGridColumns(columns)
        }
        appSwitcherController.onMetricsChanged = { [weak self] metrics in
            self?.appSwitcherService.setPanelMetrics(metrics)
        }
        trackpadSwitcherService.onPrepareSession = { [weak self] in
            self?.prepareSwitcherThumbnailsAheadOfHold()
        }
    }

    func syncWindowPreviewPipeline(_ configuration: SnapConfiguration) {
        let windowManagement = settings.windowManagementEnabled
        let dockPreview = SnapWindowPreviewPolicy.isActive(
            .dockPreview, configuration: configuration, windowManagementEnabled: windowManagement
        )
        let commandTab = SnapWindowPreviewPolicy.isActive(
            .commandTab, configuration: configuration, windowManagementEnabled: windowManagement
        )
        let trackpadSwitcher = SnapWindowPreviewPolicy.isActive(
            .trackpadSwitcher, configuration: configuration, windowManagementEnabled: windowManagement
        )
        let anySwitcherActive = commandTab || trackpadSwitcher
        let anyPreviewActive = dockPreview || anySwitcherActive

        windowPreviewIndex.update(
            configuration: configuration,
            enabled: anyPreviewActive
        )
        dockPreviewController.update(
            configuration: configuration,
            thumbnailService: anyPreviewActive ? windowThumbnailService : nil
        )
        appSwitcherController.update(
            thumbnailService: anyPreviewActive ? windowThumbnailService : nil
        )
        appSwitcherService.setCapturesCommandTab(commandTab)

        if !anyPreviewActive {
            Task { await windowThumbnailService.clearCache() }
        }

        if dockPreview {
            if !dockHoverMonitor.isRunning { _ = dockHoverMonitor.start() }
        } else {
            dockHoverMonitor.stop()
            dockPreviewController.dismissImmediately()
        }

        if anySwitcherActive {
            if !appSwitcherService.isRunning { _ = appSwitcherService.start() }
        } else {
            appSwitcherService.stop()
            appSwitcherController.dismissImmediately()
        }

        if trackpadSwitcher {
            if !trackpadSwitcherService.isRunning { _ = trackpadSwitcherService.start() }
        } else {
            trackpadSwitcherService.stop()
        }

        if dockPreview || anySwitcherActive {
            let targetPID = lastExternalApplicationPID ?? NSWorkspace.shared.frontmostApplication?.processIdentifier
            focusedWindowObserver.observeFrontmostApplication(targetPID)
        } else {
            focusedWindowObserver.stop()
        }
    }

    func setWindowPreviewPipelineSuspended(_ suspended: Bool) {
        dockHoverMonitor.setSuspended(suspended)
        appSwitcherService.setSuspended(suspended)
        trackpadSwitcherService.setSuspended(suspended)
    }

    func refreshWindowThumbnailAuthorization() {
        guard ScreenRecordingPermission.isGranted else { return }
        Task {
            await windowThumbnailService.notePermissionGranted()
        }
    }

    private func prepareSwitcherThumbnailsAheadOfHold() {
        let groups = windowPreviewIndex.currentGroups()
        guard SnapWindowPreviewPolicy.isAnySurfaceActive(
            configuration: settings.windowSnap,
            windowManagementEnabled: settings.windowManagementEnabled
        ),
        ScreenRecordingPermission.isGranted else { return }

        let ordered = ApplicationOrdering.orderedWindows(
            groups: groups,
            recency: ApplicationActivationTracker.shared.order,
            windowRecency: ApplicationActivationTracker.shared.windowOrder
        )
        let width = Self.switcherThumbnailPixelWidth
        Task {
            await windowThumbnailService.prewarm(ordered, width: width, freshenLeadingCount: 3)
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
