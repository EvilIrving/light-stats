//
//  TabButton.swift
//  Light Stats
//
//  Created on 2024/12/24.
//

import SwiftUI

struct TabButton: View {
    struct BoundsPreferenceKey: PreferenceKey {
        static let defaultValue: [Int: Anchor<CGRect>] = [:]

        static func reduce(
            value: inout [Int: Anchor<CGRect>],
            nextValue: () -> [Int: Anchor<CGRect>]
        ) {
            value.merge(nextValue()) { _, latest in latest }
        }
    }

    struct SelectionPill: View {
        @Environment(\.theme) private var theme

        var body: some View {
            let style = theme.chromeStyle
            RoundedRectangle(cornerRadius: style.tabCornerRadius, style: .continuous)
                .fill(theme.tabSelectedFill)
                .overlay(alignment: .bottom) {
                    if style.usesNeonTreatment {
                        Capsule()
                            .fill(theme.accent.opacity(0.62))
                            .frame(height: 1)
                            .padding(.horizontal, 16)
                            .padding(.bottom, 1)
                    } else if style.usesNightBarTreatment {
                        Capsule()
                            .fill(LinearGradient(
                                colors: [theme.signalAccent, theme.signalGood],
                                startPoint: .leading,
                                endPoint: .trailing
                            ))
                            .frame(height: 2)
                            .padding(.horizontal, 12)
                            .shadow(color: theme.signalAccent.opacity(0.70), radius: 3)
                    }
                }
                .overlay {
                    if style.usesNeonTreatment {
                        RoundedRectangle(cornerRadius: style.tabCornerRadius, style: .continuous)
                            .stroke(
                                theme.surfaceStroke.opacity(0.48),
                                lineWidth: style.surfaceStrokeWidth
                            )
                    } else if style.usesNightBarTreatment {
                        RoundedRectangle(cornerRadius: style.tabCornerRadius, style: .continuous)
                            .stroke(
                                LinearGradient(
                                    colors: [
                                        theme.signalAccent.opacity(0.62),
                                        theme.signalGood.opacity(0.32)
                                    ],
                                    startPoint: .leading,
                                    endPoint: .trailing
                                ),
                                lineWidth: style.surfaceStrokeWidth
                            )
                    }
                }
        }
    }

    @Environment(\.theme) private var theme

    let tabIndex: Int
    let title: String
    let isSelected: Bool
    let action: () -> Void

    var body: some View {
        let style = theme.chromeStyle
        let tracking: CGFloat = style.usesNeonTreatment ? 0.65 : style.usesNightBarTreatment ? 0.18 : 0
        let textCase: Text.Case? = style.usesNeonTreatment ? .uppercase : nil
        Button(action: action) {
            Text(title)
                .font(style.tabFont(isSelected: true))
                .tracking(tracking)
                .textCase(textCase)
                .hidden()
                .overlay {
                    Text(title)
                        .font(style.tabFont(isSelected: isSelected))
                        .tracking(tracking)
                        .textCase(textCase)
                        .foregroundStyle(isSelected ? theme.inkPrimary : theme.inkSecondary)
                        .shadow(
                            color: isSelected && style.usesIlluminatedTreatment
                                ? theme.accent.opacity(style.usesNightBarTreatment ? 0.56 : 0.72)
                                : .clear,
                            radius: style.textGlowRadius
                        )
                        .animation(nil, value: isSelected)
                }
                .padding(.horizontal, style.tabHorizontalPadding)
                .padding(.vertical, style.tabVerticalPadding)
                .contentShape(RoundedRectangle(cornerRadius: style.tabCornerRadius, style: .continuous))
        }
        .buttonStyle(.plain)
        .anchorPreference(key: BoundsPreferenceKey.self, value: .bounds) { [tabIndex: $0] }
    }
}
