//
//  TitlebarGestureService.swift
//  Light Stats
//
//  Observes continuous scroll gestures and converts deliberate titlebar swipes
//  into window snapping actions. The event tap is listen-only and does not run
//  Accessibility queries inside the tap callback.
//

import AppKit
import ApplicationServices
import CoreFoundation
import CoreGraphics
import Foundation
import OSLog

protocol TitlebarGestureControlling: AnyObject {
    var isRunning: Bool { get }
    func start() -> Bool
    func stop()
    func setSuspended(_ suspended: Bool)
}

nonisolated final class TitlebarGestureService: TitlebarGestureControlling, @unchecked Sendable {
    private enum GestureEvent {
        case threshold(WindowSnapAction, CGPoint, SnapGestureZone)
        case ready(WindowSnapAction, CGPoint, SnapGestureZone)
        case commit(WindowSnapAction, CGPoint, SnapGestureZone)
        case cancel
    }

    private enum ReleaseDisposition {
        case ended
        case cancelled
        case none
    }

    private struct GestureState {
        var deltaX: Double = 0
        var deltaY: Double = 0
        var thresholdAction: WindowSnapAction?
        var readyAction: WindowSnapAction?
        var lastPoint: CGPoint?
        var lastEventAt: TimeInterval = 0
        var lastTriggeredAt: TimeInterval = 0
        var zone: SnapGestureZone = .titlebar
    }

    private let logger = AppLogger(category: "TitlebarGestures")
    private let snappingService: WindowSnappingService
    /// Shared with the drag pipeline: one footprint overlay, so a swipe and a drag can never show
    /// two rectangles at once.
    private let previewService: WindowSnapPreviewService
    private let stateLock = NSLock()
    private var running = false
    private var suspended = false
    private var tapRunLoop: CFRunLoop?
    private var tapThread: Thread?
    private var tapGeneration: UInt64 = 0

    private var eventTap: CFMachPort?
    private var gestureState = GestureState()
    private var previewTimeoutTask: Task<Void, Never>?
    private var previewToken: UInt64 = 0
    private var previewSessionActive = false

    private let resistanceThreshold: Double = 20
    private let hapticThreshold: Double = 40
    private let completionThreshold: Double = 60
    private let dominanceRatio: Double = 1.45
    private let resetInterval: TimeInterval = 0.9
    private let previewIdleTimeout: TimeInterval = 0.45
    private let triggerCooldown: TimeInterval = 0.55

    nonisolated var isRunning: Bool {
        stateLock.lock(); defer { stateLock.unlock() }
        return running
    }

    init(snappingService: WindowSnappingService, previewService: WindowSnapPreviewService) {
        self.snappingService = snappingService
        self.previewService = previewService
    }

    deinit {
        stop()
    }

    nonisolated func start() -> Bool {
        guard !isRunning else { return true }
        guard snappingService.checkPermission(promptIfNeeded: false) else { return false }

        stateLock.lock()
        guard !running else { stateLock.unlock(); return true }
        running = true
        tapGeneration &+= 1
        let generation = tapGeneration
        let thread = Thread { [weak self] in self?.runTapLoop(generation: generation) }
        thread.name = "com.lightstats.titlebar-gestures"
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
        tapGeneration &+= 1
        previewSessionActive = false
        previewToken += 1
        gestureState = GestureState()
        let timeoutTask = previewTimeoutTask
        previewTimeoutTask = nil
        let loop = tapRunLoop
        tapRunLoop = nil
        tapThread = nil
        eventTap = nil
        stateLock.unlock()

        timeoutTask?.cancel()
        hidePreview()

        if let loop {
            CFRunLoopStop(loop)
            CFRunLoopWakeUp(loop)
        }
    }

    nonisolated func setSuspended(_ suspended: Bool) {
        stateLock.lock()
        self.suspended = suspended
        var timeoutTask: Task<Void, Never>?
        if suspended {
            previewSessionActive = false
            gestureState = GestureState()
            previewToken += 1
            timeoutTask = previewTimeoutTask
            previewTimeoutTask = nil
        }
        stateLock.unlock()

        guard suspended else { return }
        timeoutTask?.cancel()
        hidePreview()
    }

    private func isRunning(generation: UInt64) -> Bool {
        stateLock.lock(); defer { stateLock.unlock() }
        return running && tapGeneration == generation
    }

    private func runTapLoop(generation: UInt64) {
        guard isRunning(generation: generation), let (tap, source) = makeTap() else {
            stateLock.lock()
            if tapGeneration == generation {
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
        let shouldRun = running && tapGeneration == generation
        if shouldRun {
            tapRunLoop = runLoop
            eventTap = tap
        }
        stateLock.unlock()

        if shouldRun {
            logger.info("Titlebar gesture service started")
            while isRunning(generation: generation) {
                let result = CFRunLoopRunInMode(.defaultMode, 1.0e10, false)
                if result == .stopped || result == .finished { break }
            }
        }

        CFRunLoopRemoveSource(runLoop, source, .commonModes)
        CGEvent.tapEnable(tap: tap, enable: false)
        CFMachPortInvalidate(tap)
        stateLock.lock()
        if tapGeneration == generation {
            running = false
            tapRunLoop = nil
            tapThread = nil
            eventTap = nil
        }
        stateLock.unlock()
        logger.info("Titlebar gesture service stopped")
    }

    private func makeTap() -> (CFMachPort, CFRunLoopSource)? {
        let mask = (1 << CGEventType.scrollWheel.rawValue)
        let callback: CGEventTapCallBack = { _, type, event, refcon in
            guard let refcon else { return Unmanaged.passUnretained(event) }
            let service = Unmanaged<TitlebarGestureService>.fromOpaque(refcon).takeUnretainedValue()
            service.handle(type: type, event: event)
            return Unmanaged.passUnretained(event)
        }

        guard let tap = CGEvent.tapCreate(
            tap: .cgSessionEventTap,
            place: .tailAppendEventTap,
            options: .listenOnly,
            eventsOfInterest: CGEventMask(mask),
            callback: callback,
            userInfo: Unmanaged.passUnretained(self).toOpaque()
        ) else {
            logger.error("Failed to create titlebar gesture event tap")
            return nil
        }

        guard let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0) else {
            logger.error("Failed to create run loop source for titlebar gesture tap")
            CGEvent.tapEnable(tap: tap, enable: false)
            CFMachPortInvalidate(tap)
            return nil
        }
        return (tap, source)
    }

    private func handle(type: CGEventType, event: CGEvent) {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            stateLock.lock()
            let activeTap = running ? eventTap : nil
            stateLock.unlock()
            guard let activeTap else { return }
            CGEvent.tapEnable(tap: activeTap, enable: true)
            EventTapDiagnostics.recordDisabled(tap: "titlebarGesture", type: type)
            resetGestureAndHidePreview()
            return
        }

        stateLock.lock()
        let active = running && !suspended
        stateLock.unlock()
        guard active else { return }

        let isContinuous = event.getIntegerValueField(.scrollWheelEventIsContinuous) != 0
        guard isContinuous else { return }

        // Momentum is the coasting tail after the fingers have left the trackpad, not input. Feeding
        // it into the accumulator let an ordinary scroll keep adding after the gesture it belongs to
        // had already been released, which is how scrolling used to end up tiling a window.
        guard event.getIntegerValueField(.scrollWheelEventMomentumPhase) == 0 else { return }

        switch releaseDisposition(for: event) {
        case .ended:
            handleGestureEvent(releaseGesture())
            return
        case .cancelled:
            handleGestureEvent(cancelGesture())
            return
        case .none:
            break
        }

        let point = event.location
        let deltaY = Double(event.getIntegerValueField(.scrollWheelEventPointDeltaAxis1))
        let deltaX = Double(event.getIntegerValueField(.scrollWheelEventPointDeltaAxis2))
        guard deltaX != 0 || deltaY != 0 else { return }

        // Fn turns the swipe into a window-anywhere gesture, which is the only way to reach apps
        // whose titlebar is custom-drawn (Electron and friends) — see
        // docs/window-titlebar-gesture-research.md.
        let zone: SnapGestureZone = event.flags.contains(.maskSecondaryFn) ? .pointer : .titlebar
        let gestureEvent = registerGesture(deltaX: deltaX, deltaY: deltaY, point: point, zone: zone)
        if gestureEvent == nil && hasActivePreviewGesture() {
            schedulePreviewTimeout()
        }
        handleGestureEvent(gestureEvent)
    }

    private func handleGestureEvent(_ event: GestureEvent?) {
        switch event {
        case .threshold(let action, let point, let zone):
            showPreview(for: action, at: point, zone: zone, feedback: true)
        case .ready(let action, let point, let zone):
            schedulePreviewTimeout()
            showPreview(for: action, at: point, zone: zone)
        case .commit(let action, let point, let zone):
            cancelPreviewTimeout()
            hidePreview()
            Task { [weak self] in
                self?.snappingService.perform(action, at: point, zone: zone)
            }
        case .cancel:
            cancelPreviewTimeout()
            hidePreview()
        case nil:
            break
        }
    }

    private func registerGesture(deltaX: Double, deltaY: Double, point: CGPoint, zone: SnapGestureZone) -> GestureEvent? {
        let now = ProcessInfo.processInfo.systemUptime
        stateLock.lock()
        defer { stateLock.unlock() }

        if now - gestureState.lastEventAt > resetInterval {
            let shouldCancel = previewSessionActive
                || gestureState.thresholdAction != nil
                || gestureState.readyAction != nil
            gestureState = GestureState()
            if shouldCancel {
                previewSessionActive = false
                previewToken += 1
                return .cancel
            }
        }
        gestureState.lastEventAt = now
        gestureState.deltaX += deltaX
        gestureState.deltaY += deltaY
        gestureState.lastPoint = point
        gestureState.zone = zone

        let allowsVertical: Bool
        switch zone {
        case .pointer: allowsVertical = true
        case .titlebar: allowsVertical = false
        }

        guard let resistanceAction = dominantAction(
            deltaX: gestureState.deltaX,
            deltaY: gestureState.deltaY,
            threshold: resistanceThreshold,
            allowsVertical: allowsVertical
        ) else {
            let shouldCancel = previewSessionActive
                || gestureState.thresholdAction != nil
                || gestureState.readyAction != nil
            if shouldCancel {
                gestureState = GestureState(lastEventAt: now)
                previewSessionActive = false
                previewToken += 1
                return .cancel
            }
            return nil
        }

        if let readyAction = gestureState.readyAction, readyAction != resistanceAction {
            gestureState = GestureState(lastEventAt: now)
            previewSessionActive = false
            previewToken += 1
            return .cancel
        }

        if let action = dominantAction(
            deltaX: gestureState.deltaX,
            deltaY: gestureState.deltaY,
            threshold: hapticThreshold,
            allowsVertical: allowsVertical
        ),
           gestureState.thresholdAction != action {
            gestureState.thresholdAction = action
            previewSessionActive = true
            return .threshold(action, point, zone)
        }

        guard now - gestureState.lastTriggeredAt >= triggerCooldown else { return nil }
        guard let action = dominantAction(
            deltaX: gestureState.deltaX,
            deltaY: gestureState.deltaY,
            threshold: completionThreshold,
            allowsVertical: allowsVertical
        ) else {
            return nil
        }

        if gestureState.readyAction != action {
            gestureState.readyAction = action
            previewSessionActive = true
            return .ready(action, point, zone)
        }
        return nil
    }

    private func hasActivePreviewGesture() -> Bool {
        stateLock.lock()
        defer { stateLock.unlock() }
        return previewSessionActive || gestureState.thresholdAction != nil || gestureState.readyAction != nil
    }

    private func releaseGesture() -> GestureEvent? {
        stateLock.lock()
        defer { stateLock.unlock() }

        let hadPreview = previewSessionActive
        if let point = gestureState.lastPoint, let action = gestureState.readyAction {
            let zone = gestureState.zone
            gestureState = GestureState(lastEventAt: ProcessInfo.processInfo.systemUptime)
            previewSessionActive = false
            previewToken += 1
            return .commit(action, point, zone)
        }
        if hadPreview || gestureState.thresholdAction != nil || gestureState.readyAction != nil {
            gestureState = GestureState(lastEventAt: ProcessInfo.processInfo.systemUptime)
            previewSessionActive = false
            previewToken += 1
            return .cancel
        }
        gestureState = GestureState()
        return nil
    }

    private func cancelGesture() -> GestureEvent? {
        stateLock.lock()
        defer { stateLock.unlock() }

        let wasActive = previewSessionActive
            || gestureState.thresholdAction != nil
            || gestureState.readyAction != nil
        gestureState = GestureState(lastEventAt: ProcessInfo.processInfo.systemUptime)
        guard wasActive else { return nil }
        previewSessionActive = false
        previewToken += 1
        return .cancel
    }

    private func releaseDisposition(for event: CGEvent) -> ReleaseDisposition {
        let endedMask = Int64(CGScrollPhase.ended.rawValue)
        let cancelledMask = Int64(CGScrollPhase.cancelled.rawValue)
        let scrollPhase = event.getIntegerValueField(.scrollWheelEventScrollPhase)
        let momentumPhase = event.getIntegerValueField(.scrollWheelEventMomentumPhase)
        if scrollPhase & cancelledMask != 0 || momentumPhase & cancelledMask != 0 {
            return .cancelled
        }
        if scrollPhase & endedMask != 0 || momentumPhase & endedMask != 0 {
            return .ended
        }
        return .none
    }

    /// The action a gesture is currently pointing at.
    ///
    /// `allowsVertical` is what keeps a scroll from being read as a swipe. A trackpad's vertical
    /// scroll and its downward flick produce indistinguishable events, and measured over eight days
    /// every single committed gesture was vertical — maximize and minimize, never a half — which is
    /// the signature of scrolling, not of a deliberate swipe. So up and down only mean something
    /// while the **Fn** modifier says the gesture is intended; left and right need no modifier,
    /// because nothing else in a window's titlebar consumes a horizontal swipe.
    private func dominantAction(
        deltaX: Double,
        deltaY: Double,
        threshold: Double,
        allowsVertical: Bool
    ) -> WindowSnapAction? {
        let absX = abs(deltaX)
        let absY = abs(deltaY)

        if absX >= threshold && absX >= absY * dominanceRatio {
            return deltaX > 0 ? .rightHalf : .leftHalf
        }
        if allowsVertical, absY >= threshold && absY >= absX * dominanceRatio {
            return deltaY > 0 ? .minimize : .maximize
        }
        return nil
    }
}

// MARK: - Preview Lifecycle

nonisolated extension TitlebarGestureService {

    private func showPreview(for action: WindowSnapAction, at point: CGPoint, zone: SnapGestureZone, feedback: Bool = false) {
        let token = currentPreviewToken()
        Task { @MainActor [weak self] in
            guard let self, self.isPreviewTokenCurrent(token) else { return }

            // Refuse the whole gesture if it started on a control: the app is already reacting to
            // that swipe, and the tap cannot swallow it. Clearing the state here also stops the
            // release from committing, so nothing moves even if the finger keeps going.
            if let rejection = self.snappingService.gestureRejection(at: point, zone: zone) {
                self.rejectGesture(action, zone: zone, reason: rejection, token: token)
                return
            }

            self.schedulePreviewTimeout()
            guard let frame = self.snappingService.previewFrame(for: action, at: point, zone: zone) else {
                if self.clearPreviewIfTokenCurrent(token) {
                    self.previewService.hide()
                }
                return
            }
            guard self.markPreviewVisibleIfTokenCurrent(token) else { return }
            if feedback {
                NSHapticFeedbackManager.defaultPerformer.perform(.levelChange, performanceTime: .now)
            }
            self.previewService.show(frame: frame)
        }
    }

    /// Drops the in-flight gesture after its start point turned out to be unusable.
    @MainActor
    private func rejectGesture(_ action: WindowSnapAction, zone: SnapGestureZone, reason: String, token: UInt64) {
        stateLock.lock()
        guard previewToken == token else {
            stateLock.unlock()
            return
        }
        previewToken += 1
        previewSessionActive = false
        gestureState = GestureState(lastEventAt: ProcessInfo.processInfo.systemUptime)
        let timeoutTask = previewTimeoutTask
        previewTimeoutTask = nil
        stateLock.unlock()

        timeoutTask?.cancel()
        previewService.hide()
        // 这是「同一种拒绝每秒来几次」的高频事件：同一 (动作, 区域, 原因) 每分钟最多一条，
        // 记录里带上被折叠的次数。逐条写曾在一天里产生 3000+ 行，把报告淹掉。
        DiagnosticLogService.recordThrottled(
            category: "windowManagement",
            action: "gestureRejected",
            identity: "\(action)|\(zone.diagnosticName)|\(reason)",
            interval: 60,
            fields: [
                "snapAction": .privateValue(String(describing: action)),
                "zone": .privateValue(zone.diagnosticName),
                "reason": .privateValue(reason)
            ]
        )
    }

    private func currentPreviewToken() -> UInt64 {
        stateLock.lock()
        defer { stateLock.unlock() }
        return previewToken
    }

    private func isPreviewTokenCurrent(_ token: UInt64) -> Bool {
        stateLock.lock()
        defer { stateLock.unlock() }
        return previewToken == token
    }

    private func markPreviewVisibleIfTokenCurrent(_ token: UInt64) -> Bool {
        stateLock.lock()
        defer { stateLock.unlock() }
        guard previewToken == token else { return false }
        previewSessionActive = true
        return true
    }

    private func clearPreviewIfTokenCurrent(_ token: UInt64) -> Bool {
        stateLock.lock()
        defer { stateLock.unlock() }
        guard previewToken == token else { return false }
        previewSessionActive = false
        return true
    }

    private func resetGestureAndHidePreview() {
        stateLock.lock()
        previewSessionActive = false
        previewToken += 1
        gestureState = GestureState()
        let timeoutTask = previewTimeoutTask
        previewTimeoutTask = nil
        stateLock.unlock()

        timeoutTask?.cancel()
        hidePreview()
    }

    private func schedulePreviewTimeout() {
        let context = previewContext()
        let timeout = UInt64(previewIdleTimeout * 1_000_000_000)
        stateLock.lock()
        previewTimeoutTask?.cancel()
        previewTimeoutTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: timeout)
            guard !Task.isCancelled else { return }
            self?.cancelIdlePreview(lastEventAt: context.lastEventAt, token: context.token)
        }
        stateLock.unlock()
    }

    private func previewContext() -> (lastEventAt: TimeInterval, token: UInt64) {
        stateLock.lock()
        defer { stateLock.unlock() }
        return (gestureState.lastEventAt, previewToken)
    }

    private func cancelPreviewTimeout() {
        stateLock.lock()
        previewTimeoutTask?.cancel()
        previewTimeoutTask = nil
        stateLock.unlock()
    }

    private func cancelIdlePreview(lastEventAt: TimeInterval, token: UInt64) {
        stateLock.lock()
        let shouldCancel = previewToken == token
            && gestureState.lastEventAt == lastEventAt
            && (previewSessionActive || gestureState.thresholdAction != nil || gestureState.readyAction != nil)
        if shouldCancel {
            previewToken += 1
            previewSessionActive = false
            gestureState = GestureState()
            previewTimeoutTask = nil
        }
        stateLock.unlock()
        if shouldCancel {
            hidePreview()
        }
    }

    private func hidePreview() {
        Task { @MainActor [weak self] in
            self?.previewService.hide()
        }
    }
}
