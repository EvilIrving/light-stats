import CoreGraphics
import Foundation
import ImageIO

enum OpticalAssetStore {
    static let grainTilePointSize = CGSize(width: 256, height: 256)
    static let tiledGrainCanvasPointSize = CGSize(width: 512, height: 1_024)
    static let grainMaxExcursion = CGPoint(x: 56, y: 88)

    static let allRequiredAssetNames: [String] = [
        OpticalSceneSpec.sunGold.baseAssetName,
        OpticalSceneSpec.sunGold.primaryCaustic.assetName,
        OpticalSceneSpec.sunGold.secondaryCaustic.assetName,
        OpticalSceneSpec.bar.baseAssetName,
        OpticalSceneSpec.bar.primaryCaustic.assetName,
        OpticalSceneSpec.bar.secondaryCaustic.assetName,
        OpticalSceneSpec.inkNight.baseAssetName,
        OpticalSceneSpec.inkNight.primaryCaustic.assetName,
        OpticalSceneSpec.inkNight.secondaryCaustic.assetName,
        OpticalSceneSpec.inkNight.grainAssetName
    ]

    private static var decodedImages: [String: CGImage] = [:]
    private static var cachedTiledGrain: [String: CGImage] = [:]

    static func image(named name: String) -> CGImage? {
        if let cached = decodedImages[name] {
            return cached
        }
        guard let decoded = decodeBundledPNG(named: name) else {
            return nil
        }
        decodedImages[name] = decoded
        return decoded
    }

    /// Tiled grain sheet (`512×1024 px` = `512×1024 pt`) so discrete 8 Hz position steps
    /// stay inside a single plain `CALayer` without allocating an 8.4 MB 2x RGBA buffer.
    static func tiledGrainImage(named name: String) -> CGImage? {
        if let cached = cachedTiledGrain[name] {
            return cached
        }
        guard let tile = decodeBundledPNG(named: name),
              let colorSpace = tile.colorSpace ?? CGColorSpace(name: CGColorSpace.sRGB) else {
            return nil
        }
        let tileW = max(tile.width, 1)
        let tileH = max(tile.height, 1)
        let cols = max(Int(ceil(Double(tiledGrainCanvasPointSize.width) / Double(tileW))), 1)
        let rows = max(Int(ceil(Double(tiledGrainCanvasPointSize.height) / Double(tileH))), 2)
        let totalW = cols * tileW
        let totalH = rows * tileH

        guard let context = CGContext(
            data: nil,
            width: totalW,
            height: totalH,
            bitsPerComponent: 8,
            bytesPerRow: totalW * 4,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            return tile
        }

        context.interpolationQuality = .none
        for row in 0..<rows {
            for col in 0..<cols {
                context.draw(
                    tile,
                    in: CGRect(x: col * tileW, y: row * tileH, width: tileW, height: tileH)
                )
            }
        }
        guard let sheet = context.makeImage() else {
            return tile
        }
        decodedImages.removeValue(forKey: name)
        cachedTiledGrain[name] = sheet
        return sheet
    }

    static func retainOnly(spec: OpticalSceneSpec, includeGrain: Bool) {
        let keepDecoded: Set<String> = [
            spec.baseAssetName,
            spec.primaryCaustic.assetName,
            spec.secondaryCaustic.assetName
        ]
        decodedImages = decodedImages.filter { keepDecoded.contains($0.key) }
        if includeGrain {
            cachedTiledGrain = cachedTiledGrain.filter { $0.key == spec.grainAssetName }
        } else {
            cachedTiledGrain.removeAll()
        }
    }

    static func purge() {
        decodedImages.removeAll()
        cachedTiledGrain.removeAll()
    }

    nonisolated static func resourceURL(named name: String, in bundle: Bundle = .main) -> URL? {
        bundle.url(forResource: name, withExtension: "png", subdirectory: "Themes")
            ?? bundle.url(forResource: name, withExtension: "png")
    }

    nonisolated static func decodeBundledPNG(named name: String, in bundle: Bundle = .main) -> CGImage? {
        guard let url = resourceURL(named: name, in: bundle) else {
            return nil
        }
        return StandaloneBitmap.decodeStandaloneImage(at: url)
    }
}
