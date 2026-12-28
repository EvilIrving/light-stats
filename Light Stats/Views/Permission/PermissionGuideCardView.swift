//
//  PermissionGuideCardView.swift
//  Light Stats
//

import SwiftUI

/// The guide card: an arrow pointing at the list, a title naming the permission, one instruction,
/// and the icon to drag.
struct PermissionGuideCardView: View {

    /// The drawn card. The flight interpolates this rectangle, so it is also the panel's content
    /// size minus `chromeInset` on each side.
    static let cardSize = CGSize(width: 468, height: 104)

    /// Margin between the card and the panel's frame, where the shadow is drawn.
    ///
    /// A window clips its own content to its own frame, so a shadow with no margin around it is cut
    /// off at the edge — which reads as a hard border, not as depth.
    static let chromeInset: CGFloat = 22

    let state: PermissionGuideCardState
    @State private var isNudging = false

    var body: some View {
        row
            .opacity(state.contentOpacity)
            .padding(.leading, 18)
            .padding(.trailing, 20)
            .frame(width: Self.cardSize.width, height: Self.cardSize.height, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: state.cornerRadius, style: .continuous)
                    .fill(.regularMaterial)
            )
            .overlay(
                RoundedRectangle(cornerRadius: state.cornerRadius, style: .continuous)
                    .strokeBorder(Color.primary.opacity(0.12))
            )
            // Notification-style close button straddling the top-left corner, clear of the drag
            // icon on the trailing edge.
            .overlay(alignment: .topLeading) {
                if state.phase != .granted {
                    closeButton
                        .opacity(state.contentOpacity)
                        .offset(x: -7, y: -7)
                }
            }
            // Two passes only: a wide soft one for height, a tight one to sit the card on the
            // window behind it. `.compositingGroup` keeps them from doubling at the corners.
            .compositingGroup()
            .shadow(color: .black.opacity(0.22 * state.shadowOpacity), radius: 15, y: -6)
            .shadow(color: .black.opacity(0.18 * state.shadowOpacity), radius: 2, y: 0)
            .padding(Self.chromeInset)
    }

    private var row: some View {
        HStack(spacing: 14) {
            leadingBadge

            VStack(alignment: .leading, spacing: 3) {
                Text(title)
                    .font(.system(size: 13, weight: .semibold))
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)
                if let instruction {
                    Text(instruction)
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                        .transition(.opacity)
                }
            }

            Spacer(minLength: 8)

            trailing
        }
        .animation(.spring(duration: 0.32, bounce: 0.08), value: state.phase)
    }

    private var closeButton: some View {
        Button(action: state.onBack) {
            Image(systemName: "xmark")
                .font(.system(size: 8, weight: .bold))
                .foregroundStyle(.secondary)
                .frame(width: 20, height: 20)
                .background(Circle().fill(.regularMaterial))
                .overlay(Circle().strokeBorder(Color.primary.opacity(0.14)))
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("permission.guide.close".localized)
    }

    @ViewBuilder
    private var leadingBadge: some View {
        switch state.phase {
        case .granted:
            PermissionGuideBadge(systemName: "checkmark", tint: .green)
                .transition(.scale(scale: 0.75).combined(with: .opacity))
        case .relaunchRequired:
            PermissionGuideBadge(systemName: "arrow.clockwise", tint: .accentColor)
        case .guiding:
            PermissionGuideBadge(systemName: glyph, tint: .accentColor)
                .offset(nudgeOffset)
                .onChange(of: state.hasArrived, initial: true) { _, arrived in
                    guard arrived, !isNudging, !ReduceMotionPreference.isEnabled else { return }
                    withAnimation(.easeInOut(duration: 0.45).repeatCount(5, autoreverses: true)) {
                        isNudging = true
                    }
                }
        }
    }

    /// A few short pushes towards the list once the card docks, so the eye follows the arrow.
    private var nudgeOffset: CGSize {
        guard isNudging else { return .zero }
        let distance: CGFloat = 3
        switch state.side {
        case .below: return CGSize(width: 0, height: -distance)
        case .above: return CGSize(width: 0, height: distance)
        case .left: return CGSize(width: distance, height: 0)
        case .right: return CGSize(width: -distance, height: 0)
        }
    }

    @ViewBuilder
    private var trailing: some View {
        switch state.phase {
        case .granted:
            EmptyView()
        case .guiding:
            if state.pane.action.usesDraggableAppIcon {
                if let url = state.dropBundleURL {
                    DragAppIconView(url: url)
                        .frame(width: 48, height: 48)
                        .padding(8)
                        .background(dragWell)
                        .accessibilityLabel("permission.guide.dragIcon".localized)
                } else {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.system(size: 22))
                        .foregroundStyle(.orange)
                        .frame(width: 64, height: 64)
                }
            } else {
                PermissionExtensionSwitchGlyph(hasArrived: state.hasArrived)
                    .frame(width: 64, height: 64)
                    .accessibilityLabel("permission.guide.toggleSwitch".localized)
            }
        case .relaunchRequired:
            Button("settings.snap.screenRecording.relaunch".localized, action: state.onRelaunch)
                .buttonStyle(.borderedProminent)
                .controlSize(.regular)
        }
    }

    /// Dashed tray under the icon: reads as "pick this up" without a label saying so.
    private var dragWell: some View {
        RoundedRectangle(cornerRadius: 14, style: .continuous)
            .fill(Color.accentColor.opacity(0.07))
            .overlay(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .strokeBorder(Color.accentColor.opacity(0.45), style: StrokeStyle(lineWidth: 1, dash: [4, 3]))
            )
    }

    /// Which way the list lies from the card.
    private var glyph: String {
        switch state.side {
        case .below: return "arrow.up"
        case .above: return "arrow.down"
        case .left: return "arrow.right"
        case .right: return "arrow.left"
        }
    }

    private var title: String {
        let paneName = state.pane.displayNameKey.localized
        switch state.phase {
        case .granted:
            return state.pane.action.grantedKey.localized(paneName)
        case .relaunchRequired:
            return "permission.guide.relaunch.title".localized
        case .guiding:
            return state.pane.action.titleKey.localized(paneName)
        }
    }

    private var instruction: String? {
        switch state.phase {
        case .granted:
            return nil
        case .relaunchRequired:
            return "permission.guide.relaunchRequired".localized
        case .guiding:
            if state.pane.action.usesDraggableAppIcon, state.dropBundleURL == nil {
                return "permission.guide.bundleUnavailable".localized
            }
            return state.side.instructionKey(for: state.pane.action).localized(state.appName)
        }
    }
}

/// Round tinted badge carrying the card's leading symbol.
private struct PermissionGuideBadge: View {

    let systemName: String
    let tint: Color

    var body: some View {
        Image(systemName: systemName)
            .font(.system(size: 15, weight: .bold))
            .foregroundStyle(tint)
            .frame(width: 36, height: 36)
            .background(Circle().fill(tint.opacity(0.15)))
    }
}

/// Compact macOS-style switch hint that performs one calm OFF → ON demonstration after the card
/// docks, then stays ON so the target state is unmistakable without peripheral distraction.
private struct PermissionExtensionSwitchGlyph: View {

    let hasArrived: Bool
    @State private var isOn = false

    var body: some View {
        ZStack(alignment: isOn ? .trailing : .leading) {
            Capsule(style: .continuous)
                .fill(isOn ? Color.accentColor : Color.primary.opacity(0.18))
                .frame(width: 44, height: 26)
            Circle()
                .fill(Color.white)
                .shadow(color: .black.opacity(0.18), radius: 2, y: 1)
                .frame(width: 22, height: 22)
                .padding(2)
        }
        .onChange(of: hasArrived, initial: true) { _, arrived in
            guard arrived, !isOn else { return }
            if ReduceMotionPreference.isEnabled {
                isOn = true
                return
            }
            Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(220))
                withAnimation(.spring(duration: 0.42, bounce: 0.08)) {
                    isOn = true
                }
            }
        }
    }
}
