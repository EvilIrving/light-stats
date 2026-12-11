import AppKit
import CoreGraphics
import Foundation
import ImageIO

@MainActor
final class StatusBarRunnerCatalog {
    static let shared = StatusBarRunnerCatalog()

    private let bundle: Bundle
    let runners: [StatusBarRunnerDescriptor]
    private let runnersByID: [String: StatusBarRunnerDescriptor]
    private var thumbnailCache: [String: NSImage] = [:]

    init(bundle: Bundle = .main) {
        self.bundle = bundle
        let loaded = Self.loadCatalog(from: bundle)
        self.runners = loaded
        self.runnersByID = Dictionary(
            loaded.map { ($0.id, $0) },
            uniquingKeysWith: { first, _ in first }
        )
    }

    func descriptor(for id: String) -> StatusBarRunnerDescriptor? {
        runnersByID[id]
    }

    func resolvedDescriptor(for id: String) -> StatusBarRunnerDescriptor? {
        runnersByID[id]
            ?? runnersByID[StatusBarRunnerConfiguration.defaultRunnerID]
            ?? runners.first
    }

    func playbackFrames(for descriptor: StatusBarRunnerDescriptor) -> [CGImage] {
        guard descriptor.frameCount > 0,
              descriptor.framePixelWidth > 0,
              descriptor.framePixelHeight > 0 else {
            return []
        }

        let cellWidth = descriptor.framePixelWidth
        let cellHeight = descriptor.framePixelHeight
        let rawFrames: [CGImage] = autoreleasepool {
            guard let strip = loadSpriteStrip(named: descriptor.resourceName) else {
                return []
            }
            var frames: [CGImage] = []
            frames.reserveCapacity(descriptor.frameCount)
            for index in 0..<descriptor.frameCount {
                let cropRect = CGRect(
                    x: index * cellWidth,
                    y: 0,
                    width: cellWidth,
                    height: cellHeight
                )
                guard let frame = StandaloneBitmap.croppedCopy(of: strip, to: cropRect) else {
                    return []
                }
                frames.append(frame)
            }
            return frames
        }
        guard rawFrames.count == descriptor.frameCount else { return [] }

        let indices = descriptor.frameOrder.playbackIndices(frameCount: rawFrames.count)
        return indices.compactMap { rawFrames.indices.contains($0) ? rawFrames[$0] : nil }
    }

    func thumbnailImage(for descriptor: StatusBarRunnerDescriptor) -> NSImage? {
        if let cached = thumbnailCache[descriptor.id] {
            return cached
        }
        guard descriptor.frameCount > 0,
              descriptor.framePixelWidth > 0,
              descriptor.framePixelHeight > 0 else {
            return nil
        }

        let firstRect = CGRect(
            x: 0,
            y: 0,
            width: descriptor.framePixelWidth,
            height: descriptor.framePixelHeight
        )
        let frame0: CGImage? = autoreleasepool {
            guard let strip = loadSpriteStrip(named: descriptor.resourceName) else {
                return nil
            }
            return StandaloneBitmap.croppedCopy(of: strip, to: firstRect)
        }
        guard let frame0 else { return nil }

        let image = NSImage(
            cgImage: frame0,
            size: NSSize(width: descriptor.pointWidth, height: descriptor.pointHeight)
        )
        image.isTemplate = descriptor.isTemplate
        thumbnailCache[descriptor.id] = image
        return image
    }

    func clearThumbnailCache() {
        thumbnailCache.removeAll()
    }

    nonisolated static func resolvedLocaleCode(for language: AppLanguage) -> String {
        switch language {
        case .zhHans:
            return "zh-Hans"
        case .en:
            return "en"
        case .ja:
            return "ja"
        case .ko:
            return "ko"
        case .system:
            let preferred = Locale.preferredLanguages.first?.lowercased() ?? "en"
            if preferred.hasPrefix("zh") { return "zh-Hans" }
            if preferred.hasPrefix("ja") { return "ja" }
            if preferred.hasPrefix("ko") { return "ko" }
            return "en"
        }
    }

    private func loadSpriteStrip(named resourceName: String) -> CGImage? {
        guard let url = resourceURL(named: resourceName, extension: "png") else {
            return nil
        }
        return StandaloneBitmap.decodeUncachedImage(at: url)
    }

    private func resourceURL(named name: String, extension ext: String) -> URL? {
        Self.resourceURL(named: name, extension: ext, in: bundle)
    }

    nonisolated private static func loadCatalog(from bundle: Bundle) -> [StatusBarRunnerDescriptor] {
        guard let url = resourceURL(named: "runner_catalog", extension: "json", in: bundle) else {
            DiagnosticLogService.record(
                level: .warning,
                category: "statusBarRunner",
                action: "catalogMissing",
                fields: ["bundlePath": bundle.bundlePath]
            )
            return []
        }
        do {
            let data = try Data(contentsOf: url)
            let document = try JSONDecoder().decode(StatusBarRunnerCatalogDocument.self, from: data)
            return document.runners
        } catch {
            DiagnosticLogService.record(
                level: .warning,
                category: "statusBarRunner",
                action: "catalogDecodeFailed",
                fields: ["error": error.localizedDescription]
            )
            return []
        }
    }

    /// Synchronized folder groups copy resources flat into `Contents/Resources/`, so the
    /// `Runners` subdirectory is only present if the bundle layout preserves it.
    nonisolated private static func resourceURL(
        named name: String,
        extension ext: String,
        in bundle: Bundle
    ) -> URL? {
        bundle.url(forResource: name, withExtension: ext, subdirectory: "Runners")
            ?? bundle.url(forResource: name, withExtension: ext)
    }
}
