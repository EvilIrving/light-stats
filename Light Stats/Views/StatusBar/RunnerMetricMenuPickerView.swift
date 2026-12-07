import AppKit
import QuartzCore

final class RunnerStatusMenuHeaderView: NSView {

    private enum Metrics {
        static let defaultWidth: CGFloat = 292
        static let height: CGFloat = 26
        static let horizontalInset: CGFloat = 14
    }

    private let titleLabel: NSTextField
    private let detailLabel: NSTextField

    init(title: String, detail: String, width: CGFloat = Metrics.defaultWidth) {
        self.titleLabel = NSTextField(labelWithString: title)
        self.detailLabel = NSTextField(labelWithString: detail)
        super.init(frame: NSRect(x: 0, y: 0, width: width, height: Metrics.height))
        configureSubviews()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func update(detail: String) {
        detailLabel.stringValue = detail
    }

    private func configureSubviews() {
        titleLabel.font = .systemFont(ofSize: 12, weight: .semibold)
        titleLabel.textColor = .labelColor
        titleLabel.lineBreakMode = .byTruncatingTail
        titleLabel.translatesAutoresizingMaskIntoConstraints = false
        titleLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        detailLabel.font = .monospacedDigitSystemFont(ofSize: 11, weight: .regular)
        detailLabel.textColor = .secondaryLabelColor
        detailLabel.alignment = .right
        detailLabel.lineBreakMode = .byClipping
        detailLabel.translatesAutoresizingMaskIntoConstraints = false
        detailLabel.setContentCompressionResistancePriority(.required, for: .horizontal)
        detailLabel.setContentHuggingPriority(.required, for: .horizontal)

        addSubview(titleLabel)
        addSubview(detailLabel)

        NSLayoutConstraint.activate([
            titleLabel.leadingAnchor.constraint(equalTo: leadingAnchor, constant: Metrics.horizontalInset),
            titleLabel.centerYAnchor.constraint(equalTo: centerYAnchor),
            titleLabel.trailingAnchor.constraint(lessThanOrEqualTo: detailLabel.leadingAnchor, constant: -8),
            detailLabel.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -Metrics.horizontalInset),
            detailLabel.centerYAnchor.constraint(equalTo: centerYAnchor)
        ])
    }
}

final class RunnerMetricMenuPickerView: NSView {

    private enum Metrics {
        static let defaultWidth: CGFloat = 292
        static let height: CGFloat = 50
        static let horizontalInset: CGFloat = 14
        static let topInset: CGFloat = 3
        static let barHeight: CGFloat = 22
    }

    private let titleLabel: NSTextField
    private let segmentBar: RunnerMenuSegmentBarView

    init(
        selectedMetric: RunnerDriverMetric,
        width: CGFloat = Metrics.defaultWidth,
        onSelect: @escaping (RunnerDriverMetric) -> Void
    ) {
        self.titleLabel = NSTextField(labelWithString: "statusBarRunner.driverMetric".localized)
        let metrics = RunnerDriverMetric.allCases
        let initialIndex = metrics.firstIndex(of: selectedMetric) ?? 0
        self.segmentBar = RunnerMenuSegmentBarView(
            labels: metrics.map { $0.shortTitleKey.localized },
            selectedIndex: initialIndex
        )
        super.init(frame: NSRect(x: 0, y: 0, width: width, height: Metrics.height))

        segmentBar.onPick = { index in
            guard metrics.indices.contains(index) else { return }
            onSelect(metrics[index])
        }
        configureSubviews()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    private func configureSubviews() {
        titleLabel.font = .systemFont(ofSize: 11, weight: .medium)
        titleLabel.textColor = .secondaryLabelColor
        titleLabel.translatesAutoresizingMaskIntoConstraints = false

        segmentBar.translatesAutoresizingMaskIntoConstraints = false

        addSubview(titleLabel)
        addSubview(segmentBar)

        NSLayoutConstraint.activate([
            titleLabel.leadingAnchor.constraint(equalTo: leadingAnchor, constant: Metrics.horizontalInset),
            titleLabel.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -Metrics.horizontalInset),
            titleLabel.topAnchor.constraint(equalTo: topAnchor, constant: Metrics.topInset),

            segmentBar.leadingAnchor.constraint(equalTo: leadingAnchor, constant: Metrics.horizontalInset),
            segmentBar.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -Metrics.horizontalInset),
            segmentBar.topAnchor.constraint(equalTo: titleLabel.bottomAnchor, constant: 5),
            segmentBar.heightAnchor.constraint(equalToConstant: Metrics.barHeight)
        ])
    }
}

private final class RunnerMenuSegmentBarView: NSView {

    private enum Chrome {
        static let barHeight: CGFloat = 22
        static let cornerRadius: CGFloat = 6
        static let inset: CGFloat = 2
        static let dividerHeight: CGFloat = 8
    }

    private let labels: [String]
    private var selectedIndex: Int {
        didSet {
            needsDisplay = true
            syncSelector(animated: true)
        }
    }
    var onPick: ((Int) -> Void)?

    private let selector: RunnerSegmentSpring
    private var lastIndex: Int?
    private var hoverIndex: Int? { didSet { needsDisplay = true } }
    private var hoverTracking: NSTrackingArea?

    init(labels: [String], selectedIndex: Int) {
        self.labels = labels
        self.selectedIndex = selectedIndex
        self.selector = RunnerSegmentSpring(position: CGFloat(selectedIndex))
        self.lastIndex = selectedIndex
        super.init(frame: .zero)
        selector.onChange = { [weak self] in self?.needsDisplay = true }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window == nil {
            selector.stop()
        }
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let hoverTracking {
            removeTrackingArea(hoverTracking)
        }
        let area = NSTrackingArea(
            rect: bounds,
            options: [.mouseMoved, .mouseEnteredAndExited, .activeAlways, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        hoverTracking = area
    }

    override func resetCursorRects() {
        addCursorRect(bounds, cursor: .pointingHand)
    }

    override func draw(_ dirtyRect: NSRect) {
        guard !labels.isEmpty else { return }
        let bar = barRect()
        let count = labels.count
        let current = labels.indices.contains(selectedIndex) ? selectedIndex : nil
        let activeFill = NSColor.controlAccentColor

        NSColor.labelColor.withAlphaComponent(0.07).setFill()
        NSBezierPath(roundedRect: bar, xRadius: Chrome.cornerRadius, yRadius: Chrome.cornerRadius).fill()

        drawDividers(in: bar, count: count)

        if let hoverIndex, hoverIndex != current {
            let hoverRect = segmentRect(atPosition: CGFloat(hoverIndex), count: count, in: bar)
                .insetBy(dx: 1, dy: 1)
            fillPill(in: hoverRect, color: activeFill.withAlphaComponent(0.14))
        }

        for index in 0..<count where index != current {
            let segment = segmentRect(atPosition: CGFloat(index), count: count, in: bar)
            let labelColor: NSColor = (hoverIndex == index) ? .labelColor : .secondaryLabelColor
            drawLabel(labels[index], in: segment, color: labelColor, selected: false)
        }

        if let current {
            let activeRect = segmentRect(atPosition: selector.position, count: count, in: bar)
            fillPill(in: activeRect, color: activeFill)
            drawLabel(labels[current], in: activeRect, color: .white, selected: true)
        }
    }

    override func mouseDown(with event: NSEvent) {
        let x = convert(event.locationInWindow, from: nil).x
        hoverIndex = index(at: x)
        pick(at: x)
    }

    override func mouseDragged(with event: NSEvent) {
        let x = convert(event.locationInWindow, from: nil).x
        hoverIndex = index(at: x)
        pick(at: x)
    }

    override func mouseMoved(with event: NSEvent) {
        hoverIndex = index(at: convert(event.locationInWindow, from: nil).x)
    }

    override func mouseExited(with event: NSEvent) {
        hoverIndex = nil
    }

    private func barRect() -> NSRect {
        let height = min(bounds.height, Chrome.barHeight)
        return NSRect(x: 0, y: (bounds.height - height) / 2, width: bounds.width, height: height)
    }

    private func segmentRect(atPosition position: CGFloat, count: Int, in bar: NSRect) -> NSRect {
        guard count > 0 else { return .zero }
        let inner = bar.insetBy(dx: Chrome.inset, dy: Chrome.inset)
        let segWidth = inner.width / CGFloat(count)
        let clamped = max(0, min(CGFloat(count - 1), position))
        return NSRect(x: inner.minX + segWidth * clamped, y: inner.minY, width: segWidth, height: inner.height)
    }

    private func drawDividers(in bar: NSRect, count: Int) {
        guard count > 1 else { return }
        let inner = bar.insetBy(dx: Chrome.inset, dy: Chrome.inset)
        let segWidth = inner.width / CGFloat(count)
        let midY = bar.midY
        NSColor.labelColor.withAlphaComponent(0.12).setStroke()
        for index in 1..<count {
            let x = (inner.minX + segWidth * CGFloat(index)).rounded(.toNearestOrAwayFromZero)
            let path = NSBezierPath()
            path.move(to: NSPoint(x: x, y: midY - Chrome.dividerHeight / 2))
            path.line(to: NSPoint(x: x, y: midY + Chrome.dividerHeight / 2))
            path.lineWidth = 1
            path.stroke()
        }
    }

    private func fillPill(in rect: NSRect, color: NSColor) {
        let radius = max(0, Chrome.cornerRadius - Chrome.inset)
        color.setFill()
        NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius).fill()
    }

    private func drawLabel(_ text: String, in rect: NSRect, color: NSColor, selected: Bool) {
        let font = NSFont.systemFont(ofSize: 11, weight: selected ? .semibold : .medium)
        let attrs: [NSAttributedString.Key: Any] = [
            .font: font,
            .foregroundColor: color
        ]
        let size = (text as NSString).size(withAttributes: attrs)
        let origin = NSPoint(
            x: rect.midX - size.width / 2,
            y: rect.midY - size.height / 2
        )
        (text as NSString).draw(at: origin, withAttributes: attrs)
    }

    private func pick(at x: CGFloat) {
        guard let next = index(at: x), next != selectedIndex else { return }
        selectedIndex = next
        onPick?(next)
    }

    private func index(at x: CGFloat) -> Int? {
        guard !labels.isEmpty else { return nil }
        let inner = barRect().insetBy(dx: Chrome.inset, dy: 0)
        guard inner.width > 0 else { return nil }
        let ratio = (x - inner.minX) / inner.width
        return max(0, min(labels.count - 1, Int(floor(ratio * CGFloat(labels.count)))))
    }

    private func syncSelector(animated: Bool) {
        guard labels.indices.contains(selectedIndex) else { return }
        if animated, window != nil, !ReduceMotionPreference.isEnabled, let lastIndex, lastIndex != selectedIndex {
            selector.animate(to: CGFloat(selectedIndex))
        } else {
            selector.snap(to: CGFloat(selectedIndex))
        }
        lastIndex = selectedIndex
    }
}

/// Spring interpolation scheduled on `RunLoop.Mode.common` so the thumb continues animating
/// while AppKit holds the main run loop in `eventTracking` mode for an open `NSMenu`.
private final class RunnerSegmentSpring {
    private(set) var position: CGFloat
    var onChange: (() -> Void)?

    private var target: CGFloat
    private var velocity: CGFloat = 0
    private var timer: Timer?
    private var lastTick: TimeInterval = 0
    private var startedAt: TimeInterval = 0

    private static let stiffness: CGFloat = 1400
    private static let damping: CGFloat = 42
    private static let frameInterval: TimeInterval = 1.0 / 60.0
    private static let maxDuration: TimeInterval = 0.6

    init(position: CGFloat = 0) {
        self.position = position
        self.target = position
    }

    deinit {
        timer?.invalidate()
    }

    func snap(to index: CGFloat) {
        stop()
        position = index
        target = index
        velocity = 0
        onChange?()
    }

    func animate(to index: CGFloat) {
        guard index != target else { return }
        target = index
        guard timer == nil else { return }
        startedAt = CACurrentMediaTime()
        lastTick = startedAt
        let nextTimer = Timer(timeInterval: Self.frameInterval, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.step()
            }
        }
        RunLoop.main.add(nextTimer, forMode: .common)
        timer = nextTimer
    }

    func stop() {
        timer?.invalidate()
        timer = nil
    }

    private func step() {
        let now = CACurrentMediaTime()
        let dt = min(max(CGFloat(now - lastTick), 1.0 / 240.0), 1.0 / 30.0)
        lastTick = now

        let acceleration = -Self.stiffness * (position - target) - Self.damping * velocity
        velocity += acceleration * dt
        position += velocity * dt

        let settled = abs(position - target) < 0.0015 && abs(velocity) < 0.02
        if settled || now - startedAt > Self.maxDuration {
            position = target
            velocity = 0
            stop()
        }
        onChange?()
    }
}
