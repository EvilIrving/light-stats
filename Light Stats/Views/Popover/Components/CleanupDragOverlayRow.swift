//
//  CleanupDragOverlayRow.swift
//  Light Stats
//
//  Floating lifted row rendered while dragging an app into or out of the Cleanup pinned group,
//  plus frame preference keys shared between CleanupTabView and AppCardView.
//

import SwiftUI

@MainActor
enum CleanupExpandMotion {
    static var animation: Animation? {
        animation(reduceMotion: ReduceMotionPreference.isEnabled)
    }

    nonisolated static func animation(reduceMotion: Bool) -> Animation? {
        reduceMotion ? nil : .spring(response: 0.30, dampingFraction: 0.80)
    }

    static var disclosureTransition: AnyTransition {
        ReduceMotionPreference.isEnabled
            ? .identity
            : .opacity.combined(with: .move(edge: .top))
    }

    nonisolated static func shouldPurgeCollapsedMembers(
        isExpanded: Bool,
        currentRevision: UInt64,
        completedRevision: UInt64
    ) -> Bool {
        !isExpanded && currentRevision == completedRevision
    }
}

struct CleanupRowFramesPreferenceKey: PreferenceKey {
    static let defaultValue: [pid_t: CGRect] = [:]

    static func reduce(value: inout [pid_t: CGRect], nextValue: () -> [pid_t: CGRect]) {
        value.merge(nextValue(), uniquingKeysWith: { _, latest in latest })
    }
}

struct CleanupPinnedHeaderFramePreferenceKey: PreferenceKey {
    static let defaultValue: CGRect = .zero

    static func reduce(value: inout CGRect, nextValue: () -> CGRect) {
        let next = nextValue()
        if !next.isEmpty {
            value = next
        }
    }
}

struct CleanupPinnedSectionFramePreferenceKey: PreferenceKey {
    static let defaultValue: CGRect = .zero

    static func reduce(value: inout CGRect, nextValue: () -> CGRect) {
        let next = nextValue()
        if !next.isEmpty {
            value = next
        }
    }
}

/// Lifted row ghost aligned with `AppCardView.mainRow` geometry.
/// Uses theme hover wash + hairline stroke (never an opaque Bento plate) with elevation shadow.
struct CleanupDragOverlayRow: View {
    @Environment(\.theme) private var theme

    let app: RunningApp
    let liftProgress: Double
    let isDropTargeted: Bool

    private var borderColor: Color {
        if isDropTargeted {
            return theme.accent.opacity(0.60 * liftProgress)
        }
        return theme.surfaceStroke.opacity(0.55 * liftProgress)
    }

    var body: some View {
        HStack(spacing: 10) {
            HStack(spacing: 5) {
                Color.clear
                    .frame(width: 10, height: 10)

                Image(nsImage: app.icon)
                    .resizable()
                    .scaledToFit()
                    .frame(width: 22, height: 22)
            }
            .padding(.vertical, 2)

            Text(app.displayName)
                .font(theme.chromeStyle.compactValueFont)
                .foregroundStyle(theme.inkPrimary)
                .lineLimit(1)

            Spacer(minLength: 8)

            Text(app.memoryFormatted)
                .font(theme.chromeStyle.compactValueFont)
                .foregroundStyle(theme.inkSecondary)

            Image(systemName: isDropTargeted ? "pin.fill" : "line.3.horizontal")
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(isDropTargeted ? theme.accent : theme.inkFaint)
                .frame(width: 42, height: 20, alignment: .trailing)
        }
        .padding(.horizontal, 6)
        .padding(.vertical, 6)
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(theme.rowHoverFill.opacity(0.75 * liftProgress))
                .overlay(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .stroke(borderColor, lineWidth: isDropTargeted ? 1.0 : 0.75)
                )
        )
        .shadow(
            color: Color.black.opacity(0.20 * liftProgress),
            radius: 14 * liftProgress,
            x: 0,
            y: 7 * liftProgress
        )
    }
}
