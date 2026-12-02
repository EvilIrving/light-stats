import CoreGraphics
import Foundation

nonisolated struct OpticalCausticSpec: Equatable, Sendable {
    let assetName: String
    let overscanWidthScale: CGFloat
    let overscanHeightScale: CGFloat
    let anchorOffsetX: CGFloat
    let anchorOffsetY: CGFloat
    let baseRotationDegrees: CGFloat
    let baseOpacity: Double
    let flowOpacitySpan: Double
    let cycleDuration: Double
    let driftRadiusX: CGFloat
    let driftRadiusY: CGFloat
    let rotationSwingDegrees: CGFloat
    let scaleSwingX: CGFloat
    let scaleSwingY: CGFloat
    let opacitySwing: Double
}
