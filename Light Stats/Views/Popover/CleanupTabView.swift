//
//  CleanupTabView.swift
//  Light Stats
//
//  Memory readout + running-app list. Instrument layout.
//

import AppKit
import SwiftUI

struct CleanupTabView: View {
    private static let dragSpaceName = "cleanupCanvas"

    @Environment(\.theme) private var theme
    @StateObject private var appManager = AppMemoryManager.shared
    @StateObject private var dragController = CleanupDragController()
    @ObservedObject private var panelVisibility = SystemMonitor.shared.visibility
    @State private var showForceTerminateAlert = false
    @State private var appToTerminate: RunningApp?
    @State private var terminatingApps: Set<Int32> = []
    @State private var isPinnedExpanded = false
    @State private var isPinnedHeaderHovered = false
    @State private var isPinnedBatchTerminating = false

    private var layoutAnimation: Animation? {
        CleanupExpandMotion.animation
    }

    var body: some View {
        ZStack(alignment: .topLeading) {
            VStack(spacing: 0) {
                memoryHeader
                    .padding(.horizontal, 16)
                    .padding(.top, 6)
                    .padding(.bottom, 10)

                runningAppsHeader
                    .padding(.horizontal, 16)
                    .padding(.top, 10)
                    .padding(.bottom, 6)

                if appManager.runningApps.isEmpty && appManager.pinnedRunningApps.isEmpty {
                    if appManager.hasCompletedSampleInSession {
                        emptyStateView
                    } else {
                        Spacer(minLength: 0)
                    }
                } else {
                    pinnedGroupSection
                        .padding(.horizontal, 16)

                    Rectangle()
                        .fill(theme.lineHairline.opacity(0.55))
                        .frame(height: 0.5)
                        .padding(.horizontal, 16)
                        .padding(.vertical, 4)

                    instrumentAppList
                }
            }

            if let draggedApp = dragController.draggedApp {
                CleanupDragOverlayRow(
                    app: draggedApp,
                    liftProgress: dragController.overlayLiftProgress,
                    isDropTargeted: dragController.isDropTargetHighlighted || dragController.isUnpinTargetActive
                )
                .frame(width: dragController.overlaySize.width, height: dragController.overlaySize.height)
                .scaleEffect(dragController.overlayScale)
                .opacity(dragController.overlayOpacity)
                .position(
                    x: dragController.overlayOrigin.x + dragController.overlaySize.width / 2,
                    y: dragController.overlayOrigin.y + dragController.overlaySize.height / 2
                )
                .allowsHitTesting(false)
            }
        }
        .coordinateSpace(name: Self.dragSpaceName)
        .onPreferenceChange(CleanupRowFramesPreferenceKey.self) { frames in
            dragController.rowFrames = frames
        }
        .onPreferenceChange(CleanupPinnedHeaderFramePreferenceKey.self) { frame in
            dragController.pinnedHeaderFrame = frame
        }
        .onPreferenceChange(CleanupPinnedSectionFramePreferenceKey.self) { frame in
            dragController.pinnedSectionFrame = frame
        }
        // Same full-bounds hit claim as Overview — mesh panel backgrounds do not
        // intercept hits (decorative art), so empty chrome must still own the wheel.
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .contentShape(Rectangle())
        .alert("cleanup.appNotResponding".localized, isPresented: $showForceTerminateAlert) {
            Button("cleanup.forceQuit".localized, role: .destructive) {
                if let app = appToTerminate {
                    appToTerminate = nil
                    forceTerminateApp(app)
                }
            }
            Button("cleanup.cancel".localized, role: .cancel) {
                appToTerminate = nil
            }
        } message: {
            Text("cleanup.forceQuitMessage".localized)
        }
        .onDisappear {
            dragController.cancel()
            dismissForceTerminateAlert()
        }
        .onChange(of: panelVisibility.isVisible) { _, isVisible in
            if !isVisible {
                dismissForceTerminateAlert()
            }
        }
        .onChange(of: appManager.sampleRevision) { _, _ in
            syncForceTerminateAlertForLiveTarget()
        }
        .onReceive(
            NSWorkspace.shared.notificationCenter.publisher(
                for: NSWorkspace.didTerminateApplicationNotification
            )
        ) { notification in
            handleAppTerminatedNotification(notification)
        }
        .onChange(of: appManager.pinnedRunningApps.isEmpty) { _, isEmpty in
            if isEmpty {
                isPinnedExpanded = false
            }
        }
    }

    private var runningAppsHeader: some View {
        HStack {
            Text("cleanup.runningApps".localized.uppercased())
                .font(theme.chromeStyle.sectionTitleFont)
                .tracking(theme.chromeStyle.sectionTracking)
                .foregroundStyle(
                    theme.chromeStyle.usesIlluminatedTreatment ? theme.accent : theme.inkFaint
                )
            Spacer()
            Text(
                appManager.hasCompletedSampleInSession
                    ? String(format: "cleanup.appCount".localized, appManager.totalTerminableAppCount)
                    : "—"
            )
                .font(theme.chromeStyle.compactValueFont)
                .foregroundStyle(theme.inkSecondary)
        }
    }

    /// Instrument themes share row geometry; ThemeChromeStyle controls visual treatment.
    private var instrumentAppList: some View {
        ScrollView(showsIndicators: false) {
            LazyVStack(spacing: 0) {
                ForEach(appManager.runningApps) { app in
                    runningAppRow(app)
                }
            }
            .padding(.horizontal, 16)
            .padding(.bottom, 16)
        }
    }

    private func runningAppRow(_ app: RunningApp) -> some View {
        let canPin = CleanupPinnedGroupPolicy.canPin(app)
        return AppCardView(
            app: app,
            isTerminating: terminatingApps.contains(app.id),
            appManager: appManager,
            showsPinControl: canPin,
            isDraggedPlaceholder: dragController.isPlaceholder(for: app.id),
            dragCoordinateSpaceName: canPin ? Self.dragSpaceName : nil,
            onPin: canPin ? { pinAppWithFeedback(app) } : nil,
            onDragChanged: canPin ? { value in
                dragController.updateDrag(
                    app: app,
                    intent: .pin,
                    translation: value.translation,
                    pointerLocation: value.location
                )
            } : nil,
            onDragEnded: canPin ? { _ in
                dragController.endDrag(
                    onPin: { pinAppWithFeedback($0) },
                    onUnpin: { unpinAppWithFeedback($0) }
                )
            } : nil
        ) {
            terminateApp(app)
        }
    }

    private var pinnedGroupSection: some View {
        let members = appManager.pinnedRunningApps
        return VStack(alignment: .leading, spacing: 0) {
            pinnedGroupHeader(count: members.count)
                .zIndex(1)
            VStack(alignment: .leading, spacing: 0) {
                if isPinnedExpanded && !members.isEmpty {
                    pinnedMembersList(members)
                        .transition(CleanupExpandMotion.disclosureTransition)
                }
            }
            .clipped()
            .zIndex(0)
        }
        .background(
            GeometryReader { geometry in
                Color.clear.preference(
                    key: CleanupPinnedSectionFramePreferenceKey.self,
                    value: geometry.frame(in: .named(Self.dragSpaceName))
                )
            }
        )
    }

    @ViewBuilder
    private func pinnedMembersList(_ members: [RunningApp]) -> some View {
        if members.count > 5 {
            ScrollView(showsIndicators: false) {
                pinnedMembersStack(members)
            }
            .frame(maxHeight: 190)
        } else {
            pinnedMembersStack(members)
        }
    }

    private func pinnedMembersStack(_ members: [RunningApp]) -> some View {
        VStack(spacing: 0) {
            ForEach(members) { app in
                AppCardView(
                    app: app,
                    isTerminating: terminatingApps.contains(app.id),
                    appManager: appManager,
                    showsUnpinControl: true,
                    isDraggedPlaceholder: dragController.isPlaceholder(for: app.id),
                    dragCoordinateSpaceName: Self.dragSpaceName,
                    onUnpin: { unpinAppWithFeedback(app) },
                    onDragChanged: { value in
                        dragController.updateDrag(
                            app: app,
                            intent: .unpin,
                            translation: value.translation,
                            pointerLocation: value.location
                        )
                    },
                    onDragEnded: { _ in
                        dragController.endDrag(
                            onPin: { pinAppWithFeedback($0) },
                            onUnpin: { unpinAppWithFeedback($0) }
                        )
                    }
                ) {
                    terminateApp(app)
                }
            }
        }
    }

    private func pinnedGroupHeader(count: Int) -> some View {
        let highlight = dragController.dropTargetHighlightProgress
        let hasMembers = count > 0
        return HStack(spacing: 10) {
            HStack(spacing: 5) {
                Image(systemName: "chevron.right")
                    .font(.system(size: 9, weight: .semibold))
                    .foregroundStyle(hasMembers ? theme.inkSecondary : theme.inkFaint.opacity(0.45))
                    .frame(width: 10, height: 10)
                    .rotationEffect(.degrees(isPinnedExpanded && hasMembers ? 90 : 0))

                Image(systemName: "pin.fill")
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(
                        highlight > 0.05 || hasMembers ? theme.accent : theme.inkFaint
                    )
                    .frame(width: 22, height: 22)
            }

            Text("cleanup.pinnedGroup".localized)
                .font(theme.chromeStyle.compactValueFont)
                .foregroundStyle(theme.inkPrimary)
                .lineLimit(1)

            Spacer(minLength: 8)

            if hasMembers {
                Text(ByteFormatter.format(appManager.pinnedTotalMemoryBytes))
                    .font(theme.chromeStyle.compactValueFont)
                    .foregroundStyle(theme.inkSecondary)
            }

            Text(String(format: "cleanup.appCount".localized, count))
                .font(theme.chromeStyle.compactLabelFont)
                .foregroundStyle(theme.inkFaint)

            pinnedBatchButton(count: count)
        }
        .padding(.horizontal, 6)
        .padding(.vertical, 6)
        .background(pinnedHeaderBackground(highlight: highlight))
        .background(
            GeometryReader { geometry in
                Color.clear.preference(
                    key: CleanupPinnedHeaderFramePreferenceKey.self,
                    value: geometry.frame(in: .named(Self.dragSpaceName))
                )
            }
        )
        .scaleEffect(dragController.dropTargetScale)
        .contentShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        .onHover { hovering in
            withAnimation(.easeInOut(duration: 0.15)) {
                isPinnedHeaderHovered = hovering
            }
        }
        .onTapGesture {
            guard hasMembers else { return }
            withAnimation(layoutAnimation) {
                isPinnedExpanded.toggle()
            }
        }
    }

    @ViewBuilder
    private func pinnedHeaderBackground(highlight: Double) -> some View {
        let shape = RoundedRectangle(cornerRadius: 8, style: .continuous)
        let hoverFill = isPinnedHeaderHovered ? theme.rowHoverFill.opacity(0.35) : Color.clear
        ZStack {
            shape.fill(hoverFill)
            if highlight > 0.01 {
                shape
                    .fill(theme.accent.opacity(0.14 * highlight))
                    .overlay(
                        shape.stroke(theme.accent.opacity(0.55 * highlight), lineWidth: 1.0)
                    )
            } else if dragController.isActivelyDraggingForPin {
                shape.stroke(
                    theme.lineHairline.opacity(0.85),
                    style: StrokeStyle(lineWidth: 1, dash: [4, 3])
                )
            }
        }
    }

    @ViewBuilder
    private func pinnedBatchButton(count: Int) -> some View {
        if isPinnedBatchTerminating {
            ProgressView()
                .controlSize(.small)
                .frame(width: 16, height: 16)
        } else {
            Button {
                terminatePinnedBatch()
            } label: {
                Image(systemName: "power.circle.fill")
                    .font(.system(size: 14))
                    .foregroundStyle(
                        count > 0 ? theme.signalBad.opacity(0.9) : theme.inkFaint.opacity(0.45)
                    )
                    .padding(2)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(count == 0)
            .help("cleanup.pinnedGroup.quitAll".localized)
        }
    }

    private var memoryHeader: some View {
        PanelSection(title: "cleanup.memoryUsage".localized) {
            memoryHeaderBody
        }
    }

    private var resolvedMemoryUsed: UInt64 {
        if appManager.hasCompletedSampleInSession || appManager.totalMemoryUsed > 0 {
            return appManager.totalMemoryUsed
        }
        return SystemMonitor.shared.memoryUsed
    }

    private var memoryHeaderBody: some View {
        VStack(spacing: 10) {
            HStack(alignment: .lastTextBaseline) {
                Text("\(ByteFormatter.format(resolvedMemoryUsed)) / \(ByteFormatter.format(appManager.totalMemory))")
                    .font(theme.chromeStyle.metricValueFont)
                    .foregroundStyle(theme.inkPrimary)
                Spacer()
                Text(String(format: "%.0f%%", memoryUsagePercent))
                    .font(theme.chromeStyle.metricValueFont)
                    .foregroundStyle(memoryBarColor)
                    .shadow(
                        color: theme.chromeStyle.usesIlluminatedTreatment
                            ? memoryBarColor.opacity(
                                theme.chromeStyle.usesNightBarTreatment ? 0.72 : 0.65
                            )
                            : .clear,
                        radius: theme.chromeStyle.signalGlowRadius
                    )
            }

            GeometryReader { geometry in
                ZStack(alignment: .leading) {
                    RoundedRectangle(
                        cornerRadius: theme.chromeStyle.usesNightBarTreatment ? 3 : 100
                    )
                    .fill(theme.wellFill)
                    RoundedRectangle(
                        cornerRadius: theme.chromeStyle.usesNightBarTreatment ? 3 : 100
                    )
                    .fill(memoryBarColor)
                    .frame(width: geometry.size.width * CGFloat(min(memoryUsagePercent / 100.0, 1.0)))
                }
            }
            .frame(height: 6)

            if swapUsed > 0 {
                HStack(spacing: 6) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.system(size: 11))
                    Text("Swap")
                        .font(.system(size: 11, weight: .medium, design: .monospaced))
                    Text(ByteFormatter.format(swapUsed))
                        .font(.system(size: 11, weight: .semibold, design: .monospaced))
                    Spacer()
                }
                .foregroundStyle(
                    swapUsed < 1024 * 1024 * 1024 ? theme.signalWarn : theme.signalBad
                )
            }
        }
    }

    private var memoryUsagePercent: Double {
        guard appManager.totalMemory > 0 else { return 0 }
        return Double(resolvedMemoryUsed) / Double(appManager.totalMemory) * 100
    }

    private var memoryBarColor: Color {
        switch appManager.memoryPressure {
        case .normal: return theme.signalGood
        case .warning: return theme.signalWarn
        case .critical: return theme.signalBad
        }
    }

    private var swapUsed: UInt64 {
        appManager.detailedMemory?.swapUsed ?? 0
    }

    private var emptyStateView: some View {
        VStack {
            Spacer()
            Text("cleanup.noApps".localized)
                .font(.system(size: 14))
                .foregroundStyle(theme.inkMuted)
            Spacer()
        }
    }
}

private extension CleanupTabView {
    // MARK: - Actions

    func pinAppWithFeedback(_ app: RunningApp) {
        withAnimation(layoutAnimation) {
            appManager.pinApp(app)
        }
    }

    func unpinAppWithFeedback(_ app: RunningApp) {
        withAnimation(layoutAnimation) {
            appManager.unpinApp(app)
            if appManager.pinnedRunningApps.isEmpty {
                isPinnedExpanded = false
            }
        }
    }

    func terminateApp(_ app: RunningApp) {
        guard app.isTerminable else { return }
        guard !terminatingApps.contains(app.id) else { return }

        terminatingApps.insert(app.id)

        Task {
            let success = await appManager.terminateAppAsync(app)

            await MainActor.run {
                terminatingApps.remove(app.id)

                if !success {
                    presentForceTerminateAlertIfStillRunning(app)
                }
            }
        }
    }

    func forceTerminateApp(_ app: RunningApp) {
        guard !terminatingApps.contains(app.id) else { return }
        terminatingApps.insert(app.id)

        Task {
            _ = await appManager.forceTerminateAppAsync(app)
            terminatingApps.remove(app.id)
        }
    }

    func terminatePinnedBatch() {
        guard !isPinnedBatchTerminating else { return }
        let plan = CleanupPinnedGroupPolicy.batchTerminationPlan(from: appManager.pinnedRunningApps)
        guard !plan.isEmpty else { return }

        isPinnedBatchTerminating = true
        for app in plan {
            terminatingApps.insert(app.id)
        }

        Task {
            let result = await appManager.terminatePinnedAppsAsync()
            await MainActor.run {
                for app in plan {
                    terminatingApps.remove(app.id)
                }
                isPinnedBatchTerminating = false
                if let survivor = result.failedApps.first(where: {
                    appManager.isAppAlive($0)
                }) {
                    presentForceTerminateAlertIfStillRunning(survivor)
                }
            }
        }
    }
    func presentForceTerminateAlertIfStillRunning(_ app: RunningApp) {
        guard panelVisibility.isVisible, appManager.isAppAlive(app) else { return }
        appToTerminate = app
        showForceTerminateAlert = true
    }

    func dismissForceTerminateAlert() {
        showForceTerminateAlert = false
        appToTerminate = nil
    }

    func syncForceTerminateAlertForLiveTarget() {
        guard showForceTerminateAlert, let target = appToTerminate else { return }
        if !appManager.isAppAlive(target) {
            dismissForceTerminateAlert()
        }
    }

    func handleAppTerminatedNotification(_ notification: Notification) {
        guard showForceTerminateAlert, let target = appToTerminate else { return }
        let terminated = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
        guard terminated?.processIdentifier == target.id || !appManager.isAppAlive(target) else { return }
        dismissForceTerminateAlert()
        Task {
            await appManager.updateRunningApps(forceRefresh: true)
        }
    }
}
