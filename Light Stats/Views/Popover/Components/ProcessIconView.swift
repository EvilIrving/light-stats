import AppKit
import SwiftUI

struct ProcessIconView: View {
    private static let bundleIconCache: NSCache<NSString, NSImage> = {
        let cache = NSCache<NSString, NSImage>()
        cache.countLimit = 96
        return cache
    }()

    @Environment(\.theme) private var theme

    let token: ProcessIconToken
    var size: CGFloat = 14

    var body: some View {
        switch token {
        case .appBundle(let path):
            if let nsImage = Self.bundleIcon(for: path) {
                Image(nsImage: nsImage)
                    .resizable()
                    .interpolation(.high)
                    .scaledToFit()
                    .frame(width: size, height: size)
            } else {
                systemSymbolImage("app")
            }

        case .assetLogo(let name):
            Image(name)
                .resizable()
                .interpolation(.high)
                .scaledToFit()
                .frame(width: size, height: size)
                .clipShape(RoundedRectangle(cornerRadius: size * 0.22, style: .continuous))

        case .monogram(let text, let palette):
            let paletteColor = Self.color(for: palette)
            let shape = RoundedRectangle(cornerRadius: size * 0.24, style: .continuous)
            ZStack {
                shape
                    .fill(paletteColor.opacity(0.20))
                shape
                    .strokeBorder(paletteColor.opacity(0.45), lineWidth: 0.6)
                Text(text)
                    .font(.system(size: max(7, size * 0.50), weight: .bold, design: .rounded))
                    .foregroundStyle(paletteColor)
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
            }
            .frame(width: size, height: size)

        case .systemSymbol(let name):
            systemSymbolImage(name)
        }
    }

    private func systemSymbolImage(_ name: String) -> some View {
        Image(systemName: name)
            .font(.system(size: size * 0.78, weight: .medium))
            .foregroundStyle(theme.metricIcon)
            .frame(width: size, height: size)
    }

    private static func bundleIcon(for path: String) -> NSImage? {
        guard !path.isEmpty else { return nil }
        let key = path as NSString
        if let cached = bundleIconCache.object(forKey: key) {
            return cached
        }
        guard FileManager.default.fileExists(atPath: path),
              let decoded = StandaloneBitmap.decodeBundleIcon(
                  bundlePath: path,
                  pointSize: NSSize(width: 16, height: 16),
                  scale: 2
              ) else {
            return nil
        }
        bundleIconCache.setObject(decoded, forKey: key)
        return decoded
    }

    private static func color(for palette: ProcessIconToken.BrandPalette) -> Color {
        switch palette {
        case .node:
            return Color(red: 0.30, green: 0.78, blue: 0.42)
        case .bun:
            return Color(red: 0.96, green: 0.76, blue: 0.46)
        case .deno:
            return Color(red: 0.34, green: 0.80, blue: 0.84)
        case .python:
            return Color(red: 0.32, green: 0.64, blue: 0.95)
        case .golang:
            return Color(red: 0.24, green: 0.76, blue: 0.88)
        case .rust:
            return Color(red: 0.90, green: 0.50, blue: 0.30)
        case .git:
            return Color(red: 0.94, green: 0.40, blue: 0.32)
        case .docker:
            return Color(red: 0.22, green: 0.60, blue: 0.96)
        case .java:
            return Color(red: 0.94, green: 0.62, blue: 0.24)
        case .ruby:
            return Color(red: 0.90, green: 0.32, blue: 0.40)
        }
    }
}
