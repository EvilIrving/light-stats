//
//  AppRowView.swift
//  Light Stats
//
//  Running-app row for Cleanup. Instrument row geometry shared by all themes;
//  ThemeChromeStyle controls the visual treatment.
//

import SwiftUI

struct AppCardView: View {
    /// 展开按钮列宽度，无成员明细时用等宽占位保持对齐
    private static let expandColumnWidth: CGFloat = 10

    let app: RunningApp
    var isTerminating: Bool = false
    let appManager: AppMemoryManager
    var showsPinControl: Bool = false
    var showsUnpinControl: Bool = false
    var isDraggedPlaceholder: Bool = false
    var dragCoordinateSpaceName: String?
    var onPin: (() -> Void)?
    var onUnpin: (() -> Void)?
    var onDragChanged: ((DragGesture.Value) -> Void)?
    var onDragEnded: ((DragGesture.Value) -> Void)?
    let onClose: () -> Void

    @Environment(\.theme) private var theme
    @State private var isHovered = false
    @State private var isExpanded = false
    @State private var expandRevision: UInt64 = 0
    @State private var cachedMembers: [TopProcessInfo] = []

    private var iconSize: CGFloat { 22 }
    private var rowHSpacing: CGFloat { 10 }
    private var clusterSpacing: CGFloat { 5 }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            interactiveMainRow
                .zIndex(1)
            VStack(alignment: .leading, spacing: 0) {
                if isExpanded {
                    memberList
                        .transition(CleanupExpandMotion.disclosureTransition)
                }
            }
            .clipped()
            .zIndex(0)
        }
        .onChange(of: app.allPids) { _, _ in
            if isExpanded {
                updateGroupMembers()
            }
        }
        .onChange(of: appManager.sampleRevision) { _, _ in
            if isExpanded {
                updateGroupMembers()
            }
        }
    }

    // MARK: - Main row

    @ViewBuilder
    private var interactiveMainRow: some View {
        if let spaceName = dragCoordinateSpaceName,
           let onDragChanged,
           let onDragEnded {
            mainRow
                .background(rowFrameReporter(spaceName: spaceName))
                .gesture(
                    DragGesture(
                        minimumDistance: CleanupDragPhysics.Constants.touchSlop,
                        coordinateSpace: .named(spaceName)
                    )
                    .onChanged(onDragChanged)
                    .onEnded(onDragEnded)
                )
        } else {
            mainRow
        }
    }

    private func rowFrameReporter(spaceName: String) -> some View {
        GeometryReader { geometry in
            Color.clear.preference(
                key: CleanupRowFramesPreferenceKey.self,
                value: [app.id: geometry.frame(in: .named(spaceName))]
            )
        }
    }

    private var mainRow: some View {
        HStack(spacing: rowHSpacing) {
            expandCluster

            Text(app.displayName)
                .font(theme.chromeStyle.compactValueFont)
                .foregroundStyle(theme.inkPrimary)
                .lineLimit(1)
                .opacity(isTerminating ? 0.5 : 1.0)

            Spacer(minLength: 8)

            Text(app.memoryFormatted)
                .font(theme.chromeStyle.compactValueFont)
                .foregroundStyle(theme.inkSecondary)
                .opacity(isTerminating ? 0.5 : 1.0)

            trailingControl
        }
        .padding(.horizontal, 6)
        .padding(.vertical, 6)
        .background(rowHoverBackground)
        .contentShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        .opacity(isDraggedPlaceholder ? 0.22 : 1.0)
        .onHover { hovering in
            withAnimation(.easeInOut(duration: 0.15)) {
                isHovered = hovering
            }
        }
        .onTapGesture {
            toggleExpanded()
        }
        .allowsHitTesting(!isTerminating)
    }

    private var expandCluster: some View {
        HStack(spacing: clusterSpacing) {
            Group {
                if isExpandable {
                    expandButton
                } else {
                    Color.clear
                        .frame(width: Self.expandColumnWidth, height: Self.expandColumnWidth)
                }
            }
            .frame(width: Self.expandColumnWidth, height: Self.expandColumnWidth)

            Image(nsImage: app.icon)
                .resizable()
                .scaledToFit()
                .frame(width: iconSize, height: iconSize)
                .opacity(isTerminating ? 0.5 : 1.0)
        }
        .padding(.vertical, 2)
    }

    private func toggleExpanded() {
        guard isExpandable else { return }
        let willExpand = !isExpanded
        expandRevision &+= 1
        let targetRevision = expandRevision
        if willExpand {
            updateGroupMembers()
        }
        if let animation = CleanupExpandMotion.animation {
            withAnimation(animation, completionCriteria: .removed) {
                isExpanded = willExpand
            } completion: {
                if CleanupExpandMotion.shouldPurgeCollapsedMembers(
                    isExpanded: isExpanded,
                    currentRevision: expandRevision,
                    completedRevision: targetRevision
                ) {
                    cachedMembers.removeAll(keepingCapacity: false)
                }
            }
        } else {
            isExpanded = willExpand
            if !willExpand {
                cachedMembers.removeAll(keepingCapacity: false)
            }
        }
    }

    @ViewBuilder
    private var trailingControl: some View {
        if isTerminating {
            ProgressView()
                .controlSize(.small)
                .frame(width: 16, height: 16)
        } else {
            HStack(spacing: 4) {
                if showsUnpinControl, let onUnpin {
                    Button(action: onUnpin) {
                        Image(systemName: "pin.slash.fill")
                            .font(.system(size: 12))
                            .foregroundStyle(isHovered ? theme.inkSecondary : theme.inkFaint)
                            .padding(2)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .frame(minWidth: 18, minHeight: 20)
                    .help("cleanup.pinnedGroup.remove".localized)
                } else if showsPinControl, let onPin {
                    Button(action: onPin) {
                        Image(systemName: "pin")
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(theme.inkSecondary)
                            .padding(2)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .frame(minWidth: 18, minHeight: 20)
                    .opacity(isHovered ? 0.9 : 0)
                    .allowsHitTesting(isHovered)
                    .help("cleanup.pinnedGroup.add".localized)
                }
                if app.isTerminable {
                    Button(action: onClose) {
                        Image(systemName: "xmark.circle.fill")
                            .font(.system(size: 14))
                            .foregroundStyle(isHovered ? theme.signalBad.opacity(0.9) : theme.inkFaint)
                            .padding(2)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .frame(minWidth: 20, minHeight: 20)
                    .allowsHitTesting(true)
                    .help("cleanup.quitApp".localized)
                }
            }
        }
    }

    @ViewBuilder
    private var rowHoverBackground: some View {
        if theme.chromeStyle.usesNightBarTreatment {
            RoundedRectangle(
                cornerRadius: theme.chromeStyle.surfaceCornerRadius,
                style: .continuous
            )
            .fill(Color.clear)
            .overlay(alignment: .leading) {
                if isHovered {
                    Capsule()
                        .fill(LinearGradient(
                            colors: [theme.signalAccent, theme.signalGood],
                            startPoint: .top,
                            endPoint: .bottom
                        ))
                        .frame(width: 2)
                        .padding(.vertical, 6)
                }
            }
            .overlay(alignment: .bottom) {
                Rectangle()
                    .fill(theme.lineHairline.opacity(isHovered ? 0.72 : 0.36))
                    .frame(height: 0.5)
                    .padding(.leading, 42)
            }
        } else if theme.chromeStyle.usesNeonTreatment {
            RoundedRectangle(
                cornerRadius: theme.chromeStyle.surfaceCornerRadius,
                style: .continuous
            )
            .fill(isHovered ? theme.rowHoverFill : Color.clear)
        } else {
            // Soft instrument wash — continuous radius, inset so it never reads as a hard bar.
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(isHovered ? theme.rowHoverFill.opacity(0.40) : Color.clear)
        }
    }

    private var expandButton: some View {
        Image(systemName: "chevron.right")
            .font(.system(size: 9, weight: .semibold))
            .foregroundStyle(theme.inkSecondary)
            .frame(width: Self.expandColumnWidth, height: Self.expandColumnWidth)
            .rotationEffect(.degrees(isExpanded ? 90 : 0))
    }

    // MARK: - Members

    @ViewBuilder
    private var memberList: some View {
        HStack(alignment: .top, spacing: 0) {
            // Rail under the icon cluster — film instrument tree cue.
            Rectangle()
                .fill(theme.lineHairline)
                .frame(width: 1)
                .padding(.leading, Self.expandColumnWidth + clusterSpacing + iconSize / 2)
                .padding(.vertical, 2)

            VStack(alignment: .leading, spacing: 0) {
                if app.ownerSections.isEmpty {
                    ForEach(entries, id: \.pid) { entry in
                        memberRow(entry, isLast: entry.pid == entries.last?.pid)
                    }
                } else {
                    ForEach(app.ownerSections, id: \.id) { section in
                        ownerHeader(section)
                        ForEach(entries(for: section), id: \.pid) { entry in
                            memberRow(entry, isLast: entry.pid == entries(for: section).last?.pid)
                        }
                    }
                }
            }
            .padding(.leading, 6)
        }
        .padding(.top, 2)
        .padding(.bottom, 6)
        .padding(.trailing, 6)
    }

    // MARK: - Helpers

    /// Detail lines, derived from the whole list so repeated labels can be told apart by pid.
    private var entries: [ChildProcessDisplayPolicy.Entry] {
        ChildProcessDisplayPolicy.entries(for: cachedMembers, ownerName: app.name)
    }

    private func entries(for section: BackgroundOwnerSection) -> [ChildProcessDisplayPolicy.Entry] {
        let pids = Set(section.pids)
        return ChildProcessDisplayPolicy.entries(
            for: cachedMembers.filter { pids.contains($0.pid) },
            ownerName: app.name
        )
    }

    @ViewBuilder
    private func memberRow(_ entry: ChildProcessDisplayPolicy.Entry, isLast: Bool) -> some View {
        ProcessDetailRowView(entry: entry, indentation: 8, compact: true)
        if !isLast {
            Rectangle()
                .fill(theme.lineHairline.opacity(0.7))
                .frame(height: 1)
                .padding(.leading, 8)
        }
    }

    /// One owner inside the background row: the product's name over its members.
    private func ownerHeader(_ section: BackgroundOwnerSection) -> some View {
        HStack(spacing: 6) {
            Color.clear.frame(width: 8)
            ProcessIconView(token: section.icon, size: 13)
            Text(section.name)
                .font(theme.chromeStyle.compactValueFont)
                .foregroundStyle(theme.inkSecondary)
                .lineLimit(1)
            Spacer(minLength: 6)
            Text(section.memoryFormatted)
                .font(theme.chromeStyle.compactLabelFont)
                .foregroundStyle(theme.inkFaint)
        }
        .padding(.trailing, 4)
        .padding(.vertical, 5)
    }

    private var isExpandable: Bool {
        appManager.hasExpandableMembers(for: app)
    }

    private func updateGroupMembers() {
        cachedMembers = appManager.groupMembers(for: app)
    }
}

#if DEBUG
#Preview("Film") {
    previewStack.appThemed(AppTheme.film)
}

private var previewStack: some View {
    let icon = NSImage(systemSymbolName: "terminal", accessibilityDescription: nil) ?? NSImage()
    let mockApp = AppGroup(
        id: 1234,
        name: "iTerm2",
        icon: icon,
        totalMemoryBytes: 1024 * 1024 * 100,
        processCount: 4,
        allPids: [1234, 5678, 9012, 3456],
        terminablePids: [1234, 5678, 9012, 3456],
        isTerminable: true,
        bundleIdentifier: "com.googlecode.iterm2",
        bundlePath: "/Applications/iTerm.app",
        execPath: "/Applications/iTerm.app/Contents/MacOS/iTerm2"
    )
    let singleApp = AppGroup(
        id: 9999,
        name: "Safari",
        icon: icon,
        totalMemoryBytes: 500 * 1024 * 1024,
        processCount: 1,
        allPids: [9999],
        terminablePids: [9999],
        isTerminable: true,
        bundleIdentifier: "com.apple.safari",
        bundlePath: "/Applications/Safari.app",
        execPath: "/Applications/Safari.app/Contents/MacOS/Safari"
    )
    return VStack(spacing: 0) {
        AppCardView(app: mockApp, isTerminating: false, appManager: AppMemoryManager.shared) {}
        AppCardView(app: singleApp, isTerminating: false, appManager: AppMemoryManager.shared) {}
    }
    .padding()
}
#endif
