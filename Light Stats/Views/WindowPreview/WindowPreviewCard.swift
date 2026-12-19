//
//  WindowPreviewCard.swift
//  Light Stats
//

import AppKit
import SwiftUI

/// Windows-style window tile shared by the full-window grid switcher and Dock hover preview:
/// compact header bar on top (app icon + window title + optional minimized badge) over a crisp
/// inset window preview frame, with instantaneous selection highlighting.
struct WindowPreviewCard: View {

    let item: WindowPreviewItem
    let size: CGSize
    var isSelected: Bool = false
    var isHovered: Bool = false
    var showsAppName: Bool = false
    let thumbnailService: WindowThumbnailService?

    private static let outerCornerRadius: CGFloat = 12
    private static let innerCornerRadius: CGFloat = 7
    private static let headerHeight: CGFloat = AppSwitcherGridLayout.headerHeight
    private static let inset: CGFloat = AppSwitcherGridLayout.thumbnailInset

    private var viewportSize: CGSize {
        CGSize(
            width: max(size.width - Self.inset * 2, 1),
            height: max(size.height - Self.headerHeight - Self.inset, 1)
        )
    }

    private var headerTitle: String {
        let trimmedTitle = item.title.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedApp = item.appName.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmedTitle.isEmpty {
            return trimmedApp.isEmpty ? "window.list.untitled".localized : trimmedApp
        }
        if showsAppName, !trimmedApp.isEmpty, trimmedTitle.caseInsensitiveCompare(trimmedApp) != .orderedSame {
            return "\(trimmedApp) — \(trimmedTitle)"
        }
        return trimmedTitle
    }

    var body: some View {
        VStack(spacing: 0) {
            headerBar
            thumbnailViewport
                .padding(.horizontal, Self.inset)
                .padding(.bottom, Self.inset)
        }
        .frame(width: size.width, height: size.height)
        .background(
            RoundedRectangle(cornerRadius: Self.outerCornerRadius, style: .continuous)
                .fill(backgroundFill)
        )
        .overlay(
            RoundedRectangle(cornerRadius: Self.outerCornerRadius, style: .continuous)
                .strokeBorder(borderColor, lineWidth: isSelected ? 2 : 0.75)
        )
        .clipShape(RoundedRectangle(cornerRadius: Self.outerCornerRadius, style: .continuous))
    }

    private var backgroundFill: Color {
        if isSelected {
            return Color.white.opacity(0.18)
        }
        if isHovered {
            return Color.white.opacity(0.10)
        }
        return Color.white.opacity(0.05)
    }

    private var borderColor: Color {
        if isSelected {
            return Color.white.opacity(0.92)
        }
        if isHovered {
            return Color.white.opacity(0.28)
        }
        return Color.white.opacity(0.10)
    }

    private var headerBar: some View {
        HStack(spacing: 6) {
            appGlyph
            Text(headerTitle)
                .font(.system(size: 11.5, weight: isSelected ? .semibold : .medium))
                .foregroundStyle(.white.opacity(isSelected ? 0.98 : 0.86))
                .lineLimit(1)
                .truncationMode(.tail)
            Spacer(minLength: 0)
            if item.isMinimized {
                Text("window.preview.minimized".localized)
                    .font(.system(size: 9, weight: .medium))
                    .foregroundStyle(.white.opacity(0.78))
                    .padding(.horizontal, 5)
                    .padding(.vertical, 2)
                    .background(Capsule().fill(Color.white.opacity(0.14)))
            }
        }
        .padding(.horizontal, 9)
        .frame(height: Self.headerHeight)
    }

    @ViewBuilder
    private var appGlyph: some View {
        if let icon = WindowThumbnailView.cachedAppIcon(bundleIdentifier: item.bundleIdentifier) {
            Image(nsImage: icon)
                .resizable()
                .interpolation(.high)
                .scaledToFit()
                .frame(width: 15, height: 15)
        } else {
            Image(systemName: "macwindow")
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(.white.opacity(0.65))
                .frame(width: 15, height: 15)
        }
    }

    private var thumbnailViewport: some View {
        WindowThumbnailView(
            windowID: item.windowID,
            size: viewportSize,
            title: item.title,
            bundleIdentifier: item.bundleIdentifier,
            service: thumbnailService
        )
        .clipShape(RoundedRectangle(cornerRadius: Self.innerCornerRadius, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: Self.innerCornerRadius, style: .continuous)
                .strokeBorder(Color.white.opacity(0.08), lineWidth: 0.5)
        )
    }
}
