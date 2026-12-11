//
//  WindowDragMonitorService.swift
//  Light Stats
//

import AppKit
import ApplicationServices
import CoreGraphics
import OSLog

/// A window that is currently being dragged.
///
/// `AXUIElement` is a Core Foundation type: immutable, safe to read from any thread, and not
/// `Sendable` as far as the compiler is concerned. Wrapping it states the intent — the element is
/// passed between the tap thread and the main actor, and neither of them mutates it.
nonisolated struct DraggedWindow: @unchecked Sendable {
    var element: AXUIElement
    var processID: pid_t
}

/// One reading of the drag, delivered to the main actor.
nonisolated struct WindowDragState: @unchecked Sendable {
    /// A window is actually being moved. Text selection, resizing, and clicking do not count.
    var isMoving: Bool
    var zone: SnapZoneResult
    /// Where the pointer is, in Accessibility space — the island hit-tests against this.
    var pointer: CGPoint
    /// The dragged window's frame as last sampled. Used as the origin the footprint grows from.
    var windowFrame: CGRect?
    /// The window's frame when the drag began.
    ///
    /// The drop path cannot prove "this was a window move" from a sample: sampling the frame costs an
    /// Accessibility round trip, so a flick that reaches the edge and releases inside one sample
    /// interval has no reading at all — and used to be discarded as if the gesture had never grabbed
    /// anything. Carrying the starting frame forward lets the placement path make that call at the
    /// moment it reads the window anyway.
    var initialFrame: CGRect?
    /// A frame sample saw the window change size, so the gesture is a resize, not a move.
    /// Only ever `true` from a reading; `false` means "not observed", not "not a resize".
    var isResizing: Bool
    var draggedWindow: DraggedWindow?

    static let idle = WindowDragState(
        isMoving: false,
        zone: .none,
        pointer: .zero,
        windowFrame: nil,
        initialFrame: nil,
        isResizing: false,
        draggedWindow: nil
    )
}

protocol WindowDragMonitoring: AnyObject {
    var isRunning: Bool { get }
    /// A drag is in progress; called on the main actor.
    var onUpdate: ((WindowDragState) -> Void)? { get set }
    /// A move ended. The main-actor controller resolves island hit-testing before edge fallback.
    var onDrop: ((WindowDragState) -> Void)? { get set }
    /// A drag ended with nothing armed.
    var onCancel: (() -> Void)? { get set }
    /// The dragged window was shaken sideways.
    var onShake: ((DraggedWindow) -> Void)? { get set }
    func start() -> Bool
    func stop()
    func setSuspended(_ suspended: Bool)
    func update(configuration: SnapConfiguration)
}

/// Watches the mouse for window drags and reports which screen edge the drag is arming.
///
/// This is the entry point the product was missing entirely: dragging a window to a screen edge is
/// the one snap gesture everybody already knows, and previously the only way to reach the engine
/// was to know that a two-finger swipe on a titlebar does something.
///
/// Three things keep it from becoming a performance problem:
///
/// - the tap is **listen-only**, so it can never swallow an event or slow the event stream down;
/// - edges and corners are decided from the **pointer**, which is already in the event, so no
///   Accessibility call happens per mouse event;
/// - the only AX work is resolving the dragged window once per drag and reading its frame at
///   roughly 15 Hz, both on the shared serial AX queue, never on the tap thread.
///
/// A drag only counts once the window's own frame has moved. That single test is what separates
/// moving a window from selecting text, resizing it, or clicking inside it — and it is why no
/// titlebar heuristic is needed here at all.
nonisolated final class WindowDragMonitorService: WindowDragMonitoring, @unchecked Sendable {

    private struct DragState {
        var downPoint: CGPoint?
        var downTime: TimeInterval = 0
        var window: DraggedWindow?
        var initialFrame: CGRect?
        var isMoving = false
        var isResizing = false
        var lastZone: SnapZoneResult = .none
        var lastPointerSample: TimeInterval = 0
        var lastFrameSample: TimeInterval = 0
        var frameSamplePending = false
        var resolveInFlight = false
        var resolveAttempts = 0
        var lastResolveAt: TimeInterval = 0
        /// Why the last eligibility read refused the window, kept until the drag ends.
        ///
        /// The refusal used to be logged where it happened, which is once per resolve attempt —
        /// five or six identical lines for one drag. That is how the journal came to look like
        /// hundreds of rejected windows when it was tens of rejected drags, and it is the number a
        /// reader uses to decide whether the filter is too strict.
        var lastRejection: String?
        var lastPoint: CGPoint?
        var lastFrame: CGRect?
        var lastPublishedPoint: CGPoint?
        var pendingDropPoint: CGPoint?
    }

    private let logger = AppLogger(category: "WindowDrag")
    private let stateLock = NSLock()
    private let configurationBox = SnapConfigurationBox()

    private var running = false
    private var suspended = false
    private var dragState = DragState()
    private var generation: UInt64 = 0
    private var tapGeneration: UInt64 = 0
    private var shakeDetector = DragShakeDetector()

    private var tapRunLoop: CFRunLoop?
    private var tapThread: Thread?
    private var eventTap: CFMachPort?

    /// Pointer sampling interval. Every event is cheap, but the zone only changes at a rate a person
    /// can perceive, so there is no reason to recompute it faster than this.
    private let pointerSampleInterval: TimeInterval = 1.0 / 60
    /// Frame sampling interval. This is the only expensive call in the loop.
    private let frameSampleInterval: TimeInterval = 1.0 / 30
    /// Movement below this is noise from a click, not a drag.
    private let activationDistance: CGFloat = 4
    /// Below this the window has not really moved.
    private let movementTolerance: CGFloat = 2
    /// How many times to look for the dragged window before accepting that there is not one.
    private let maximumResolveAttempts = 5
    /// Gap between those attempts.
    private let resolveRetryInterval: TimeInterval = 0.08

    var onUpdate: ((WindowDragState) -> Void)?
    var onDrop: ((WindowDragState) -> Void)?
    var onCancel: (() -> Void)?
    var onShake: ((DraggedWindow) -> Void)?

    deinit {
        stop()
    }

    nonisolated var isRunning: Bool {
        stateLock.lock(); defer { stateLock.unlock() }
        return running
    }

    nonisolated func update(configuration: SnapConfiguration) {
        configurationBox.update(configuration)
    }

    // MARK: - Lifecycle

    nonisolated func start() -> Bool {
        guard !isRunning else { return true }
        guard AccessibilityPermission.isTrusted(prompt: false) else { return false }

        stateLock.lock()
        guard !running else { stateLock.unlock(); return true }
        dragState = DragState()
        running = true
        tapGeneration &+= 1
        let tapGen = tapGeneration
        let thread = Thread { [weak self] in self?.runTapLoop(generation: tapGen) }
        thread.name = "com.lightstats.window-drag-monitor"
        thread.qualityOfService = .userInteractive
        tapThread = thread
        stateLock.unlock()

        thread.start()
        return true
    }

    nonisolated func stop() {
        stateLock.lock()
        guard running else { stateLock.unlock(); return }
        running = false
        generation &+= 1
        tapGeneration &+= 1
        dragState = DragState()
        let loop = tapRunLoop
        tapRunLoop = nil
        tapThread = nil
        eventTap = nil
        stateLock.unlock()

        if let loop {
            CFRunLoopStop(loop)
            CFRunLoopWakeUp(loop)
        }
        publish(.idle)
    }

    /// Temporarily ignores drags — used while one of our own panels is open or a sheet is up.
    nonisolated func setSuspended(_ suspended: Bool) {
        stateLock.lock()
        self.suspended = suspended
        if suspended {
            generation &+= 1
            dragState = DragState()
        }
        stateLock.unlock()
        if suspended { publish(.idle) }
    }

    // MARK: - Tap

    private func isRunning(tapGeneration expected: UInt64) -> Bool {
        stateLock.lock(); defer { stateLock.unlock() }
        return running && tapGeneration == expected
    }

    private func runTapLoop(generation tapGen: UInt64) {
        guard isRunning(tapGeneration: tapGen), let (tap, source) = makeTap() else {
            stateLock.lock()
            if tapGeneration == tapGen {
                running = false
                tapThread = nil
            }
            stateLock.unlock()
            return
        }

        let runLoop = CFRunLoopGetCurrent()
        CFRunLoopAddSource(runLoop, source, .commonModes)
        CGEvent.tapEnable(tap: tap, enable: true)

        stateLock.lock()
        let shouldRun = running && tapGeneration == tapGen
        if shouldRun {
            tapRunLoop = runLoop
            eventTap = tap
        }
        stateLock.unlock()

        if shouldRun {
            logger.info("Window drag monitor started")
            while isRunning(tapGeneration: tapGen) {
                let result = CFRunLoopRunInMode(.defaultMode, 1.0e10, false)
                if result == .stopped || result == .finished { break }
            }
        }

        CGEvent.tapEnable(tap: tap, enable: false)
        CFRunLoopRemoveSource(runLoop, source, .commonModes)
        CFMachPortInvalidate(tap)
        stateLock.lock()
        if tapGeneration == tapGen {
            tapRunLoop = nil
            tapThread = nil
            eventTap = nil
            running = false
        }
        stateLock.unlock()
        logger.info("Window drag monitor stopped")
    }

    private func makeTap() -> (CFMachPort, CFRunLoopSource)? {
        let mask: CGEventMask =
            (1 << CGEventType.leftMouseDown.rawValue)
            | (1 << CGEventType.leftMouseDragged.rawValue)
            | (1 << CGEventType.leftMouseUp.rawValue)

        let callback: CGEventTapCallBack = { _, type, event, refcon in
            guard let refcon else { return Unmanaged.passUnretained(event) }
            let service = Unmanaged<WindowDragMonitorService>.fromOpaque(refcon).takeUnretainedValue()
            service.handle(type: type, event: event)
            return Unmanaged.passUnretained(event)
        }

        guard let tap = CGEvent.tapCreate(
            tap: .cgSessionEventTap,
            place: .tailAppendEventTap,
            options: .listenOnly,
            eventsOfInterest: mask,
            callback: callback,
            userInfo: Unmanaged.passUnretained(self).toOpaque()
        ) else {
            logger.error("Failed to create window drag event tap")
            return nil
        }
        guard let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0) else {
            logger.error("Failed to create run loop source for window drag tap")
            return nil
        }
        return (tap, source)
    }

    // MARK: - Events

    private func handle(type: CGEventType, event: CGEvent) {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            stateLock.lock()
            let activeTap = running ? eventTap : nil
            stateLock.unlock()
            guard let activeTap else { return }
            CGEvent.tapEnable(tap: activeTap, enable: true)
            EventTapDiagnostics.recordDisabled(tap: "windowDrag", type: type)
            cancelDrag()
            return
        }

        stateLock.lock()
        let isSuspended = suspended
        let isRunning = running
        stateLock.unlock()
        guard isRunning, !isSuspended else { return }

        // `CGEvent.location` is already in the top-left-origin coordinate system Accessibility uses
        // — unlike `NSEvent.mouseLocation`, which is Cocoa. Flipping it here would mirror every
        // gesture vertically.
        let point = event.location

        switch type {
        case .leftMouseDown:
            beginDrag(at: point)
        case .leftMouseDragged:
            continueDrag(at: point)
        case .leftMouseUp:
            endDrag(at: point)
        default:
            break
        }
    }

    private func beginDrag(at point: CGPoint) {
        let now = ProcessInfo.processInfo.systemUptime
        stateLock.lock()
        generation &+= 1
        dragState = DragState(
            downPoint: point,
            downTime: now
        )
        shakeDetector.reset()
        stateLock.unlock()
    }

    private func continueDrag(at point: CGPoint) {
        let now = ProcessInfo.processInfo.systemUptime

        stateLock.lock()
        guard let downPoint = dragState.downPoint, dragState.pendingDropPoint == nil else {
            stateLock.unlock()
            return
        }
        guard hypot(point.x - downPoint.x, point.y - downPoint.y) >= activationDistance else {
            stateLock.unlock()
            return
        }
        let targetResolvePoint = WindowDragResolvePolicy.resolvePoint(
            downPoint: downPoint,
            currentPoint: point,
            hasResolvedWindow: dragState.window != nil,
            resolveInFlight: dragState.resolveInFlight,
            resolveAttempts: dragState.resolveAttempts,
            lastResolveAt: dragState.lastResolveAt,
            now: now,
            activationDistance: activationDistance,
            maximumAttempts: maximumResolveAttempts,
            retryInterval: resolveRetryInterval
        )
        if targetResolvePoint != nil {
            dragState.resolveAttempts += 1
            dragState.lastResolveAt = now
            dragState.resolveInFlight = true
        }
        let shouldSamplePointer = dragState.isMoving && now - dragState.lastPointerSample >= pointerSampleInterval
        if shouldSamplePointer { dragState.lastPointerSample = now }
        let shouldSampleFrame = dragState.window != nil
            && !dragState.isResizing
            && !dragState.frameSamplePending
            && now - dragState.lastFrameSample >= frameSampleInterval
        if shouldSampleFrame {
            dragState.lastFrameSample = now
            dragState.frameSamplePending = true
        }
        let previousPoint = dragState.lastPoint
        dragState.lastPoint = point
        let window = dragState.window
        let isMoving = dragState.isMoving
        stateLock.unlock()

        if let targetResolvePoint {
            resolveWindow(at: targetResolvePoint)
        }
        // Pointer work first: it is pure arithmetic, and it is what actually decides the zone.
        if shouldSamplePointer {
            updateZone(pointer: point, window: window)
        }
        if let window, shouldSampleFrame {
            sampleFrame(for: window)
        }
        if isMoving, let window, let previousPoint, configurationBox.current().isShakeToHideEnabled {
            detectShake(from: previousPoint, to: point, window: window, at: now)
        }
    }

    /// Feeds the shake detector and reports a completed shake.
    ///
    /// Only the horizontal component matters; a vertical shake is not the gesture, and feeding both
    /// would let a fast drag up the screen accumulate reversals.
    private func detectShake(from previous: CGPoint, to current: CGPoint, window: DraggedWindow, at time: TimeInterval) {
        if shakeDetector.update(horizontalDelta: current.x - previous.x, at: time) {
            let token = currentGeneration()
            Task { @MainActor [weak self] in
                guard let self, self.isCurrent(token) else { return }
                self.onShake?(window)
            }
        }
    }

    private func endDrag(at point: CGPoint) {
        let configuration = configurationBox.current()
        stateLock.lock()
        if let downPoint = dragState.downPoint,
           dragState.window == nil,
           dragState.resolveInFlight,
           hypot(point.x - downPoint.x, point.y - downPoint.y) >= activationDistance {
            let zone = ScreenGeometryProvider.screen(containing: point).map {
                SnapZonePolicy.result(
                    pointer: point,
                    screen: $0,
                    configuration: configuration.effectiveZones,
                    previous: dragState.lastZone
                )
            } ?? .none
            if zone.target != nil || zone.isIslandActive {
                dragState.pendingDropPoint = point
                dragState.lastZone = zone
                stateLock.unlock()
                shakeDetector.reset()
                return
            }
        }
        let state = dragState
        generation &+= 1
        let token = generation
        dragState = DragState()
        stateLock.unlock()
        shakeDetector.reset()

        guard let downPoint = state.downPoint else { return }
        if let reason = state.lastRejection, state.resolveAttempts > 0 {
            DiagnosticLogService.record(category: "windowManagement", action: "dragRejected", fields: [
                "reasonCode": reason,
                "attempts": String(state.resolveAttempts)
            ])
        }
        let movedDistance = hypot(point.x - downPoint.x, point.y - downPoint.y)
        let canFastDrop = state.window != nil && !state.isResizing && movedDistance >= activationDistance
        guard state.isMoving || canFastDrop else { return }

        let zone = ScreenGeometryProvider.screen(containing: point).map {
            SnapZonePolicy.result(
                pointer: point,
                screen: $0,
                configuration: configuration.effectiveZones,
                previous: state.lastZone
            )
        } ?? .none
        guard state.isMoving || zone.target != nil || zone.isIslandActive else { return }
        deliverDrop(
            point: point,
            zone: zone,
            window: state.window,
            windowFrame: state.lastFrame,
            initialFrame: state.initialFrame,
            isResizing: state.isResizing,
            token: token
        )
    }

    private func deliverDrop(
        point: CGPoint,
        zone: SnapZoneResult,
        window: DraggedWindow?,
        windowFrame: CGRect?,
        initialFrame: CGRect?,
        isResizing: Bool,
        token: UInt64
    ) {
        let drop = WindowDragState(
            isMoving: !isResizing,
            zone: zone,
            pointer: point,
            windowFrame: windowFrame,
            initialFrame: initialFrame,
            isResizing: isResizing,
            draggedWindow: window
        )
        Task { @MainActor [weak self] in
            guard let self, self.isCurrent(token) else { return }
            if drop.draggedWindow != nil, !drop.isResizing {
                self.onDrop?(drop)
            } else {
                self.onCancel?()
            }
            self.onUpdate?(.idle)
        }
    }

    private func cancelDrag() {
        stateLock.lock()
        let hadWindow = dragState.window != nil
        generation &+= 1
        dragState = DragState()
        stateLock.unlock()
        if hadWindow { notifyCancel() }
        publish(.idle)
    }

    private func notifyCancel() {
        let token = currentGeneration()
        Task { @MainActor [weak self] in
            guard let self, self.isCurrent(token) else { return }
            self.onCancel?()
        }
    }
}

// MARK: - Accessibility work

nonisolated extension WindowDragMonitorService {

    /// Resolves the window under the mouse-down point, off the tap thread.
    ///
    /// Resolving at the *down* point rather than at the current pointer position is deliberate: once
    /// the window starts moving, the pointer may be over the desktop or over another app entirely.
    private func resolveWindow(at point: CGPoint) {
        let token = currentGeneration()
        let requestedAt = ProcessInfo.processInfo.systemUptime
        AXCommandQueue.shared.async { [weak self] in
            guard let self, self.isCurrent(token) else { return }
            defer {
                self.stateLock.lock()
                if self.generation == token { self.dragState.resolveInFlight = false }
                self.stateLock.unlock()
            }
            // A hit test that lands on one of our own surfaces is answered on this very thread, and
            // AppKit's Accessibility entry points may only run on the main one. See `OwnSurfaceHitTest`.
            guard !OwnSurfaceHitTest.wouldResolveOwnUI(at: point) else { return }
            let configuration = self.configurationBox.current()

            var element: AXUIElement?
            let system = AXUIElementCreateSystemWide()
            AXUIElementSetMessagingTimeout(system, 0.08)
            let error = AXUIElementCopyElementAtPosition(
                system,
                Float(point.x),
                Float(point.y),
                &element
            )
            let hitWindow = error == .success ? element.flatMap { Self.windowElement(from: $0) } : nil
            guard let window = hitWindow ?? Self.windowFromServer(at: point),
                  let processID = AXElementReader.processIdentifier(of: window) else { return }
            // Never act on our own windows.
            guard processID != ProcessInfo.processInfo.processIdentifier else { return }

            AXUIElementSetMessagingTimeout(window, 0.06)
            let isFullScreen: Bool? = AXElementReader.attribute("AXFullScreen", from: window)
            let candidate = SnapWindowCandidate(
                role: AXElementReader.attribute(kAXRoleAttribute, from: window),
                subrole: AXElementReader.attribute(kAXSubroleAttribute, from: window),
                title: AXElementReader.attribute(kAXTitleAttribute, from: window),
                bundleIdentifier: NSRunningApplication(processIdentifier: processID)?.bundleIdentifier,
                executableName: NSRunningApplication(processIdentifier: processID)?.executableURL?.lastPathComponent,
                frame: WindowFrameResolver.frame(of: window)?.frame,
                isMinimized: false,
                isFullScreen: isFullScreen == true
            )
            if let reason = SnapWindowEligibility.rejection(
                for: candidate, userExclusions: configuration.exclusionSet
            ) {
                self.stateLock.lock()
                if self.generation == token, self.dragState.downPoint != nil {
                    self.dragState.lastRejection = reason
                }
                self.stateLock.unlock()
                return
            }

            self.stateLock.lock()
            guard self.generation == token, self.dragState.downPoint != nil, self.dragState.window == nil else {
                self.stateLock.unlock()
                return
            }
            let resolved = DraggedWindow(element: window, processID: processID)
            let pendingDropPoint = self.dragState.pendingDropPoint
            let pendingZone = self.dragState.lastZone
            var commitToken: UInt64?
            if pendingDropPoint != nil {
                self.generation &+= 1
                commitToken = self.generation
                self.dragState = DragState()
            } else {
                self.dragState.window = resolved
                self.dragState.initialFrame = candidate.frame
            }
            self.stateLock.unlock()
            DiagnosticLogService.record(category: "windowManagement", action: "dragResolved", fields: [
                "durationMS": String(format: "%.1f", (ProcessInfo.processInfo.systemUptime - requestedAt) * 1000)
            ])
            if let pendingDropPoint, let commitToken {
                self.deliverDrop(
                    point: pendingDropPoint,
                    zone: pendingZone,
                    window: resolved,
                    windowFrame: candidate.frame,
                    initialFrame: candidate.frame,
                    isResizing: false,
                    token: commitToken
                )
            }
        }
    }

    /// Decides whether the window is being *moved*.
    ///
    /// A window that changes size is being resized, and a window whose frame has not moved at all
    /// means the gesture never grabbed it. Only an unchanged size plus a moved origin counts.
    private func sampleFrame(for window: DraggedWindow) {
        let token = currentGeneration()
        AXCommandQueue.shared.async { [weak self] in
            guard let self, self.isCurrent(token) else { return }
            defer {
                self.stateLock.lock()
                if self.generation == token { self.dragState.frameSamplePending = false }
                self.stateLock.unlock()
            }
            guard let frame = WindowFrameResolver.frameFromAttributes(of: window.element) else { return }

            self.stateLock.lock()
            guard self.generation == token, self.dragState.downPoint != nil, let initial = self.dragState.initialFrame else {
                self.stateLock.unlock()
                return
            }
            let sizeChanged = abs(frame.width - initial.width) > self.movementTolerance
                || abs(frame.height - initial.height) > self.movementTolerance
            let originMoved = abs(frame.minX - initial.minX) > self.movementTolerance
                || abs(frame.minY - initial.minY) > self.movementTolerance

            let wasMoving = self.dragState.isMoving
            if sizeChanged {
                self.dragState.isResizing = true
                self.dragState.isMoving = false
            } else if originMoved {
                self.dragState.isMoving = true
            }
            self.dragState.lastFrame = frame
            let isNowMoving = self.dragState.isMoving
            let isNowResizing = self.dragState.isResizing
            let pointer = self.dragState.lastPoint ?? self.dragState.downPoint ?? .zero
            let previousZone = self.dragState.lastZone
            let draggedWindow = self.dragState.window
            let movementChanged = isNowMoving != wasMoving
            self.stateLock.unlock()

            // Only the transition is published. Everything after it is driven by the pointer, which
            // is far cheaper and is what the zone actually depends on.
            guard movementChanged else { return }

            var zone = previousZone
            if isNowMoving, let screen = ScreenGeometryProvider.screen(containing: pointer) {
                let configuration = self.configurationBox.current()
                zone = SnapZonePolicy.result(
                    pointer: pointer,
                    screen: screen,
                    configuration: configuration.effectiveZones,
                    previous: previousZone
                )
                self.stateLock.lock()
                if self.generation == token {
                    self.dragState.lastZone = zone
                    self.dragState.lastPublishedPoint = pointer
                }
                self.stateLock.unlock()
            }

            let state = WindowDragState(
                isMoving: isNowMoving,
                zone: zone,
                pointer: pointer,
                windowFrame: frame,
                initialFrame: initial,
                isResizing: isNowResizing,
                draggedWindow: draggedWindow
            )
            self.publish(state, token: token)
        }
    }

    private func updateZone(pointer: CGPoint, window: DraggedWindow?) {
        stateLock.lock()
        guard dragState.downPoint != nil, dragState.isMoving else {
            stateLock.unlock()
            return
        }
        let previousZone = dragState.lastZone
        stateLock.unlock()

        guard let screen = ScreenGeometryProvider.screen(containing: pointer) else { return }
        let configuration = configurationBox.current()
        let result = SnapZonePolicy.result(
            pointer: pointer,
            screen: screen,
            configuration: configuration.effectiveZones,
            previous: previousZone
        )

        stateLock.lock()
        guard dragState.downPoint != nil, dragState.isMoving else {
            stateLock.unlock()
            return
        }
        let changed = result != dragState.lastZone
        dragState.lastZone = result
        let isResizing = dragState.isResizing
        let frame = dragState.lastFrame
        let initial = dragState.initialFrame
        // Hover feedback needs a steady stream of pointer updates, but only while something is
        // actually being hovered — and only when the pointer really moved. Without this gate the
        // island republished 60 times a second for a pointer that had not budged.
        let moved = dragState.lastPublishedPoint.map {
            hypot(pointer.x - $0.x, pointer.y - $0.y) >= 3
        } ?? true
        if changed || moved {
            dragState.lastPublishedPoint = pointer
        } else {
            stateLock.unlock()
            return
        }
        stateLock.unlock()

        if changed {
            DiagnosticLogService.record(category: "windowManagement", action: "dragZoneChanged", fields: [
                "zone": result.zone.rawValue,
                "target": result.target?.diagnosticName ?? (result.isIslandActive ? "island" : "none"),
                "xRatio": String(format: "%.3f", (pointer.x - screen.frame.minX) / max(screen.frame.width, 1)),
                "yRatio": String(format: "%.3f", (pointer.y - screen.visibleFrame.minY) / max(screen.visibleFrame.height, 1))
            ])
        }
        publish(
            WindowDragState(
                isMoving: true,
                zone: result,
                pointer: pointer,
                windowFrame: frame,
                initialFrame: initial,
                isResizing: isResizing,
                draggedWindow: window
            )
        )
    }

    private func currentGeneration() -> UInt64 {
        stateLock.lock(); defer { stateLock.unlock() }
        return generation
    }

    private func isCurrent(_ token: UInt64) -> Bool {
        currentGeneration() == token
    }

    private func publish(_ state: WindowDragState, token: UInt64? = nil) {
        let token = token ?? currentGeneration()
        Task { @MainActor [weak self] in
            guard let self, self.isCurrent(token) else { return }
            self.onUpdate?(state)
        }
    }
}
