//
//  StandaloneBitmap.swift
//  Light Stats
//
//  Copies decoded or cropped images into tight standalone RGBA8 buffers so
//  sub-image crops and ImageIO readers never pin full sprite sheets in memory.
//

import AppKit
import CoreGraphics
import Foundation
import ImageIO

nonisolated enum StandaloneBitmap {
    private static let uncachedOptions: CFDictionary = [
        kCGImageSourceShouldCache: false,
        kCGImageSourceShouldCacheImmediately: false
    ] as CFDictionary

    static func decodeBundleIcon(
        bundlePath: String?,
        executablePath: String? = nil,
        pointSize: NSSize,
        scale: CGFloat = 2
    ) -> NSImage? {
        let pixelWidth = max(Int((pointSize.width * scale).rounded()), 1)
        let pixelHeight = max(Int((pointSize.height * scale).rounded()), 1)
        let maxPixel = max(pixelWidth, pixelHeight)

        if let bundlePath,
           let icnsURL = resolveBundleIconURL(bundlePath: bundlePath),
           let thumb = decodeThumbnailImage(at: icnsURL, maxPixelSize: maxPixel) {
            return makeImage(from: thumb, pointSize: pointSize, pixelWidth: pixelWidth, pixelHeight: pixelHeight)
        }

        guard let fallbackPath = bundlePath ?? executablePath, !fallbackPath.isEmpty else {
            return nil
        }
        return autoreleasepool {
            let icon = NSWorkspace.shared.icon(forFile: fallbackPath)
            return rasterize(icon, pointSize: pointSize, scale: scale, isTemplate: icon.isTemplate)
        }
    }

    static func decodeThumbnailImage(at url: URL, maxPixelSize: Int) -> CGImage? {
        autoreleasepool {
            guard let source = CGImageSourceCreateWithURL(url as CFURL, uncachedOptions) else {
                return nil
            }
            let options: CFDictionary = [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: max(maxPixelSize, 1),
                kCGImageSourceShouldCache: false,
                kCGImageSourceShouldCacheImmediately: false
            ] as CFDictionary
            guard let thumb = CGImageSourceCreateThumbnailAtIndex(source, 0, options) else {
                return nil
            }
            return copy(thumb) ?? thumb
        }
    }

    private static func resolveBundleIconURL(bundlePath: String) -> URL? {
        let bundleURL = URL(fileURLWithPath: bundlePath, isDirectory: true)
        let resourcesURL = bundleURL.appendingPathComponent("Contents/Resources", isDirectory: true)
        let infoURL = bundleURL.appendingPathComponent("Contents/Info.plist", isDirectory: false)
        var candidates: [String] = []

        if let plistData = try? Data(contentsOf: infoURL),
           let plist = try? PropertyListSerialization.propertyList(from: plistData, format: nil) as? [String: Any] {
            if let iconFile = plist["CFBundleIconFile"] as? String, !iconFile.isEmpty {
                candidates.append(iconFile)
            }
            if let iconName = plist["CFBundleIconName"] as? String, !iconName.isEmpty {
                candidates.append(iconName)
            }
        }
        candidates.append("AppIcon")

        let fm = FileManager.default
        for raw in candidates {
            let fileName = raw.lowercased().hasSuffix(".icns") ? raw : "\(raw).icns"
            let candidateURL = resourcesURL.appendingPathComponent(fileName, isDirectory: false)
            if fm.fileExists(atPath: candidateURL.path) {
                return candidateURL
            }
        }
        return nil
    }

    private static func makeImage(
        from cgImage: CGImage,
        pointSize: NSSize,
        pixelWidth: Int,
        pixelHeight: Int
    ) -> NSImage? {
        let colorSpace = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        guard let context = CGContext(
            data: nil,
            width: pixelWidth,
            height: pixelHeight,
            bitsPerComponent: 8,
            bytesPerRow: pixelWidth * 4,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            return nil
        }
        context.interpolationQuality = .high
        context.draw(cgImage, in: CGRect(x: 0, y: 0, width: pixelWidth, height: pixelHeight))
        guard let scaled = context.makeImage() else {
            return nil
        }
        let rep = NSBitmapImageRep(cgImage: scaled)
        rep.size = pointSize
        let image = NSImage(size: pointSize)
        image.addRepresentation(rep)
        return image
    }

    static func decodeUncachedImage(at url: URL) -> CGImage? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, uncachedOptions) else {
            return nil
        }
        return CGImageSourceCreateImageAtIndex(source, 0, uncachedOptions)
    }

    static func decodeStandaloneImage(at url: URL) -> CGImage? {
        autoreleasepool {
            guard let decoded = decodeUncachedImage(at: url) else {
                return nil
            }
            return copy(decoded) ?? decoded
        }
    }

    static func copy(_ image: CGImage) -> CGImage? {
        let width = image.width
        let height = image.height
        guard width > 0, height > 0 else { return nil }
        let colorSpace = image.colorSpace
            ?? CGColorSpace(name: CGColorSpace.sRGB)
            ?? CGColorSpaceCreateDeviceRGB()
        guard let context = CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: width * 4,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            return nil
        }
        context.interpolationQuality = .none
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        return context.makeImage()
    }

    static func croppedCopy(of source: CGImage, to rect: CGRect) -> CGImage? {
        guard let cropped = source.cropping(to: rect) else {
            return nil
        }
        return copy(cropped) ?? cropped
    }

    static func rasterize(
        _ source: NSImage,
        pointSize: NSSize,
        scale: CGFloat = 2,
        isTemplate: Bool = false
    ) -> NSImage? {
        let pixelWidth = max(Int((pointSize.width * scale).rounded()), 1)
        let pixelHeight = max(Int((pointSize.height * scale).rounded()), 1)
        return autoreleasepool {
            guard let rep = NSBitmapImageRep(
                bitmapDataPlanes: nil,
                pixelsWide: pixelWidth,
                pixelsHigh: pixelHeight,
                bitsPerSample: 8,
                samplesPerPixel: 4,
                hasAlpha: true,
                isPlanar: false,
                colorSpaceName: .calibratedRGB,
                bytesPerRow: pixelWidth * 4,
                bitsPerPixel: 32
            ) else {
                return nil
            }
            rep.size = NSSize(width: pixelWidth, height: pixelHeight)
            NSGraphicsContext.saveGraphicsState()
            defer { NSGraphicsContext.restoreGraphicsState() }
            guard let graphicsContext = NSGraphicsContext(bitmapImageRep: rep) else {
                return nil
            }
            graphicsContext.imageInterpolation = .high
            NSGraphicsContext.current = graphicsContext
            source.draw(
                in: NSRect(x: 0, y: 0, width: pixelWidth, height: pixelHeight),
                from: .zero,
                operation: .copy,
                fraction: 1.0
            )
            graphicsContext.flushGraphics()
            rep.size = pointSize
            let image = NSImage(size: pointSize)
            image.addRepresentation(rep)
            image.isTemplate = isTemplate
            return image
        }
    }
}
