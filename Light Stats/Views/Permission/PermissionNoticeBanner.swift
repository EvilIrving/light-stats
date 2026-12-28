//
//  PermissionNoticeBanner.swift
//  Light Stats
//

import SwiftUI

/// Shared inline permission notice shown in Settings when a feature needs a macOS grant.
///
/// Replaces scattered modal alerts and duplicated orange boxes with one surface that always
/// supplies the clicked button's screen rectangle as the guide card's flight anchor.
struct PermissionNoticeBanner: View {

    @Environment(\.theme) private var theme

    let pane: PermissionPane
    let title: String
    let message: String
    var systemImage: String = "lock.fill"
    var actionTitle: String = "cleaning.permission.openSettings".localized
    var secondaryActionTitle: String?
    var onSecondaryAction: (() -> Void)?

    @State private var anchorFrame: CGRect = .zero

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: systemImage)
                .foregroundStyle(theme.signalWarn)
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(theme.inkPrimary)
                Text(message)
                    .font(.system(size: 11))
                    .foregroundStyle(theme.inkSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 8)
            if let secondaryActionTitle, let onSecondaryAction {
                Button(secondaryActionTitle, action: onSecondaryAction)
                    .controlSize(.small)
            }
            Button(actionTitle) {
                PermissionGuideCenter.shared.present(
                    pane: pane,
                    anchor: anchorFrame.isEmpty ? nil : anchorFrame
                )
            }
            .controlSize(.small)
            .permissionGuideAnchor { anchorFrame = $0 }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(theme.signalWarn.opacity(0.12))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .stroke(theme.signalWarn.opacity(0.28))
        )
    }
}
