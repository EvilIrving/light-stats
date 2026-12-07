import AppKit
import SwiftUI

struct StatusBarRunnerDetail: View {
    @ObservedObject var settings: SettingsManager
    @ObservedObject private var localization = LocalizationManager.shared
    @Environment(\.theme) private var theme

    @State private var previewLoadPercent: Double = 35
    @State private var stageIsDark = true
    @State private var selectedFilter: RunnerFilterCategory = .all
    @State private var searchText = ""
    @State private var hoveredRunnerID: String?
    @State private var reduceMotionEnabled = ReduceMotionPreference.isEnabled

    private let catalog = StatusBarRunnerCatalog.shared

    private var localeCode: String {
        StatusBarRunnerCatalog.resolvedLocaleCode(for: localization.currentLanguage)
    }

    private var selectedDescriptor: StatusBarRunnerDescriptor? {
        catalog.resolvedDescriptor(for: settings.statusBarRunner.runnerID)
    }

    private var filteredRunners: [StatusBarRunnerDescriptor] {
        catalog.runners.filter { runner in
            runner.matches(filter: selectedFilter)
                && runner.matches(query: searchText, localeCode: localeCode)
        }
    }

    var body: some View {
        SettingsDetailScaffold("settings.statusBarRunner".localized) {
            SettingsGroup {
                SettingsRow(
                    "settings.statusBarRunner".localized,
                    subtitle: "statusBarRunner.master.subtitle".localized
                ) {
                    SettingsToggle(isOn: $settings.statusBarRunnerEnabled)
                }
            }

            if settings.statusBarRunnerEnabled {
                behaviorSection
                catalogSection
            } else {
                StatusBarRunnerOffStateCard(
                    descriptor: selectedDescriptor,
                    configuration: settings.statusBarRunner,
                    catalog: catalog
                )
            }
        }
        .onAppear {
            reduceMotionEnabled = ReduceMotionPreference.isEnabled
        }
        .onReceive(
            NSWorkspace.shared.notificationCenter.publisher(
                for: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification
            )
        ) { _ in
            reduceMotionEnabled = ReduceMotionPreference.isEnabled
        }
    }

    private var behaviorSection: some View {
        SettingsSection("statusBarRunner.section.behavior".localized) {
            HStack(alignment: .top, spacing: 16) {
                StatusBarRunnerBehaviorControls(
                    settings: settings,
                    isTemplateRunner: selectedDescriptor?.isTemplate ?? true
                )
                .frame(width: 344, alignment: .topLeading)

                if let descriptor = selectedDescriptor {
                    StatusBarRunnerLiveStage(
                        descriptor: descriptor,
                        runnerName: descriptor.localizedName(localeCode: localeCode),
                        configuration: settings.statusBarRunner,
                        previewLoadPercent: $previewLoadPercent,
                        stageIsDark: $stageIsDark,
                        reduceMotionEnabled: reduceMotionEnabled,
                        catalog: catalog
                    )
                    .frame(maxWidth: .infinity, alignment: .top)
                }
            }
        }
    }

    private var catalogSection: some View {
        SettingsSection(
            "statusBarRunner.section.catalog".localized,
            accessory: {
                Text("statusBarRunner.catalog.summary".localized(catalog.runners.count))
                    .font(.system(size: 11))
                    .foregroundStyle(theme.inkSecondary)
            }
        ) {
            VStack(alignment: .leading, spacing: 12) {
                StatusBarRunnerCatalogToolbar(
                    searchText: $searchText,
                    selectedFilter: $selectedFilter,
                    runners: catalog.runners
                )

                if filteredRunners.isEmpty {
                    Text("statusBarRunner.search.empty".localized)
                        .font(.system(size: 12))
                        .foregroundStyle(theme.inkSecondary)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 36)
                } else {
                    LazyVGrid(
                        columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: 6),
                        spacing: 8
                    ) {
                        ForEach(filteredRunners) { runner in
                            StatusBarRunnerTile(
                                runner: runner,
                                runnerName: runner.localizedName(localeCode: localeCode),
                                isSelected: selectedDescriptor?.id == runner.id,
                                isHovered: hoveredRunnerID == runner.id,
                                configuration: settings.statusBarRunner,
                                reduceMotionEnabled: reduceMotionEnabled,
                                catalog: catalog,
                                onSelect: {
                                    settings.statusBarRunner.runnerID = runner.id
                                },
                                onHoverChanged: { hovering in
                                    if hovering {
                                        hoveredRunnerID = runner.id
                                    } else if hoveredRunnerID == runner.id {
                                        hoveredRunnerID = nil
                                    }
                                }
                            )
                        }
                    }
                }

                Text("statusBarRunner.attribution".localized)
                    .font(.system(size: 10))
                    .foregroundStyle(theme.inkSecondary.opacity(0.8))
                    .padding(.top, 2)
            }
        }
    }
}

private struct StatusBarRunnerOffStateCard: View {
    @Environment(\.theme) private var theme

    let descriptor: StatusBarRunnerDescriptor?
    let configuration: StatusBarRunnerConfiguration
    let catalog: StatusBarRunnerCatalog

    var body: some View {
        SettingsGroup {
            VStack(alignment: .leading, spacing: 12) {
                Text("statusBarRunner.offState.hint".localized)
                    .font(.system(size: 11))
                    .foregroundStyle(theme.inkSecondary)
                    .fixedSize(horizontal: false, vertical: true)

                HStack(spacing: 12) {
                    comparisonColumn(
                        label: "statusBarRunner.offState.before".localized,
                        showsRunner: false
                    )
                    comparisonColumn(
                        label: "statusBarRunner.offState.after".localized,
                        showsRunner: true
                    )
                }
            }
            .padding(14)
        }
    }

    private func comparisonColumn(label: String, showsRunner: Bool) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(label)
                .font(.system(size: 10, weight: .medium))
                .foregroundStyle(theme.inkSecondary)

            HStack(spacing: 8) {
                Spacer(minLength: 0)
                metricsReadout
                if showsRunner {
                    runnerPill
                }
            }
            .padding(.horizontal, 12)
            .frame(maxWidth: .infinity)
            .frame(height: 32)
            .background(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(Color(red: 0.11, green: 0.12, blue: 0.14))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .stroke(Color.white.opacity(0.08), lineWidth: 0.5)
            )
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var metricsReadout: some View {
        HStack(spacing: 8) {
            Image("StatusIcon")
                .renderingMode(.template)
                .resizable()
                .scaledToFit()
                .frame(width: 13, height: 13)
                .foregroundStyle(Color.white.opacity(0.92))

            Text("CPU 18%  MEM 62%")
                .font(.system(size: 11, weight: .medium, design: .monospaced))
                .monospacedDigit()
                .foregroundStyle(Color.white.opacity(0.90))
        }
    }

    @ViewBuilder
    private var runnerPill: some View {
        if let descriptor, let thumbnail = catalog.thumbnailImage(for: descriptor) {
            let tintColor: Color = (descriptor.isTemplate && configuration.usesAccentColor)
                ? Color.accentColor
                : Color.white

            Image(nsImage: thumbnail)
                .renderingMode(descriptor.isTemplate ? .template : .original)
                .resizable()
                .interpolation(.high)
                .scaledToFit()
                .frame(height: 16)
                .foregroundStyle(tintColor)
                .scaleEffect(x: configuration.isFlippedHorizontally ? -1 : 1, y: 1)
                .padding(.horizontal, 7)
                .frame(height: 22)
                .background(
                    RoundedRectangle(cornerRadius: 5, style: .continuous)
                        .fill(Color.accentColor.opacity(0.18))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 5, style: .continuous)
                        .stroke(Color.accentColor.opacity(0.55), lineWidth: 0.75)
                )
        }
    }
}

private struct StatusBarRunnerBehaviorControls: View {
    @ObservedObject var settings: SettingsManager
    let isTemplateRunner: Bool

    var body: some View {
        SettingsGroup {
            SettingsRow("statusBarRunner.driverMetric".localized, stacksControl: true) {
                RunnerMetricPickerView(selection: $settings.statusBarRunner.driverMetric)
            }
            rowDivider()
            SettingsRow("statusBarRunner.option.slowDownUnderLoad".localized) {
                SettingsToggle(isOn: $settings.statusBarRunner.slowDownUnderLoad)
            }
            rowDivider()
            SettingsRow("statusBarRunner.option.flipHorizontally".localized) {
                SettingsToggle(isOn: $settings.statusBarRunner.isFlippedHorizontally)
            }
            rowDivider()
            SettingsRow(
                "statusBarRunner.option.useAccentColor".localized,
                subtitle: "statusBarRunner.option.useAccentColor.subtitle".localized
            ) {
                SettingsToggle(isOn: $settings.statusBarRunner.usesAccentColor)
            }
            .disabled(!isTemplateRunner)
            .opacity(isTemplateRunner ? 1 : 0.5)
        }
    }
}

private struct RunnerMetricPickerView: View {
    @Binding var selection: RunnerDriverMetric
    @Namespace private var thumbNamespace
    @State private var hoveredMetric: RunnerDriverMetric?

    private let metrics = RunnerDriverMetric.allCases

    var body: some View {
        ZStack {
            HStack(spacing: 0) {
                ForEach(0..<metrics.count, id: \.self) { index in
                    Color.clear.frame(maxWidth: .infinity)
                    if index < metrics.count - 1 {
                        Rectangle()
                            .fill(Color.primary.opacity(0.12))
                            .frame(width: 1, height: 8)
                    }
                }
            }

            HStack(spacing: 0) {
                ForEach(metrics) { metric in
                    option(metric)
                }
            }
        }
        .padding(2)
        .frame(maxWidth: .infinity, minHeight: 22, maxHeight: 22)
        .background(
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .fill(Color.primary.opacity(0.07))
        )
        .focusable(false)
    }

    private func option(_ metric: RunnerDriverMetric) -> some View {
        let isSelected = selection == metric
        let isHovered = hoveredMetric == metric
        return Button {
            withAnimation(.spring(response: 0.22, dampingFraction: 0.72)) {
                selection = metric
            }
        } label: {
            Text(metric.shortTitleKey.localized)
                .font(.system(size: 11, weight: isSelected ? .semibold : .medium))
                .foregroundStyle(
                    isSelected
                        ? Color.white
                        : (isHovered ? Color.primary : Color.secondary)
                )
                .lineLimit(1)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .padding(.horizontal, 4)
                .background {
                    if isSelected {
                        RoundedRectangle(cornerRadius: 4, style: .continuous)
                            .fill(Color.accentColor)
                            .matchedGeometryEffect(id: "runnerMetricThumb", in: thumbNamespace)
                    } else if isHovered {
                        RoundedRectangle(cornerRadius: 4, style: .continuous)
                            .fill(Color.accentColor.opacity(0.14))
                            .padding(1)
                    }
                }
                .contentShape(RoundedRectangle(cornerRadius: 4, style: .continuous))
        }
        .buttonStyle(.plain)
        .onHover { hovering in
            if hovering {
                hoveredMetric = metric
            } else if hoveredMetric == metric {
                hoveredMetric = nil
            }
        }
        .help(metric.titleKey.localized)
        .accessibilityLabel(metric.titleKey.localized)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

private struct StatusBarRunnerLiveStage: View {
    @Environment(\.theme) private var theme

    let descriptor: StatusBarRunnerDescriptor
    let runnerName: String
    let configuration: StatusBarRunnerConfiguration
    @Binding var previewLoadPercent: Double
    @Binding var stageIsDark: Bool
    let reduceMotionEnabled: Bool
    let catalog: StatusBarRunnerCatalog

    private var stageRate: RunnerPlaybackRate {
        RunnerSpeedPolicy.playbackRate(
            loadPercent: previewLoadPercent,
            slowDownUnderLoad: configuration.slowDownUnderLoad,
            reduceMotion: reduceMotionEnabled
        )
    }

    private var stageBackground: Color {
        stageIsDark
            ? Color(red: 0.11, green: 0.12, blue: 0.14)
            : Color(red: 0.94, green: 0.95, blue: 0.97)
    }

    private var stageInk: Color {
        stageIsDark ? Color.white : Color(red: 0.10, green: 0.11, blue: 0.13)
    }

    private var stageMetaInk: Color {
        stageIsDark ? Color.white.opacity(0.70) : Color.black.opacity(0.58)
    }

    private var stageTintColor: Color {
        if descriptor.isTemplate && configuration.usesAccentColor {
            return Color.accentColor
        }
        return stageInk
    }

    private var stageMetaLine: String {
        let frames = "statusBarRunner.stage.framesCount".localized(descriptor.playbackFrameCount)
        return "\(runnerName) · \(frames) · \(descriptor.author)"
    }

    var body: some View {
        VStack(spacing: 0) {
            stageSurface
            Divider()
            sliderBar
        }
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(theme.usesVibrantSurfaces ? Color(nsColor: .controlBackgroundColor) : theme.surfaceFill)
                .shadow(color: Color.black.opacity(theme.surfaceShadowOpacity * 0.7), radius: 1.5, y: 0.5)
        )
        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .stroke(theme.surfaceStroke)
        )
    }

    private var stageSurface: some View {
        ZStack {
            stageBackground

            VStack(spacing: 0) {
                HStack(spacing: 8) {
                    Text(stageMetaLine)
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(stageMetaInk)
                        .lineLimit(1)
                        .truncationMode(.tail)

                    Spacer(minLength: 8)
                    appearanceToggle
                }
                .padding(.horizontal, 12)
                .padding(.top, 10)

                Spacer(minLength: 0)

                runwayPill

                Spacer(minLength: 0)
            }
        }
        .frame(height: 136)
        .animation(.easeInOut(duration: 0.18), value: stageIsDark)
    }

    private var appearanceToggle: some View {
        HStack(spacing: 1) {
            appearanceButton(
                symbol: "sun.max",
                isActive: !stageIsDark,
                helpKey: "statusBarRunner.stage.previewLight"
            ) {
                stageIsDark = false
            }
            appearanceButton(
                symbol: "moon.fill",
                isActive: stageIsDark,
                helpKey: "statusBarRunner.stage.previewDark"
            ) {
                stageIsDark = true
            }
        }
        .padding(2)
        .background(
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .fill(stageIsDark ? Color.white.opacity(0.08) : Color.black.opacity(0.06))
        )
    }

    private func appearanceButton(
        symbol: String,
        isActive: Bool,
        helpKey: String,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 10, weight: .medium))
                .foregroundStyle(
                    isActive
                        ? (stageIsDark ? Color.white : Color.primary)
                        : stageMetaInk.opacity(0.75)
                )
                .frame(width: 22, height: 18)
                .background(
                    RoundedRectangle(cornerRadius: 4, style: .continuous)
                        .fill(
                            isActive
                                ? (stageIsDark ? Color.white.opacity(0.16) : Color.white)
                                : Color.clear
                        )
                )
                .contentShape(RoundedRectangle(cornerRadius: 4, style: .continuous))
        }
        .buttonStyle(.plain)
        .help(helpKey.localized)
        .accessibilityLabel(helpKey.localized)
        .accessibilityAddTraits(isActive ? .isSelected : [])
    }

    private var runwayPill: some View {
        let spriteWidth = max(descriptor.pointWidth * 2.0, 48)
        let spriteHeight = descriptor.pointHeight * 2.0
        return StatusBarRunnerStageCanvas(
            descriptor: descriptor,
            speed: stageRate.layerSpeed,
            tintColor: stageTintColor,
            isFlippedHorizontally: configuration.isFlippedHorizontally,
            scaleFactor: 2.0,
            catalog: catalog
        )
        .frame(width: spriteWidth, height: spriteHeight)
        .padding(.horizontal, 22)
        .padding(.vertical, 10)
        .background(
            Capsule()
                .fill(stageIsDark ? Color.white.opacity(0.06) : Color.black.opacity(0.05))
        )
        .overlay(
            Capsule()
                .stroke(stageIsDark ? Color.white.opacity(0.10) : Color.black.opacity(0.08), lineWidth: 0.5)
        )
    }

    private var sliderBar: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Text("statusBarRunner.stage.testLoad".localized)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(theme.inkSecondary)

                Spacer(minLength: 8)

                if reduceMotionEnabled {
                    Text("statusBarRunner.stage.reduceMotionPaused".localized)
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(theme.signalWarn)
                } else {
                    Text(
                        "\(Int(previewLoadPercent.rounded()))% · "
                            + String(format: "%.1f FPS", stageRate.framesPerSecond)
                    )
                    .font(.system(size: 11, weight: .medium, design: .monospaced))
                    .monospacedDigit()
                    .foregroundStyle(theme.inkSecondary)
                }
            }

            Slider(value: $previewLoadPercent, in: 0...100, step: 1)
                .controlSize(.small)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
    }
}

private struct StatusBarRunnerCatalogToolbar: View {
    @Environment(\.theme) private var theme

    @Binding var searchText: String
    @Binding var selectedFilter: RunnerFilterCategory
    let runners: [StatusBarRunnerDescriptor]

    var body: some View {
        HStack(spacing: 10) {
            searchField
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    ForEach(RunnerFilterCategory.allCases) { category in
                        filterChip(category)
                    }
                }
            }
        }
    }

    private var searchField: some View {
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(theme.inkSecondary)

            TextField("statusBarRunner.search.placeholder".localized, text: $searchText)
                .textFieldStyle(.plain)
                .font(.system(size: 12))
                .foregroundStyle(theme.inkPrimary)

            if !searchText.isEmpty {
                Button {
                    searchText = ""
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 11))
                        .foregroundStyle(theme.inkSecondary)
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 9)
        .frame(width: 210, height: 28)
        .background(
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .fill(theme.usesVibrantSurfaces ? Color(nsColor: .controlBackgroundColor) : theme.surfaceFill)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .stroke(theme.surfaceStroke, lineWidth: 1)
        )
    }

    private func filterChip(_ category: RunnerFilterCategory) -> some View {
        let isSelected = selectedFilter == category
        let count = runners.filter { $0.matches(filter: category) }.count
        return Button {
            selectedFilter = category
        } label: {
            HStack(spacing: 4) {
                Text(category.titleKey.localized)
                    .font(.system(size: 11, weight: isSelected ? .semibold : .medium))
                Text("\(count)")
                    .font(.system(size: 10, weight: .medium, design: .monospaced))
                    .opacity(isSelected ? 0.88 : 0.65)
            }
            .foregroundStyle(isSelected ? Color.white : theme.inkSecondary)
            .padding(.horizontal, 9)
            .frame(height: 26)
            .background(
                Capsule()
                    .fill(isSelected ? Color.accentColor : Color.primary.opacity(0.05))
            )
            .overlay(
                Capsule()
                    .stroke(isSelected ? Color.clear : Color.primary.opacity(0.08), lineWidth: 0.5)
            )
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

private struct StatusBarRunnerTile: View {
    @Environment(\.theme) private var theme

    let runner: StatusBarRunnerDescriptor
    let runnerName: String
    let isSelected: Bool
    let isHovered: Bool
    let configuration: StatusBarRunnerConfiguration
    let reduceMotionEnabled: Bool
    let catalog: StatusBarRunnerCatalog
    let onSelect: () -> Void
    let onHoverChanged: (Bool) -> Void

    private var tileTintColor: Color {
        if runner.isTemplate && configuration.usesAccentColor {
            return Color.accentColor
        }
        return theme.inkPrimary
    }

    private var showsLiveHoverPreview: Bool {
        isHovered && !reduceMotionEnabled
    }

    var body: some View {
        Button(action: onSelect) {
            ZStack(alignment: .topTrailing) {
                VStack(spacing: 5) {
                    spritePreview
                        .frame(height: 18)

                    Text(runnerName)
                        .font(.system(size: 11, weight: isSelected ? .semibold : .regular))
                        .foregroundStyle(isSelected ? theme.inkPrimary : theme.inkSecondary)
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
                .padding(.horizontal, 6)
                .frame(maxWidth: .infinity, maxHeight: .infinity)

                if isHovered {
                    Circle()
                        .fill(theme.signalGood)
                        .frame(width: 5, height: 5)
                        .padding(6)
                }
            }
            .frame(maxWidth: .infinity)
            .frame(height: 60)
            .background(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(tileFillColor)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .stroke(
                        isSelected ? Color.accentColor : Color.primary.opacity(0.09),
                        lineWidth: isSelected ? 1.5 : 0.5
                    )
            )
            .contentShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        }
        .buttonStyle(.plain)
        .onHover(perform: onHoverChanged)
        .help("\(runnerName) · \(runner.author)")
        .accessibilityLabel(runnerName)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    private var tileFillColor: Color {
        if isSelected {
            return Color.accentColor.opacity(0.06)
        }
        return isHovered ? Color.primary.opacity(0.03) : Color.clear
    }

    @ViewBuilder
    private var spritePreview: some View {
        if showsLiveHoverPreview {
            StatusBarRunnerStageCanvas(
                descriptor: runner,
                speed: 4.0,
                tintColor: tileTintColor,
                isFlippedHorizontally: configuration.isFlippedHorizontally,
                scaleFactor: 1.0,
                catalog: catalog
            )
            .frame(width: runner.pointWidth, height: runner.pointHeight)
        } else if let thumbnail = catalog.thumbnailImage(for: runner) {
            Image(nsImage: thumbnail)
                .renderingMode(runner.isTemplate ? .template : .original)
                .resizable()
                .interpolation(.high)
                .scaledToFit()
                .frame(height: runner.pointHeight)
                .foregroundStyle(tileTintColor)
                .scaleEffect(x: configuration.isFlippedHorizontally ? -1 : 1, y: 1)
        } else {
            Color.clear
        }
    }
}
