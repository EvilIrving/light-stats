import AppKit
import QuartzCore
import SwiftUI

final class StatusBarRunnerLayer: CALayer {

    private let maskLayer = CALayer()
    private static let animationKey = "status-bar-runner-frames"
    private static let beginTimeAtZero: CFTimeInterval = 1e-100

    private var currentIsTemplate = true
    private var currentSpeed: Float = 0
    private var currentCycleDuration: CFTimeInterval = 1.0
    private var hasFrames = false

    override init() {
        super.init()
        configureDefaults()
    }

    override init(layer: Any) {
        super.init(layer: layer)
        guard let source = layer as? StatusBarRunnerLayer else { return }
        currentIsTemplate = source.currentIsTemplate
        currentSpeed = source.currentSpeed
        currentCycleDuration = source.currentCycleDuration
        hasFrames = source.hasFrames
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        configureDefaults()
    }

    deinit {
        removeAnimation(forKey: Self.animationKey)
        maskLayer.removeAnimation(forKey: Self.animationKey)
    }

    func configure(
        frames: [CGImage],
        isTemplate: Bool,
        displaySize: CGSize,
        tintColor: CGColor,
        flippedHorizontally: Bool,
        speed: Float
    ) {
        guard !frames.isEmpty else {
            stop()
            return
        }

        let keyTimes = (0..<frames.count).map { NSNumber(value: Double($0) / Double(frames.count)) }
        let duration = Double(frames.count) / RunnerSpeedPolicy.baselineFramesPerSecond

        let animation = CAKeyframeAnimation(keyPath: "contents")
        animation.values = frames
        animation.keyTimes = keyTimes
        animation.duration = duration
        animation.calculationMode = .discrete
        animation.repeatCount = .infinity
        animation.isRemovedOnCompletion = false
        animation.beginTime = Self.beginTimeAtZero
        animation.fillMode = .both

        CATransaction.begin()
        CATransaction.setDisableActions(true)

        removeAnimation(forKey: Self.animationKey)
        maskLayer.removeAnimation(forKey: Self.animationKey)

        contentsScale = 2.0
        maskLayer.contentsScale = 2.0
        contentsGravity = .resizeAspect
        maskLayer.contentsGravity = .resizeAspect
        anchorPoint = CGPoint(x: 0.5, y: 0.5)

        let previousOrigin = CGPoint(
            x: position.x - bounds.width * anchorPoint.x,
            y: position.y - bounds.height * anchorPoint.y
        )
        transform = CATransform3DIdentity
        bounds = CGRect(origin: .zero, size: displaySize)
        position = CGPoint(
            x: previousOrigin.x + displaySize.width * anchorPoint.x,
            y: previousOrigin.y + displaySize.height * anchorPoint.y
        )
        maskLayer.frame = CGRect(origin: .zero, size: displaySize)

        self.speed = 0
        self.timeOffset = 0
        self.beginTime = 0

        currentIsTemplate = isTemplate
        currentCycleDuration = duration
        hasFrames = true

        if isTemplate {
            contents = nil
            backgroundColor = tintColor
            mask = maskLayer
            maskLayer.contents = frames.first
            maskLayer.add(animation, forKey: Self.animationKey)
        } else {
            mask = nil
            backgroundColor = nil
            contents = frames.first
            add(animation, forKey: Self.animationKey)
        }

        transform = flippedHorizontally ? CATransform3DMakeScale(-1, 1, 1) : CATransform3DIdentity
        applyInitialSpeed(speed)

        CATransaction.commit()
    }

    func setTintColor(_ tintColor: CGColor) {
        guard currentIsTemplate else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        backgroundColor = tintColor
        CATransaction.commit()
    }

    func setFlippedHorizontally(_ flipped: Bool) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        transform = flipped ? CATransform3DMakeScale(-1, 1, 1) : CATransform3DIdentity
        CATransaction.commit()
    }

    func setSpeed(_ speed: Float) {
        let nextSpeed = max(speed, 0)
        guard hasFrames else {
            currentSpeed = nextSpeed
            return
        }

        if nextSpeed <= 0 {
            guard currentSpeed > 0 || self.speed != 0 || timeOffset != 0 || beginTime != 0 else { return }
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            self.speed = 0
            self.timeOffset = 0
            self.beginTime = 0
            currentSpeed = 0
            CATransaction.commit()
            return
        }

        if currentSpeed <= 0 {
            let now = CACurrentMediaTime()
            let parentTime = superlayer?.convertTime(now, from: nil) ?? now
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            self.timeOffset = 0
            self.beginTime = parentTime
            self.speed = nextSpeed
            currentSpeed = nextSpeed
            CATransaction.commit()
            return
        }

        guard abs(nextSpeed - currentSpeed) > 0.0001 else { return }

        let now = CACurrentMediaTime()
        let currentLayerTime = convertTime(now, from: nil)
        let wrappedOffset = normalizedOffset(currentLayerTime)
        let parentTime = superlayer?.convertTime(now, from: nil) ?? now

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        self.speed = 0
        self.timeOffset = wrappedOffset
        self.beginTime = parentTime
        self.speed = nextSpeed
        currentSpeed = nextSpeed
        CATransaction.commit()
    }

    func setDisplayBoundsSize(_ displaySize: CGSize) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        bounds = CGRect(origin: .zero, size: displaySize)
        maskLayer.frame = bounds
        CATransaction.commit()
    }

    func stop() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        removeAnimation(forKey: Self.animationKey)
        maskLayer.removeAnimation(forKey: Self.animationKey)
        mask = nil
        contents = nil
        maskLayer.contents = nil
        backgroundColor = nil
        transform = CATransform3DIdentity
        speed = 0
        timeOffset = 0
        beginTime = 0
        currentSpeed = 0
        currentCycleDuration = 1.0
        hasFrames = false
        CATransaction.commit()
    }

    private func configureDefaults() {
        contentsScale = 2.0
        maskLayer.contentsScale = 2.0
        contentsGravity = .resizeAspect
        maskLayer.contentsGravity = .resizeAspect
        anchorPoint = CGPoint(x: 0.5, y: 0.5)
        masksToBounds = true
        speed = 0
    }

    private func applyInitialSpeed(_ speed: Float) {
        let nextSpeed = max(speed, 0)
        if nextSpeed <= 0 {
            self.speed = 0
            self.timeOffset = 0
            self.beginTime = 0
            currentSpeed = 0
        } else {
            let now = CACurrentMediaTime()
            let parentTime = superlayer?.convertTime(now, from: nil) ?? now
            self.timeOffset = 0
            self.beginTime = parentTime
            self.speed = nextSpeed
            currentSpeed = nextSpeed
        }
    }

    private func normalizedOffset(_ value: CFTimeInterval) -> CFTimeInterval {
        guard currentCycleDuration > 0, value.isFinite else { return 0 }
        let remainder = value.truncatingRemainder(dividingBy: currentCycleDuration)
        return remainder >= 0 ? remainder : remainder + currentCycleDuration
    }
}

final class StatusBarRunnerCanvasView: NSView {

    let runnerLayer = StatusBarRunnerLayer()
    private var explicitDisplaySize: CGSize = .zero

    var allowsHitTesting = true
    var onEffectiveAppearanceChange: ((NSAppearance) -> Void)?

    /// Non-flipped coordinates ensure `CGImage` renders right-side-up identically inside both
    /// flipped `NSStatusBarButton` hosts and SwiftUI `NSViewRepresentable` views.
    override var isFlipped: Bool { false }

    override init(frame frameRect: NSRect = .zero) {
        super.init(frame: frameRect)
        configureLayers()
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        configureLayers()
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        allowsHitTesting ? super.hitTest(point) : nil
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        onEffectiveAppearanceChange?(effectiveAppearance)
    }

    override func layout() {
        super.layout()
        layoutLayers()
    }

    func configure(
        frames: [CGImage],
        isTemplate: Bool,
        displaySize: CGSize,
        tintColor: CGColor,
        flippedHorizontally: Bool,
        speed: Float
    ) {
        explicitDisplaySize = displaySize
        let fitted = resolvedDisplaySize()
        runnerLayer.configure(
            frames: frames,
            isTemplate: isTemplate,
            displaySize: fitted,
            tintColor: tintColor,
            flippedHorizontally: flippedHorizontally,
            speed: speed
        )
        layoutLayers()
    }

    func setTintColor(_ tintColor: CGColor) {
        runnerLayer.setTintColor(tintColor)
    }

    func setFlippedHorizontally(_ flipped: Bool) {
        runnerLayer.setFlippedHorizontally(flipped)
    }

    func setSpeed(_ speed: Float) {
        runnerLayer.setSpeed(speed)
    }

    func stop() {
        runnerLayer.stop()
    }

    private func configureLayers() {
        wantsLayer = true
        layer?.masksToBounds = false
        layer?.addSublayer(runnerLayer)
    }

    private func layoutLayers() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        let targetSize = resolvedDisplaySize()
        runnerLayer.setDisplayBoundsSize(targetSize)
        runnerLayer.position = CGPoint(x: bounds.midX, y: bounds.midY)
        CATransaction.commit()
    }

    private func resolvedDisplaySize() -> CGSize {
        let base = explicitDisplaySize
        guard base.width > 0, base.height > 0 else { return bounds.size }
        guard bounds.width > 0, bounds.height > 0 else { return base }
        let scale = min(1.0, min(bounds.width / base.width, bounds.height / base.height))
        return CGSize(width: base.width * scale, height: base.height * scale)
    }
}

struct StatusBarRunnerStageCanvas: NSViewRepresentable {
    let descriptor: StatusBarRunnerDescriptor
    let speed: Float
    var tintColor: Color = .primary
    var isFlippedHorizontally: Bool = false
    var scaleFactor: CGFloat = 1.0
    var catalog: StatusBarRunnerCatalog = .shared

    final class Coordinator {
        var lastRunnerID: String?
        var lastScaleFactor: CGFloat?
        var tintColor: Color = .primary
    }

    func makeCoordinator() -> Coordinator {
        Coordinator()
    }

    func makeNSView(context: Context) -> StatusBarRunnerCanvasView {
        let view = StatusBarRunnerCanvasView(frame: .zero)
        view.allowsHitTesting = false
        let coordinator = context.coordinator
        view.onEffectiveAppearanceChange = { [weak view] appearance in
            guard let view else { return }
            view.setTintColor(Self.resolvedCGColor(for: coordinator.tintColor, in: appearance))
        }
        return view
    }

    func updateNSView(_ nsView: StatusBarRunnerCanvasView, context: Context) {
        let coordinator = context.coordinator
        coordinator.tintColor = tintColor
        let resolvedTint = Self.resolvedCGColor(for: tintColor, in: nsView.effectiveAppearance)

        if coordinator.lastRunnerID != descriptor.id || coordinator.lastScaleFactor != scaleFactor {
            let frames = catalog.playbackFrames(for: descriptor)
            let displaySize = CGSize(
                width: descriptor.pointWidth * scaleFactor,
                height: descriptor.pointHeight * scaleFactor
            )
            nsView.configure(
                frames: frames,
                isTemplate: descriptor.isTemplate,
                displaySize: displaySize,
                tintColor: resolvedTint,
                flippedHorizontally: isFlippedHorizontally,
                speed: speed
            )
            coordinator.lastRunnerID = descriptor.id
            coordinator.lastScaleFactor = scaleFactor
        } else {
            nsView.setTintColor(resolvedTint)
            nsView.setFlippedHorizontally(isFlippedHorizontally)
            nsView.setSpeed(speed)
        }
    }

    static func dismantleNSView(_ nsView: StatusBarRunnerCanvasView, coordinator: Coordinator) {
        nsView.stop()
        coordinator.lastRunnerID = nil
        coordinator.lastScaleFactor = nil
    }

    private static func resolvedCGColor(for color: Color, in appearance: NSAppearance) -> CGColor {
        var cgColor = NSColor.labelColor.cgColor
        appearance.performAsCurrentDrawingAppearance {
            let nsColor = NSColor(color)
            cgColor = (nsColor.usingColorSpace(.sRGB) ?? nsColor).cgColor
        }
        return cgColor
    }
}
