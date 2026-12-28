//
//  PopoverContentView.swift
//  Light Stats
//
//  Created on 2024/12/24.
//

import SwiftUI
struct PopoverContentView: View {
    static let canvasSize = CGSize(width: 360, height: 780)

    @State private var selectedTab: Int = 0
    @ObservedObject private var localization = LocalizationManager.shared
    private var settings = SettingsManager.shared.popoverSettingsSlice()
    @ObservedObject private var license = LicenseManager.shared
    @ObservedObject private var panelVisibility = SystemMonitor.shared.visibility
    @State private var hoveredIcon: String?
    @State private var cleaningGuideAnchor: CGRect = .zero

    init(initialTab: Int = 0) {
        _selectedTab = State(initialValue: initialTab)
    }

    /// Resolved at this root from settings — `@Environment(\.theme)` only reaches children
    /// after `.appThemed`, so the root itself must not depend on it.
    private var definition: ThemeDefinition { ThemeDefinition.definition(for: settings.appTheme) }
    private var theme: UITokens { definition.ui }

    var body: some View {
        VStack(spacing: 0) {
            // Tab Bar
            HStack(spacing: 0) {
                HStack(spacing: 2) {
                    TabButton(
                        tabIndex: 0,
                        title: "tab.overview".localized,
                        isSelected: selectedTab == 0
                    ) {
                        selectTab(0)
                    }

                    TabButton(
                        tabIndex: 1,
                        title: "tab.cleanup".localized,
                        isSelected: selectedTab == 1
                    ) {
                        selectTab(1)
                    }
                }
                .backgroundPreferenceValue(TabButton.BoundsPreferenceKey.self) { anchors in
                    GeometryReader { proxy in
                        if let anchor = anchors[selectedTab] {
                            let rect = proxy[anchor]
                            TabButton.SelectionPill()
                                .frame(width: rect.width, height: rect.height)
                                .offset(x: rect.minX, y: rect.minY)
                                .animation(tabSelectionAnimation, value: selectedTab)
                        }
                    }
                    .allowsHitTesting(false)
                }
                .padding(3)
                .background(
                    RoundedRectangle(
                        cornerRadius: theme.chromeStyle.tabCornerRadius + 3,
                        style: .continuous
                    )
                    .fill(theme.tabTrackFill)
                    .overlay {
                        if theme.chromeStyle.usesNeonTreatment {
                            RoundedRectangle(
                                cornerRadius: theme.chromeStyle.tabCornerRadius + 3,
                                style: .continuous
                            )
                            .stroke(theme.surfaceStroke.opacity(0.42), lineWidth: 0.5)
                        } else if theme.chromeStyle.usesNightBarTreatment {
                            RoundedRectangle(
                                cornerRadius: theme.chromeStyle.tabCornerRadius + 3,
                                style: .continuous
                            )
                            .stroke(
                                LinearGradient(
                                    colors: [
                                        theme.signalAccent.opacity(0.36),
                                        theme.signalGood.opacity(0.22)
                                    ],
                                    startPoint: .leading,
                                    endPoint: .trailing
                                ),
                                lineWidth: 0.6
                            )
                        }
                    }
                )

                Spacer()

                HStack(spacing: 4) {
                    // 已激活 / 老用户永久授权时仅展示文字状态，不增加徽标边框。
                    if license.isPremiumUnlocked {
                        Text("Pro")
                            .font(.system(size: 12, weight: .semibold, design: .rounded))
                            .tracking(0.2)
                            .foregroundStyle(theme.inkPrimary)
                            .offset(y: -1)
                            .padding(.trailing, 2)
                    }
#if DEBUG
                    toolbarIcon(
                        systemName: "camera.circle.fill",
                        key: "snapshot"
                    ) { DebugSnapshot.dumpPanel() }
#endif
                    // 保持唤醒：点按开/关，图标以 accent 色高亮表示已开启。
                    toolbarIcon(
                        systemName: "cup.and.saucer.fill",
                        key: "keepAwake",
                        iconSize: 15,
                        verticalOffset: -1,
                        isActive: settings.keepAwakeEnabled
                    ) {
                        SettingsManager.shared.toggleKeepAwake()
                    }

                    // 擦屏模式锁内置键盘，仅对带内置键盘的便携机型（MacBook）有意义；
                    // Mac mini / Studio / iMac 等台式机无内置键盘，隐藏入口。
                    if DeviceCapabilities.isPortable {
                        toolbarIcon(
                            image: "cleaningLock",
                            key: "cleaning",
                            iconSize: 15
                        ) {
                            CleaningModeViewModel.shared.start(
                                anchor: cleaningGuideAnchor.isEmpty ? nil : cleaningGuideAnchor
                            )
                        }
                        .permissionGuideAnchor { cleaningGuideAnchor = $0 }
                    }

                    toolbarIcon(
                        systemName: "gearshape",
                        key: "settings",
                        iconSize: 15,
                        weight: .medium
                    ) { openSettings() }
                }
            }
            .padding(.horizontal, 16)
            .padding(.top, 12)
            .padding(.bottom, 6)

            // Content Area
            Group {
                if selectedTab == 0 {
                    OverviewTabView()
                } else {
                    CleanupTabView()
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .contentShape(Rectangle())
        }
        .ignoresSafeArea(.container, edges: .top)
        // Background pixels live entirely inside the selected scene.
        // 场景逐帧动画只在弹窗可见时跑：面板是 orderOut 隐藏的，隐藏的 hosting view
        // 不会自动暂停 timeline，继续跑会让 AppKit 每帧重做整棵视图树的 layout。
        .background(
            BackgroundHost(
                sceneID: definition.background,
                appearance: settings.themeAppearance,
                cornerRadius: 12,
                isVisible: panelVisibility.isVisible
            )
            .ignoresSafeArea()
        )
        .frame(width: Self.canvasSize.width, height: Self.canvasSize.height)
        .contentShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .cornerRadius(12)
        // Language and theme changes rebuild the complete chrome hierarchy.
        .id("\(localization.currentLanguage.rawValue)/\(settings.appTheme.rawValue)")
        .appThemed(settings.appTheme)
        .focusable(false)
        .onAppear {
            syncActiveTab(selectedTab)
        }
        .onChange(of: selectedTab) { _, newTab in
            syncActiveTab(newTab)
        }
        .onReceive(NotificationCenter.default.publisher(for: .popoverSelectTab)) { notification in
            guard let tab = notification.userInfo?["tab"] as? Int else { return }
            selectTab(tab)
        }
        .overlayPreferenceValue(ToolbarIconBoundsKey.self) { anchors in
            GeometryReader { proxy in
                if let key = hoveredIcon,
                   let text = tooltipText(for: key),
                   let anchor = anchors[key] {
                    let rect = proxy[anchor]
                    tooltipLabel(text)
                        .position(x: rect.midX, y: rect.maxY + tooltipGap)
                        .transition(.opacity)
                }
            }
            .allowsHitTesting(false)
        }
    }

    // MARK: - Tooltip (root-level overlay, positioned from measured icon anchors)

    private func selectTab(_ tab: Int) {
        guard selectedTab != tab else { return }
        selectedTab = tab
        syncActiveTab(tab)
    }

    private func syncActiveTab(_ tab: Int) {
        SystemMonitor.shared.setActivePopoverTab(tab)
        AppMemoryManager.shared.setActivePopoverTab(tab)
    }

    private var tabSelectionAnimation: Animation? {
        Self.resolveTabSelectionAnimation(
            isPanelVisible: panelVisibility.isVisible,
            reduceMotion: ReduceMotionPreference.isEnabled
        )
    }

    nonisolated static func resolveTabSelectionAnimation(
        isPanelVisible: Bool,
        reduceMotion: Bool
    ) -> Animation? {
        guard isPanelVisible, !reduceMotion else { return nil }
        return .spring(response: 0.30, dampingFraction: 0.78)
    }

    /// tooltip 与图标底边的垂直间距——唯一可调常量，水平/垂直定位均由 anchor 实测。
    private var tooltipGap: CGFloat { 16 }

    private func tooltipLabel(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 11))
            .foregroundStyle(theme.inkPrimary)
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .background(
                RoundedRectangle(cornerRadius: 5)
                    .fill(theme.usesVibrantSurfaces ? AnyShapeStyle(.ultraThinMaterial) : AnyShapeStyle(theme.cardFill))
                    .shadow(color: .black.opacity(theme.cardShadowOpacity + 0.06), radius: 4, y: 2)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 5)
                    .stroke(theme.cardStroke, lineWidth: 0.5)
            )
            .fixedSize()
    }

    private func tooltipText(for key: String) -> String? {
        switch key {
        case "snapshot": return "导出截图"
        case "keepAwake": return "settings.keepAwake".localized
        case "cleaning": return "cleaning.action.start".localized
        case "settings": return "popover.action.settings".localized
        default: return nil
        }
    }

    private func openSettings() {
        SettingsWindowOpener.open()
    }

    // MARK: - Toolbar Icons (hover only, tooltip rendered at root level)

    private func toolbarIcon(
        systemName: String? = nil,
        image: String? = nil,
        key: String,
        iconSize: CGFloat = 16,
        weight: Font.Weight = .regular,
        verticalOffset: CGFloat = 0,
        isActive: Bool = false,
        action: @escaping () -> Void
    ) -> some View {
        Group {
            if let systemName {
                Image(systemName: systemName)
                    .font(.system(size: iconSize, weight: weight))
                    .offset(y: verticalOffset)
            } else if let image {
                Image(image)
                    .renderingMode(.template)
                    .resizable()
                    .scaledToFit()
                    .frame(width: iconSize, height: iconSize)
                    .offset(y: verticalOffset)
            }
        }
        .foregroundStyle(
            isActive
                ? theme.accent
                : (hoveredIcon == key ? theme.inkSecondary : theme.inkFaint)
        )
        .frame(width: 24, height: 24)
        .contentShape(Rectangle())
        .anchorPreference(key: ToolbarIconBoundsKey.self, value: .bounds) { [key: $0] }
        .onHover { hovering in
            withAnimation(.easeInOut(duration: 0.1)) {
                hoveredIcon = hovering ? key : nil
            }
        }
        .onTapGesture(perform: action)
    }
}

/// 收集每个工具栏图标在根坐标空间中的实测边界，供根层 tooltip overlay 精确定位。
private struct ToolbarIconBoundsKey: PreferenceKey {
    static let defaultValue: [String: Anchor<CGRect>] = [:]
    static func reduce(value: inout [String: Anchor<CGRect>],
                       nextValue: () -> [String: Anchor<CGRect>]) {
        value.merge(nextValue()) { _, new in new }
    }
}

extension Notification.Name {
    static let showAbout = Notification.Name("showAbout")
    static let popoverSelectTab = Notification.Name("LightStats.popoverSelectTab")
}

#if DEBUG
#Preview {
    PopoverContentView()
        .environmentObject(SystemMonitor.shared)
        .environmentObject(AIUsageMonitor.shared)
        .environmentObject(DisplayControlManager.shared)
}
#endif
