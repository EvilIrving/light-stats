import CoreGraphics
import Foundation

nonisolated enum OpticalSceneMotionPolicy {
    static let orbitSampleCount = 16

    static let grainStepUnitOffsets: [CGPoint] = [
        CGPoint(x: 0.00, y: 0.00),
        CGPoint(x: -0.62, y: 0.48),
        CGPoint(x: 0.54, y: -0.71),
        CGPoint(x: -0.31, y: -0.44),
        CGPoint(x: 0.73, y: 0.39),
        CGPoint(x: -0.77, y: 0.12),
        CGPoint(x: 0.28, y: 0.76),
        CGPoint(x: 0.45, y: -0.19)
    ]

    static func isAnimating(
        lightFlow: Double,
        pauseThreshold: Double,
        isVisible: Bool,
        reduceMotion: Bool = false
    ) -> Bool {
        guard !reduceMotion else { return false }
        return !SceneAnimationPolicy.isPaused(
            lightFlow: lightFlow,
            pauseThreshold: pauseThreshold,
            isVisible: isVisible
        )
    }

    static func flowStrength(for lightFlow: Double, pauseThreshold: Double) -> Double {
        guard lightFlow >= pauseThreshold else { return 0 }
        let clamped = min(max(lightFlow, 0), 1)
        let smooth = clamped * clamped * (3 - 2 * clamped)
        return 0.32 + smooth * 0.68
    }

    static func playbackSpeed(
        for lightFlow: Double,
        pauseThreshold: Double,
        isVisible: Bool,
        reduceMotion: Bool = false
    ) -> Double {
        guard isAnimating(
            lightFlow: lightFlow,
            pauseThreshold: pauseThreshold,
            isVisible: isVisible,
            reduceMotion: reduceMotion
        ) else {
            return 0
        }
        let strength = flowStrength(for: lightFlow, pauseThreshold: pauseThreshold)
        return 0.45 + strength * 0.85
    }

    static func causticOpacity(
        spec: OpticalCausticSpec,
        lightFlow: Double,
        pauseThreshold: Double
    ) -> Double {
        let strength = flowStrength(for: lightFlow, pauseThreshold: pauseThreshold)
        return min(max(spec.baseOpacity + strength * spec.flowOpacitySpan, 0), 1)
    }

    static func restPosition(spec: OpticalCausticSpec, in bounds: CGRect) -> CGPoint {
        CGPoint(
            x: bounds.midX + bounds.width * spec.anchorOffsetX,
            y: bounds.midY + bounds.height * spec.anchorOffsetY
        )
    }

    static func orbitKeyTimes(sampleCount: Int = orbitSampleCount) -> [Double] {
        guard sampleCount > 0 else { return [0, 1] }
        return (0...sampleCount).map { Double($0) / Double(sampleCount) }
    }

    static func orbitPositions(
        spec: OpticalCausticSpec,
        in bounds: CGRect,
        lightFlow: Double,
        pauseThreshold: Double,
        phaseBias: Double
    ) -> [CGPoint] {
        let center = restPosition(spec: spec, in: bounds)
        let strength = CGFloat(flowStrength(for: lightFlow, pauseThreshold: pauseThreshold))
        let rx = bounds.width * spec.driftRadiusX * strength
        let ry = bounds.height * spec.driftRadiusY * strength

        return orbitKeyTimes().map { progress in
            let theta = progress * .pi * 2
            let dx = sin(theta + phaseBias) * rx + sin(theta * 2 + phaseBias * 1.7) * (rx * 0.24)
            let dy = cos(theta - phaseBias * 0.6) * ry + sin(theta * 2 + 1.1) * (ry * 0.22)
            return CGPoint(x: center.x + dx, y: center.y + dy)
        }
    }

    static func orbitRotationsRadians(
        spec: OpticalCausticSpec,
        lightFlow: Double,
        pauseThreshold: Double,
        phaseBias: Double
    ) -> [Double] {
        let baseRadians = Double(spec.baseRotationDegrees) * .pi / 180
        let strength = flowStrength(for: lightFlow, pauseThreshold: pauseThreshold)
        let swingRadians = Double(spec.rotationSwingDegrees) * .pi / 180 * strength

        return orbitKeyTimes().map { progress in
            let theta = progress * .pi * 2
            return baseRadians + sin(theta + phaseBias * 0.8) * swingRadians
        }
    }

    static func orbitScalePairs(
        spec: OpticalCausticSpec,
        lightFlow: Double,
        pauseThreshold: Double,
        phaseBias: Double
    ) -> [(scaleX: Double, scaleY: Double)] {
        let strength = flowStrength(for: lightFlow, pauseThreshold: pauseThreshold)
        let sx = Double(spec.scaleSwingX) * strength
        let sy = Double(spec.scaleSwingY) * strength

        return orbitKeyTimes().map { progress in
            let theta = progress * .pi * 2
            return (
                scaleX: 1.0 + cos(theta + phaseBias) * sx,
                scaleY: 1.0 - sin(theta + phaseBias * 0.5) * sy
            )
        }
    }

    static func orbitOpacities(
        spec: OpticalCausticSpec,
        lightFlow: Double,
        pauseThreshold: Double,
        phaseBias: Double
    ) -> [Double] {
        let centerOpacity = causticOpacity(
            spec: spec,
            lightFlow: lightFlow,
            pauseThreshold: pauseThreshold
        )
        let strength = flowStrength(for: lightFlow, pauseThreshold: pauseThreshold)
        let swing = spec.opacitySwing * strength

        return orbitKeyTimes().map { progress in
            let theta = progress * .pi * 2
            let value = centerOpacity + sin(theta + phaseBias * 1.3) * swing
            return min(max(value, 0), 1)
        }
    }

    /// Discrete `CAKeyframeAnimation` requires `values.count + 1` boundary keyTimes (`0.0 ... 1.0`).
    static func grainStepKeyTimes() -> [Double] {
        let count = grainStepUnitOffsets.count
        guard count > 0 else { return [0, 1] }
        return (0...count).map { Double($0) / Double(count) }
    }

    static func grainStepPositions(in bounds: CGRect, maxExcursion: CGPoint) -> [CGPoint] {
        let center = CGPoint(x: bounds.midX, y: bounds.midY)
        return grainStepUnitOffsets.map { unit in
            CGPoint(
                x: center.x + unit.x * maxExcursion.x,
                y: center.y + unit.y * maxExcursion.y
            )
        }
    }
}
