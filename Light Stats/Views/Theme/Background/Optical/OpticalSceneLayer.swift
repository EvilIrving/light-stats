import AppKit
import QuartzCore

final class OpticalSceneLayer: CALayer {
    private static let causticMotionAnimationKey = "optical-caustic-motion"
    private static let grainStepAnimationKey = "optical-grain-step"

    private var baseLayer = CALayer()
    private var primaryCausticLayer = CALayer()
    private var secondaryCausticLayer = CALayer()
    private var grainLayer = CALayer()

    private(set) var currentSpec: OpticalSceneSpec = .inkNight
    private(set) var grainEnabled = true
    private(set) var lightFlow: Double = 0
    private(set) var isHostVisible = false
    private(set) var reduceMotion = false
    private(set) var currentPlaybackSpeed: Double = 0

    private var primaryPhase: Double = 0
    private var secondaryPhase: Double = 0
    private var grainPhase: Double = 0
    private var loadedBaseAssetName: String?
    private var loadedPrimaryAssetName: String?
    private var loadedSecondaryAssetName: String?
    private var loadedGrainAssetName: String?
    private var installedGeometryBounds: CGRect = .zero
    private var installedFlowQuantized: Int = -1

    override init() {
        super.init()
        configureSublayers()
    }

    /// Presentation-layer copy initializer: bind to already-copied sublayers and never call `addSublayer`.
    override init(layer: Any) {
        super.init(layer: layer)
        guard let source = layer as? OpticalSceneLayer else { return }
        currentSpec = source.currentSpec
        grainEnabled = source.grainEnabled
        lightFlow = source.lightFlow
        isHostVisible = source.isHostVisible
        reduceMotion = source.reduceMotion
        currentPlaybackSpeed = source.currentPlaybackSpeed
        primaryPhase = source.primaryPhase
        secondaryPhase = source.secondaryPhase
        grainPhase = source.grainPhase
        loadedBaseAssetName = source.loadedBaseAssetName
        loadedPrimaryAssetName = source.loadedPrimaryAssetName
        loadedSecondaryAssetName = source.loadedSecondaryAssetName
        loadedGrainAssetName = source.loadedGrainAssetName
        installedGeometryBounds = source.installedGeometryBounds
        installedFlowQuantized = source.installedFlowQuantized
        if let copied = sublayers, copied.count == 4 {
            baseLayer = copied[0]
            primaryCausticLayer = copied[1]
            secondaryCausticLayer = copied[2]
            grainLayer = copied[3]
        }
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        configureSublayers()
    }

    deinit {
        primaryCausticLayer.removeAllAnimations()
        secondaryCausticLayer.removeAllAnimations()
        grainLayer.removeAllAnimations()
    }

    var isAnimating: Bool {
        currentPlaybackSpeed > 0
    }

    func update(
        spec: OpticalSceneSpec,
        grainEnabled: Bool,
        lightFlow: Double,
        cornerRadius: CGFloat = 12,
        isVisible: Bool,
        reduceMotion: Bool,
        contentsScale: CGFloat
    ) {
        let now = CACurrentMediaTime()
        captureRunningPhases(at: now)

        let specChanged = spec != currentSpec
        currentSpec = spec
        self.grainEnabled = grainEnabled
        self.lightFlow = min(max(lightFlow, 0), 1)
        isHostVisible = isVisible
        self.reduceMotion = reduceMotion

        CATransaction.begin()
        CATransaction.setDisableActions(true)

        self.cornerRadius = max(cornerRadius, 0)
        cornerCurve = .continuous
        isOpaque = cornerRadius <= 0

        applyContentsScale(max(contentsScale, 1))
        applyFallbackCanvas()
        syncStaticStates()

        if !isVisible {
            stopAnimations()
            unloadAssets()
            CATransaction.commit()
            return
        }

        ensureAssetsLoaded()
        OpticalAssetStore.retainOnly(spec: spec, includeGrain: grainEnabled)

        let nextSpeed = OpticalSceneMotionPolicy.playbackSpeed(
            for: self.lightFlow,
            pauseThreshold: spec.pauseThreshold,
            isVisible: isVisible,
            reduceMotion: reduceMotion
        )
        let flowBucket = Int((self.lightFlow * 1_000).rounded())
        let boundsChanged = installedGeometryBounds.size != bounds.size
        let needsKeyframeRebuild = specChanged
            || installedFlowQuantized != flowBucket
            || boundsChanged

        if nextSpeed > 0, bounds.width > 1, bounds.height > 1 {
            if needsKeyframeRebuild
                || primaryCausticLayer.animation(forKey: Self.causticMotionAnimationKey) == nil {
                installCausticAnimations()
                installedGeometryBounds = bounds
                installedFlowQuantized = flowBucket
            }
            syncGrainStepAnimation(forceRebuild: boundsChanged || specChanged)
            applyPlaybackSpeed(nextSpeed, at: now)
        } else {
            stopAnimations()
        }

        CATransaction.commit()
    }

    override func layoutSublayers() {
        super.layoutSublayers()
        guard bounds.width > 0, bounds.height > 0 else { return }

        let now = CACurrentMediaTime()
        captureRunningPhases(at: now)

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layoutStaticGeometry()

        if currentPlaybackSpeed > 0, installedGeometryBounds.size != bounds.size {
            installCausticAnimations()
            syncGrainStepAnimation(forceRebuild: true)
            installedGeometryBounds = bounds
            applyPlaybackSpeed(currentPlaybackSpeed, at: now)
        }
        CATransaction.commit()
    }

    private func configureSublayers() {
        masksToBounds = true
        cornerCurve = .continuous
        isOpaque = false

        baseLayer.contentsGravity = .resizeAspectFill
        baseLayer.isOpaque = true

        for caustic in [primaryCausticLayer, secondaryCausticLayer] {
            caustic.anchorPoint = CGPoint(x: 0.5, y: 0.5)
            caustic.contentsGravity = .resize
            caustic.masksToBounds = false
        }

        grainLayer.anchorPoint = CGPoint(x: 0.5, y: 0.5)
        grainLayer.contentsGravity = .resizeAspectFill
        grainLayer.masksToBounds = false

        addSublayer(baseLayer)
        addSublayer(primaryCausticLayer)
        addSublayer(secondaryCausticLayer)
        addSublayer(grainLayer)
    }

    private func applyContentsScale(_ scale: CGFloat) {
        contentsScale = scale
        baseLayer.contentsScale = scale
        primaryCausticLayer.contentsScale = scale
        secondaryCausticLayer.contentsScale = scale
        grainLayer.contentsScale = scale
    }

    private func applyFallbackCanvas() {
        let canvas = currentSpec.fallbackCanvas
        backgroundColor = NSColor(
            srgbRed: canvas.red,
            green: canvas.green,
            blue: canvas.blue,
            alpha: 1
        ).cgColor
    }

    private func ensureAssetsLoaded() {
        applyFallbackCanvas()

        if loadedBaseAssetName != currentSpec.baseAssetName {
            baseLayer.contents = OpticalAssetStore.image(named: currentSpec.baseAssetName)
            loadedBaseAssetName = currentSpec.baseAssetName
        }
        if loadedPrimaryAssetName != currentSpec.primaryCaustic.assetName {
            primaryCausticLayer.contents = OpticalAssetStore.image(
                named: currentSpec.primaryCaustic.assetName
            )
            loadedPrimaryAssetName = currentSpec.primaryCaustic.assetName
        }
        if loadedSecondaryAssetName != currentSpec.secondaryCaustic.assetName {
            secondaryCausticLayer.contents = OpticalAssetStore.image(
                named: currentSpec.secondaryCaustic.assetName
            )
            loadedSecondaryAssetName = currentSpec.secondaryCaustic.assetName
        }
        if grainEnabled {
            if loadedGrainAssetName != currentSpec.grainAssetName {
                grainLayer.contents = OpticalAssetStore.tiledGrainImage(
                    named: currentSpec.grainAssetName
                )
                loadedGrainAssetName = currentSpec.grainAssetName
            }
        } else if loadedGrainAssetName != nil {
            grainLayer.contents = nil
            loadedGrainAssetName = nil
        }
    }

    private func unloadAssets() {
        baseLayer.contents = nil
        primaryCausticLayer.contents = nil
        secondaryCausticLayer.contents = nil
        grainLayer.contents = nil
        loadedBaseAssetName = nil
        loadedPrimaryAssetName = nil
        loadedSecondaryAssetName = nil
        loadedGrainAssetName = nil
    }

    private func syncStaticStates() {
        layoutStaticGeometry()
        primaryCausticLayer.opacity = Float(
            OpticalSceneMotionPolicy.causticOpacity(
                spec: currentSpec.primaryCaustic,
                lightFlow: lightFlow,
                pauseThreshold: currentSpec.pauseThreshold
            )
        )
        secondaryCausticLayer.opacity = Float(
            OpticalSceneMotionPolicy.causticOpacity(
                spec: currentSpec.secondaryCaustic,
                lightFlow: lightFlow,
                pauseThreshold: currentSpec.pauseThreshold
            )
        )
        grainLayer.isHidden = !grainEnabled
        grainLayer.opacity = grainEnabled ? Float(currentSpec.grainOpacity) : 0
    }

    private func layoutStaticGeometry() {
        baseLayer.frame = bounds

        configureCausticRestGeometry(primaryCausticLayer, spec: currentSpec.primaryCaustic)
        configureCausticRestGeometry(secondaryCausticLayer, spec: currentSpec.secondaryCaustic)

        let grainWidth = max(OpticalAssetStore.tiledGrainCanvasPointSize.width, bounds.width + 128)
        let grainHeight = max(OpticalAssetStore.tiledGrainCanvasPointSize.height, bounds.height + 200)
        grainLayer.bounds = CGRect(x: 0, y: 0, width: grainWidth, height: grainHeight)
        grainLayer.position = CGPoint(x: bounds.midX, y: bounds.midY)
    }

    private func configureCausticRestGeometry(_ layer: CALayer, spec: OpticalCausticSpec) {
        layer.bounds = CGRect(
            x: 0,
            y: 0,
            width: bounds.width * spec.overscanWidthScale,
            height: bounds.height * spec.overscanHeightScale
        )
        layer.position = OpticalSceneMotionPolicy.restPosition(spec: spec, in: bounds)
        let radians = spec.baseRotationDegrees * .pi / 180
        layer.transform = CATransform3DMakeRotation(radians, 0, 0, 1)
    }

    private func installCausticAnimations() {
        let primaryGroup = makeCausticAnimationGroup(
            spec: currentSpec.primaryCaustic,
            phaseBias: 0.35
        )
        primaryCausticLayer.add(primaryGroup, forKey: Self.causticMotionAnimationKey)

        let secondaryGroup = makeCausticAnimationGroup(
            spec: currentSpec.secondaryCaustic,
            phaseBias: 1.92
        )
        secondaryCausticLayer.add(secondaryGroup, forKey: Self.causticMotionAnimationKey)
    }

    private func syncGrainStepAnimation(forceRebuild: Bool) {
        guard grainEnabled else {
            grainLayer.removeAnimation(forKey: Self.grainStepAnimationKey)
            return
        }
        if forceRebuild || grainLayer.animation(forKey: Self.grainStepAnimationKey) == nil {
            grainLayer.add(makeGrainStepAnimation(), forKey: Self.grainStepAnimationKey)
        }
    }

    private func makeCausticAnimationGroup(
        spec: OpticalCausticSpec,
        phaseBias: Double
    ) -> CAAnimationGroup {
        let keyTimes = OpticalSceneMotionPolicy.orbitKeyTimes().map { NSNumber(value: $0) }
        let positions = OpticalSceneMotionPolicy.orbitPositions(
            spec: spec,
            in: bounds,
            lightFlow: lightFlow,
            pauseThreshold: currentSpec.pauseThreshold,
            phaseBias: phaseBias
        )
        let rotations = OpticalSceneMotionPolicy.orbitRotationsRadians(
            spec: spec,
            lightFlow: lightFlow,
            pauseThreshold: currentSpec.pauseThreshold,
            phaseBias: phaseBias
        )
        let scales = OpticalSceneMotionPolicy.orbitScalePairs(
            spec: spec,
            lightFlow: lightFlow,
            pauseThreshold: currentSpec.pauseThreshold,
            phaseBias: phaseBias
        )
        let opacities = OpticalSceneMotionPolicy.orbitOpacities(
            spec: spec,
            lightFlow: lightFlow,
            pauseThreshold: currentSpec.pauseThreshold,
            phaseBias: phaseBias
        )

        let positionAnim = CAKeyframeAnimation(keyPath: "position")
        positionAnim.values = positions.map { NSValue(point: $0) }
        positionAnim.keyTimes = keyTimes
        positionAnim.calculationMode = .linear

        let rotationAnim = CAKeyframeAnimation(keyPath: "transform.rotation.z")
        rotationAnim.values = rotations
        rotationAnim.keyTimes = keyTimes
        rotationAnim.calculationMode = .linear

        let scaleXAnim = CAKeyframeAnimation(keyPath: "transform.scale.x")
        scaleXAnim.values = scales.map(\.scaleX)
        scaleXAnim.keyTimes = keyTimes
        scaleXAnim.calculationMode = .linear

        let scaleYAnim = CAKeyframeAnimation(keyPath: "transform.scale.y")
        scaleYAnim.values = scales.map(\.scaleY)
        scaleYAnim.keyTimes = keyTimes
        scaleYAnim.calculationMode = .linear

        let opacityAnim = CAKeyframeAnimation(keyPath: "opacity")
        opacityAnim.values = opacities
        opacityAnim.keyTimes = keyTimes
        opacityAnim.calculationMode = .linear

        let group = CAAnimationGroup()
        group.animations = [positionAnim, rotationAnim, scaleXAnim, scaleYAnim, opacityAnim]
        // Non-zero beginTime anchors the group to layer local time 0 instead of latching commit time.
        group.beginTime = 1e-9
        group.duration = max(spec.cycleDuration, 1)
        group.repeatCount = .infinity
        group.isRemovedOnCompletion = false
        return group
    }

    private func makeGrainStepAnimation() -> CAKeyframeAnimation {
        let positions = OpticalSceneMotionPolicy.grainStepPositions(
            in: bounds,
            maxExcursion: OpticalAssetStore.grainMaxExcursion
        )
        let keyTimes = OpticalSceneMotionPolicy.grainStepKeyTimes().map { NSNumber(value: $0) }
        let animation = CAKeyframeAnimation(keyPath: "position")
        animation.values = positions.map { NSValue(point: $0) }
        animation.keyTimes = keyTimes
        animation.calculationMode = .discrete
        animation.beginTime = 1e-9
        animation.duration = max(currentSpec.grainCycleDuration, 0.25)
        animation.repeatCount = .infinity
        animation.isRemovedOnCompletion = false
        return animation
    }

    private func captureRunningPhases(at now: CFTimeInterval) {
        guard currentPlaybackSpeed > 0 else { return }
        primaryPhase = normalizedTime(
            primaryCausticLayer.convertTime(now, from: nil),
            cycle: currentSpec.primaryCaustic.cycleDuration
        )
        secondaryPhase = normalizedTime(
            secondaryCausticLayer.convertTime(now, from: nil),
            cycle: currentSpec.secondaryCaustic.cycleDuration
        )
        grainPhase = normalizedTime(
            grainLayer.convertTime(now, from: nil),
            cycle: currentSpec.grainCycleDuration
        )
    }

    private func applyPlaybackSpeed(_ speed: Double, at now: CFTimeInterval) {
        currentPlaybackSpeed = speed
        startLayerClock(
            primaryCausticLayer,
            phase: primaryPhase,
            cycle: currentSpec.primaryCaustic.cycleDuration,
            speed: speed,
            now: now
        )
        startLayerClock(
            secondaryCausticLayer,
            phase: secondaryPhase,
            cycle: currentSpec.secondaryCaustic.cycleDuration,
            speed: speed,
            now: now
        )
        if grainEnabled {
            startLayerClock(
                grainLayer,
                phase: grainPhase,
                cycle: currentSpec.grainCycleDuration,
                speed: min(max(speed, 0.65), 1.35),
                now: now
            )
        } else {
            resetLayerClock(grainLayer, phase: grainPhase, cycle: currentSpec.grainCycleDuration)
        }
    }

    private func startLayerClock(
        _ layer: CALayer,
        phase: Double,
        cycle: Double,
        speed: Double,
        now: CFTimeInterval
    ) {
        let safeSpeed = max(speed, 0.0001)
        let offsetSeconds = phase * max(cycle, 0.25)
        layer.speed = Float(safeSpeed)
        layer.timeOffset = 0
        layer.beginTime = 0
        let parentNow = convertTime(now, from: nil)
        layer.beginTime = parentNow - offsetSeconds / safeSpeed
    }

    private func resetLayerClock(_ layer: CALayer, phase: Double, cycle: Double) {
        layer.speed = 0
        layer.beginTime = 0
        layer.timeOffset = phase * max(cycle, 0.25)
    }

    private func stopAnimations() {
        currentPlaybackSpeed = 0
        primaryCausticLayer.removeAnimation(forKey: Self.causticMotionAnimationKey)
        secondaryCausticLayer.removeAnimation(forKey: Self.causticMotionAnimationKey)
        grainLayer.removeAnimation(forKey: Self.grainStepAnimationKey)
        resetLayerClock(
            primaryCausticLayer,
            phase: primaryPhase,
            cycle: currentSpec.primaryCaustic.cycleDuration
        )
        resetLayerClock(
            secondaryCausticLayer,
            phase: secondaryPhase,
            cycle: currentSpec.secondaryCaustic.cycleDuration
        )
        resetLayerClock(
            grainLayer,
            phase: grainPhase,
            cycle: currentSpec.grainCycleDuration
        )
    }

    private func normalizedTime(_ elapsed: CFTimeInterval, cycle: Double) -> Double {
        let safeCycle = max(cycle, 0.25)
        let remainder = (elapsed / safeCycle).truncatingRemainder(dividingBy: 1.0)
        return remainder >= 0 ? remainder : remainder + 1.0
    }
}
