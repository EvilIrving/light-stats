//
//  DynamicThemeTests.swift
//  Light Stats Tests
//

import CoreGraphics
import SwiftUI
import XCTest
@testable import Light_Stats

@MainActor
final class DynamicThemeTests: XCTestCase {
    func testThemeDefinitionFixesProductPresets() {
        let glass = ThemeDefinition.definition(for: .glass)
        XCTAssertEqual(glass.layout, .instrument)
        XCTAssertEqual(glass.background, .systemGlass)
        XCTAssertTrue(glass.ui.usesVibrantSurfaces)

        let film = ThemeDefinition.definition(for: .film)
        XCTAssertEqual(film.layout, .instrument)
        XCTAssertEqual(film.background, .sunGold)
        XCTAssertEqual(film.ui.chromeStyle, .neon)
        XCTAssertFalse(film.ui.usesVibrantSurfaces)

        let bar = ThemeDefinition.definition(for: .bar)
        XCTAssertEqual(bar.layout, .instrument)
        XCTAssertEqual(bar.background, .bar)
        XCTAssertEqual(bar.ui.preferredColorScheme, .dark)
        XCTAssertEqual(bar.ui.chromeStyle, .nightBar)
        XCTAssertFalse(bar.ui.usesVibrantSurfaces)

        let noir = ThemeDefinition.definition(for: .noir)
        XCTAssertEqual(noir.layout, .instrument)
        XCTAssertEqual(noir.background, .inkNight)

        let dataPaper = ThemeDefinition.definition(for: .dataPaper)
        XCTAssertEqual(dataPaper.layout, .instrument)
        XCTAssertEqual(dataPaper.background, .technicalPaper)
        XCTAssertEqual(dataPaper.ui.preferredColorScheme, .light)
        XCTAssertFalse(dataPaper.ui.usesVibrantSurfaces)
    }

    func testBundledOpticalAssetsDecodeWithZeroCausticBorderLeak() throws {
        for name in OpticalAssetStore.allRequiredAssetNames {
            let image = try XCTUnwrap(
                OpticalAssetStore.decodeBundledPNG(named: name),
                "主题光学贴图 \(name) 必须随包存在且可解码"
            )
            XCTAssertGreaterThan(image.width, 0)
            XCTAssertGreaterThan(image.height, 0)

            if name.contains("Caustic") {
                XCTAssertEqual(
                    try maxBorderAlpha(of: image),
                    0,
                    "\(name) 四周边缘 alpha 必须归零，旋转漂移时不得露出矩形硬边"
                )
            }
        }
    }

    func testFilmGrainPlatePreservesDarkObsidianFloor() throws {
        let grain = try XCTUnwrap(OpticalAssetStore.decodeBundledPNG(named: "ThemeFilmGrainPlate"))
        XCTAssertEqual(grain.width, 512)
        XCTAssertEqual(grain.height, 512)

        let pixels = try rgbaBytes(of: grain)
        let count = grain.width * grain.height
        var sum = 0.0
        var sumSq = 0.0
        let darkBase = 0.04

        for idx in 0..<count {
            let offset = idx * 4
            // CGContext draws premultiplied RGBA8: C_out = C_premul + (1 - A) * C_dst
            let redPremul = Double(pixels[offset]) / 255.0
            let alpha = Double(pixels[offset + 3]) / 255.0
            let composited = redPremul + (1.0 - alpha) * darkBase
            sum += composited
            sumSq += composited * composited
        }

        let mean = sum / Double(count)
        let variance = max(sumSq / Double(count) - mean * mean, 0)
        let stdDev = variance.squareRoot()

        XCTAssertLessThan(
            abs(mean - darkBase),
            0.005,
            "胶片颗粒叠在深黑底上不得把整体底色抬灰"
        )
        XCTAssertGreaterThan(
            stdDev,
            0.004,
            "胶片颗粒必须保留可见的银盐微反差"
        )
    }

    func testOpticalMotionPolicyGatesAndClosesOrbitLoops() {
        let spec = OpticalSceneSpec.sunGold
        let bounds = CGRect(x: 0, y: 0, width: 360, height: 780)

        XCTAssertEqual(
            OpticalSceneMotionPolicy.playbackSpeed(
                for: 0,
                pauseThreshold: spec.pauseThreshold,
                isVisible: true
            ),
            0
        )
        XCTAssertEqual(
            OpticalSceneMotionPolicy.playbackSpeed(
                for: 1.0,
                pauseThreshold: spec.pauseThreshold,
                isVisible: false
            ),
            0,
            "宿主窗口收起时场景动画速度必须归零"
        )
        XCTAssertEqual(
            OpticalSceneMotionPolicy.playbackSpeed(
                for: 1.0,
                pauseThreshold: spec.pauseThreshold,
                isVisible: true,
                reduceMotion: true
            ),
            0,
            "开启减弱动态效果时背景光影应保持静止光学底图"
        )

        let naturalSpeed = OpticalSceneMotionPolicy.playbackSpeed(
            for: 0.4,
            pauseThreshold: spec.pauseThreshold,
            isVisible: true
        )
        let livelySpeed = OpticalSceneMotionPolicy.playbackSpeed(
            for: 1.0,
            pauseThreshold: spec.pauseThreshold,
            isVisible: true
        )
        XCTAssertGreaterThan(naturalSpeed, 0)
        XCTAssertGreaterThan(livelySpeed, naturalSpeed)

        let orbit = OpticalSceneMotionPolicy.orbitPositions(
            spec: spec.primaryCaustic,
            in: bounds,
            lightFlow: 0.8,
            pauseThreshold: spec.pauseThreshold,
            phaseBias: 0.35
        )
        let firstPoint = try? XCTUnwrap(orbit.first)
        let lastPoint = try? XCTUnwrap(orbit.last)
        XCTAssertEqual(firstPoint?.x ?? -1, lastPoint?.x ?? -2, accuracy: 0.001)
        XCTAssertEqual(firstPoint?.y ?? -1, lastPoint?.y ?? -2, accuracy: 0.001)

        let grainTimes = OpticalSceneMotionPolicy.grainStepKeyTimes()
        XCTAssertEqual(
            grainTimes.count,
            OpticalSceneMotionPolicy.grainStepUnitOffsets.count + 1,
            "离散帧动画 keyTimes 必须包含首尾边界以覆盖第 8 帧"
        )
        XCTAssertEqual(grainTimes.last ?? 0, 1.0, accuracy: 0.0001)
    }

    func testOpticalSceneLayerStopsOffscreenAndPreservesTreeOnCopy() {
        let layer = OpticalSceneLayer()
        layer.frame = CGRect(x: 0, y: 0, width: 360, height: 780)
        XCTAssertEqual(layer.sublayers?.count, 4)

        layer.update(
            spec: .bar,
            grainEnabled: false,
            lightFlow: 0.4,
            cornerRadius: 12,
            isVisible: true,
            reduceMotion: false,
            contentsScale: 2
        )
        XCTAssertTrue(layer.isAnimating)
        XCTAssertEqual(layer.sublayers?[3].isHidden, true)
        XCTAssertNil(layer.sublayers?[3].animationKeys())

        layer.update(
            spec: .bar,
            grainEnabled: true,
            lightFlow: 0.4,
            cornerRadius: 12,
            isVisible: true,
            reduceMotion: false,
            contentsScale: 2
        )
        XCTAssertEqual(layer.sublayers?[3].isHidden, false)
        XCTAssertNotNil(
            layer.sublayers?[3].animationKeys(),
            "动画运行中打开胶片颗粒开关必须立即挂载步进动画"
        )
        XCTAssertGreaterThan(layer.sublayers?[3].speed ?? 0, 0)
        let causticAnim = layer.sublayers?[1].animation(forKey: "optical-caustic-motion")
        XCTAssertGreaterThan(
            causticAnim?.beginTime ?? 0,
            0,
            "动画组必须锚定非零本地起点，防止切换档位时被提交时刻归零跳帧"
        )

        let copied = OpticalSceneLayer(layer: layer)
        XCTAssertNil(
            copied.sublayers,
            "CALayer presentation 复制初始化不得自行新建并挂载 model 子图层"
        )
        XCTAssertEqual(copied.currentSpec, .bar)
        XCTAssertEqual(copied.lightFlow, 0.4, accuracy: 0.0001)

        layer.update(
            spec: .bar,
            grainEnabled: false,
            lightFlow: 0.4,
            cornerRadius: 12,
            isVisible: true,
            reduceMotion: false,
            contentsScale: 2
        )
        XCTAssertEqual(layer.sublayers?[3].isHidden, true)
        XCTAssertEqual(layer.sublayers?[3].speed ?? -1, 0)

        layer.update(
            spec: .bar,
            grainEnabled: true,
            lightFlow: 1.0,
            cornerRadius: 12,
            isVisible: false,
            reduceMotion: false,
            contentsScale: 2
        )
        XCTAssertFalse(layer.isAnimating, "面板隐藏后不得残留后台动画")
        for sublayer in (layer.sublayers ?? []).dropFirst() {
            XCTAssertEqual(sublayer.speed, 0)
        }
        for sublayer in layer.sublayers ?? [] {
            XCTAssertNil(sublayer.animationKeys())
        }
    }

    func testCustomChromeThemesKeepSharedInstrumentLayout() {
        XCTAssertEqual(ThemeDefinition.definition(for: .film).layout, .instrument)
        XCTAssertEqual(ThemeDefinition.definition(for: .bar).layout, .instrument)
    }

    func testDynamicAndPhotoThemesUseDarkAppearance() {
        XCTAssertEqual(UITokens.film.preferredColorScheme, .dark)
        XCTAssertEqual(UITokens.bar.preferredColorScheme, .dark)
        XCTAssertEqual(UITokens.noir.preferredColorScheme, .dark)
    }

    func testNeonTokensStayDistinctFromNightBar() {
        let neon = UITokens.film
        let bar = UITokens.bar
        XCTAssertNotEqual(neon.accent, bar.accent)
        XCTAssertNotEqual(neon.signalGood, bar.signalGood)
        XCTAssertNotEqual(neon.signalInfo, bar.signalInfo)
        XCTAssertNotEqual(neon.signalAccent, bar.signalAccent)
        XCTAssertNotEqual(neon.signalBad, bar.signalBad)
        XCTAssertNotEqual(neon.signalWarn, bar.signalWarn)
        XCTAssertNotEqual(neon.rowHoverFill, bar.rowHoverFill)
    }

    func testNeonHasNoContentPlate() {
        XCTAssertEqual(UITokens.film.surfaceFill, .clear)
        XCTAssertEqual(UITokens.film.surfaceShadowOpacity, 0)
    }

    func testNeonSeparatesInkIconsChartsAndStatusPaint() {
        let neon = UITokens.film
        XCTAssertNotEqual(neon.metricIcon, neon.inkSecondary)
        XCTAssertNotEqual(neon.chartLine, neon.metricIcon)
        XCTAssertNotEqual(neon.chartSecondary, neon.chartLine)
        XCTAssertNotEqual(neon.signalGood, neon.chartLine)
        XCTAssertNotEqual(neon.signalWarn, neon.signalAccent)
        XCTAssertNotEqual(neon.signalBad, neon.signalAccent)
    }

    func testPersistedThemeIdentifiersRemainStable() {
        XCTAssertEqual(AppTheme.film.rawValue, "film")
        XCTAssertEqual(AppTheme.bar.rawValue, "bar")
        XCTAssertEqual(AppTheme.noir.rawValue, "noir")
        XCTAssertEqual(AppTheme.dataPaper.rawValue, "dataPaper")
        XCTAssertEqual(AppTheme.allCases, [.glass, .film, .bar, .noir, .dataPaper])
        XCTAssertEqual(
            AppTheme.visibleCases,
            [.glass, .film, .bar, .noir]
        )
    }

    func testUnknownStoredThemeFallsBackToNoir() {
        XCTAssertEqual(AppTheme.resolve(stored: nil), .noir)
        XCTAssertEqual(AppTheme.resolve(stored: "mystery"), .noir)
        XCTAssertEqual(AppTheme.resolve(stored: "ashVeil"), .noir)
        XCTAssertEqual(AppTheme.resolve(stored: "bento"), .noir)
    }

    private func rgbaBytes(of image: CGImage) throws -> [UInt8] {
        let width = image.width
        let height = image.height
        var bytes = [UInt8](repeating: 0, count: width * height * 4)
        let colorSpace = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        let context = try XCTUnwrap(
            CGContext(
                data: &bytes,
                width: width,
                height: height,
                bitsPerComponent: 8,
                bytesPerRow: width * 4,
                space: colorSpace,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            )
        )
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        return bytes
    }

    private func maxBorderAlpha(of image: CGImage) throws -> UInt8 {
        let bytes = try rgbaBytes(of: image)
        let width = image.width
        let height = image.height
        var maxAlpha: UInt8 = 0

        for x in 0..<width {
            maxAlpha = max(maxAlpha, bytes[(x) * 4 + 3])
            maxAlpha = max(maxAlpha, bytes[((height - 1) * width + x) * 4 + 3])
        }
        for y in 0..<height {
            maxAlpha = max(maxAlpha, bytes[(y * width) * 4 + 3])
            maxAlpha = max(maxAlpha, bytes[(y * width + (width - 1)) * 4 + 3])
        }
        return maxAlpha
    }
}
