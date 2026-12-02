import AppKit
import SwiftUI

struct OpticalSceneView: NSViewRepresentable {
    let spec: OpticalSceneSpec
    let grainEnabled: Bool
    let lightFlow: Double
    var cornerRadius: CGFloat = 12
    var isVisible: Bool = true

    func makeNSView(context: Context) -> OpticalSceneHostView {
        let view = OpticalSceneHostView()
        view.apply(
            spec: spec,
            grainEnabled: grainEnabled,
            lightFlow: lightFlow,
            cornerRadius: cornerRadius,
            isVisible: isVisible
        )
        return view
    }

    func updateNSView(_ nsView: OpticalSceneHostView, context: Context) {
        nsView.apply(
            spec: spec,
            grainEnabled: grainEnabled,
            lightFlow: lightFlow,
            cornerRadius: cornerRadius,
            isVisible: isVisible
        )
    }
}

final class OpticalSceneHostView: NSView {
    private let sceneLayer = OpticalSceneLayer()
    private var spec: OpticalSceneSpec = .inkNight
    private var grainEnabled = true
    private var lightFlow: Double = 0
    private var cornerRadius: CGFloat = 12
    private var isVisible = true
    private var accessibilityObserver: NSObjectProtocol?
    private var windowOcclusionObserver: NSObjectProtocol?

    override func makeBackingLayer() -> CALayer {
        sceneLayer
    }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        accessibilityObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.syncLayer()
            }
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    deinit {
        if let observer = accessibilityObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(observer)
        }
        if let observer = windowOcclusionObserver {
            NotificationCenter.default.removeObserver(observer)
        }
    }

    func apply(
        spec: OpticalSceneSpec,
        grainEnabled: Bool,
        lightFlow: Double,
        cornerRadius: CGFloat,
        isVisible: Bool
    ) {
        self.spec = spec
        self.grainEnabled = grainEnabled
        self.lightFlow = lightFlow
        self.cornerRadius = cornerRadius
        self.isVisible = isVisible
        syncLayer()
    }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        sceneLayer.frame = bounds
        syncLayer()
    }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        super.viewWillMove(toWindow: newWindow)
        if let observer = windowOcclusionObserver {
            NotificationCenter.default.removeObserver(observer)
            windowOcclusionObserver = nil
        }
        if let newWindow {
            windowOcclusionObserver = NotificationCenter.default.addObserver(
                forName: NSWindow.didChangeOcclusionStateNotification,
                object: newWindow,
                queue: .main
            ) { [weak self] _ in
                Task { @MainActor [weak self] in
                    self?.syncLayer()
                }
            }
        }
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        syncLayer()
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        syncLayer()
    }

    private func syncLayer() {
        let scale = window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2
        let windowShowing = window.map { $0.isVisible && $0.occlusionState.contains(.visible) } ?? false
        sceneLayer.update(
            spec: spec,
            grainEnabled: grainEnabled,
            lightFlow: lightFlow,
            cornerRadius: cornerRadius,
            isVisible: isVisible && windowShowing,
            reduceMotion: ReduceMotionPreference.isEnabled,
            contentsScale: scale
        )
    }
}
