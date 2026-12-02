import CoreGraphics
import Foundation

nonisolated struct OpticalRGB: Equatable, Sendable {
    let red: Double
    let green: Double
    let blue: Double
}

nonisolated struct OpticalSceneSpec: Equatable, Sendable {
    let fallbackCanvas: OpticalRGB
    let baseAssetName: String
    let primaryCaustic: OpticalCausticSpec
    let secondaryCaustic: OpticalCausticSpec
    let grainAssetName: String
    let grainOpacity: Double
    let grainCycleDuration: Double
    let pauseThreshold: Double

    static let sunGold = OpticalSceneSpec(
        fallbackCanvas: OpticalRGB(red: 0.14, green: 0.032, blue: 0.006),
        baseAssetName: "ThemeSunGoldBase",
        primaryCaustic: OpticalCausticSpec(
            assetName: "ThemeSunGoldCausticA",
            overscanWidthScale: 1.44,
            overscanHeightScale: 1.36,
            anchorOffsetX: -0.06,
            anchorOffsetY: 0.09,
            baseRotationDegrees: -7,
            baseOpacity: 0.86,
            flowOpacitySpan: 0.12,
            cycleDuration: 19.0,
            driftRadiusX: 0.095,
            driftRadiusY: 0.072,
            rotationSwingDegrees: 7.5,
            scaleSwingX: 0.065,
            scaleSwingY: 0.045,
            opacitySwing: 0.08
        ),
        secondaryCaustic: OpticalCausticSpec(
            assetName: "ThemeSunGoldCausticB",
            overscanWidthScale: 1.42,
            overscanHeightScale: 1.34,
            anchorOffsetX: 0.08,
            anchorOffsetY: -0.10,
            baseRotationDegrees: 10,
            baseOpacity: 0.78,
            flowOpacitySpan: 0.14,
            cycleDuration: 25.0,
            driftRadiusX: 0.085,
            driftRadiusY: 0.068,
            rotationSwingDegrees: 8.5,
            scaleSwingX: 0.055,
            scaleSwingY: 0.050,
            opacitySwing: 0.09
        ),
        grainAssetName: "ThemeFilmGrainPlate",
        grainOpacity: 0.78,
        grainCycleDuration: 1.0,
        pauseThreshold: 0.02
    )

    static let bar = OpticalSceneSpec(
        fallbackCanvas: OpticalRGB(red: 0.024, green: 0.018, blue: 0.018),
        baseAssetName: "ThemeBarBase",
        primaryCaustic: OpticalCausticSpec(
            assetName: "ThemeBarCausticA",
            overscanWidthScale: 1.44,
            overscanHeightScale: 1.36,
            anchorOffsetX: -0.11,
            anchorOffsetY: 0.11,
            baseRotationDegrees: -6,
            baseOpacity: 0.88,
            flowOpacitySpan: 0.10,
            cycleDuration: 21.0,
            driftRadiusX: 0.082,
            driftRadiusY: 0.065,
            rotationSwingDegrees: 6.5,
            scaleSwingX: 0.058,
            scaleSwingY: 0.042,
            opacitySwing: 0.08
        ),
        secondaryCaustic: OpticalCausticSpec(
            assetName: "ThemeBarCausticB",
            overscanWidthScale: 1.42,
            overscanHeightScale: 1.36,
            anchorOffsetX: 0.12,
            anchorOffsetY: -0.07,
            baseRotationDegrees: 8,
            baseOpacity: 0.82,
            flowOpacitySpan: 0.12,
            cycleDuration: 27.0,
            driftRadiusX: 0.078,
            driftRadiusY: 0.062,
            rotationSwingDegrees: 7.0,
            scaleSwingX: 0.052,
            scaleSwingY: 0.048,
            opacitySwing: 0.09
        ),
        grainAssetName: "ThemeFilmGrainPlate",
        grainOpacity: 0.84,
        grainCycleDuration: 1.0,
        pauseThreshold: 0.02
    )

    static let inkNight = OpticalSceneSpec(
        fallbackCanvas: OpticalRGB(red: 0.028, green: 0.032, blue: 0.048),
        baseAssetName: "ThemeInkNightBase",
        primaryCaustic: OpticalCausticSpec(
            assetName: "ThemeInkNightCausticA",
            overscanWidthScale: 1.44,
            overscanHeightScale: 1.36,
            anchorOffsetX: 0.09,
            anchorOffsetY: 0.10,
            baseRotationDegrees: 7,
            baseOpacity: 0.86,
            flowOpacitySpan: 0.12,
            cycleDuration: 20.0,
            driftRadiusX: 0.088,
            driftRadiusY: 0.068,
            rotationSwingDegrees: 7.0,
            scaleSwingX: 0.060,
            scaleSwingY: 0.044,
            opacitySwing: 0.08
        ),
        secondaryCaustic: OpticalCausticSpec(
            assetName: "ThemeInkNightCausticB",
            overscanWidthScale: 1.42,
            overscanHeightScale: 1.34,
            anchorOffsetX: -0.09,
            anchorOffsetY: -0.09,
            baseRotationDegrees: -9,
            baseOpacity: 0.78,
            flowOpacitySpan: 0.14,
            cycleDuration: 26.0,
            driftRadiusX: 0.080,
            driftRadiusY: 0.064,
            rotationSwingDegrees: 8.0,
            scaleSwingX: 0.054,
            scaleSwingY: 0.048,
            opacitySwing: 0.08
        ),
        grainAssetName: "ThemeFilmGrainPlate",
        grainOpacity: 0.86,
        grainCycleDuration: 1.0,
        pauseThreshold: 0.02
    )
}
