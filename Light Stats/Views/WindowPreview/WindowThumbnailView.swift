//
//  WindowThumbnailView.swift
//  Light Stats
//

import AppKit
import SwiftUI

/// Renders a window's Retina thumbnail immediately from the synchronous mirror when cached,
/// refreshing stale pixels in place without ever flashing back to an empty placeholder.
struct WindowThumbnailView: View {

    let windowID: CGWindowID?
    let size: CGSize
    let title: String
    let bundleIdentifier: String?
    let service: WindowThumbnailService?

    @State private var liveImage: CGImage?
    @State private var loadedWindowID: CGWindowID?
    @State private var captureFailed = false

    private static let retinaScale: CGFloat = 2

    private var activeImage: CGImage? {
        if loadedWindowID == windowID, let liveImage {
            return liveImage
        }
        guard let service, let windowID else { return nil }
        return service.cachedThumbnail(for: windowID)
    }

    var body: some View {
        ZStack {
            if let image = activeImage {
                Color.black.opacity(0.22)
                Image(decorative: image, scale: Self.retinaScale, orientation: .up)
                    .resizable()
                    .interpolation(.high)
                    .scaledToFit()
            } else {
                standIn
            }
        }
        .frame(width: size.width, height: size.height)
        .clipped()
        .task(id: requestKey) {
            await load()
        }
    }

    private var pixelRequestWidth: CGFloat {
        size.width * Self.retinaScale
    }

    private var requestKey: String {
        guard let windowID else { return "none" }
        return "\(windowID)-\(Int(pixelRequestWidth))-\(service != nil)"
    }

    private var standIn: some View {
        ZStack {
            Color.white.opacity(0.045)
            if let icon = Self.cachedAppIcon(bundleIdentifier: bundleIdentifier) {
                Image(nsImage: icon)
                    .resizable()
                    .scaledToFit()
                    .frame(width: glyphSize, height: glyphSize)
            } else {
                Image(systemName: "macwindow")
                    .font(.system(size: glyphSize * 0.8, weight: .light))
                    .foregroundStyle(.white.opacity(0.28))
            }
        }
        .overlay(alignment: .bottomTrailing) {
            if captureFailed {
                Image(systemName: "eye.slash")
                    .font(.system(size: 9, weight: .medium))
                    .foregroundStyle(.white.opacity(0.5))
                    .padding(6)
                    .accessibilityLabel("settings.snap.screenRecording.needed".localized)
            }
        }
    }

    private var glyphSize: CGFloat {
        min(max(min(size.width, size.height) * 0.28, 20), 44)
    }

    static func cachedAppIcon(bundleIdentifier: String?) -> NSImage? {
        guard let bundleIdentifier else { return nil }
        if let cached = iconCache.object(forKey: bundleIdentifier as NSString) { return cached }
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleIdentifier) else { return nil }
        let icon = StandaloneBitmap.decodeBundleIcon(
            bundlePath: url.path,
            pointSize: NSSize(width: 40, height: 40),
            scale: 2
        ) ?? NSWorkspace.shared.icon(forFile: url.path)
        iconCache.setObject(icon, forKey: bundleIdentifier as NSString)
        return icon
    }

    private static let iconCache: NSCache<NSString, NSImage> = {
        let cache = NSCache<NSString, NSImage>()
        cache.countLimit = 32
        return cache
    }()

    static func clearIconCache() {
        iconCache.removeAllObjects()
    }

    private func load() async {
        if loadedWindowID != windowID {
            liveImage = nil
            loadedWindowID = windowID
            captureFailed = false
        }
        guard let service, let windowID else { return }

        let targetPixels = WindowThumbnailService.pixelWidth(for: pixelRequestWidth)
        if let cached = service.cachedThumbnail(for: windowID),
           service.hasFreshThumbnail(for: windowID, pixelWidth: targetPixels) {
            liveImage = cached
            captureFailed = false
            return
        }

        let hadImmediateImage = activeImage != nil
        let captured = await service.thumbnail(for: windowID, width: pixelRequestWidth, title: title)
        guard !Task.isCancelled else { return }
        loadedWindowID = windowID
        if let captured {
            if hadImmediateImage {
                liveImage = captured
            } else {
                withAnimation(.easeOut(duration: 0.10)) {
                    liveImage = captured
                }
            }
            captureFailed = false
        } else if !hadImmediateImage {
            captureFailed = true
        }
    }
}
