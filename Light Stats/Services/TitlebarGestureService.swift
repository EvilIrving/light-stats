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

final class TitlebarGestureService: TitlebarGestureControlling {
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

    private var eventTap: CFMachPort?
    private var runLoopSource: CFRunLoopSource?
    private var gestureState = GestureState()
    private var previewTimeoutTask: Task<Void, Never>?
    private var previewToken: UInt64 = 0

    private let resistanceThreshold: Double = 20
    private let hapticThreshold: Double = 40
    private let completionThreshold: Double = 60
    private let dominanceRatio: Double = 1.45
    private let resetInterval: TimeInterval = 0.9
    private let previewIdleTimeout: TimeInterval = 0.45
    private let triggerCooldown: TimeInterval = 0.55

    var isRunning: Bool {
        stateLock.lock(); defer { stateLock.unlock() }
        return running
    }

    init(snappingService: WindowSnappingService, previewService: WindowSnapPreviewService) {
        self.snappingService = snappingService
        self.previewService = previewService
    }

    func start() -> Bool {
        guard !isRunning else { return true }
        guard snappingService.checkPermission(promptIfNeeded: false) else { return false }

        setRunning(true)
        let thread = Thread { [weak self] in self?.runTapLoop() }
        thread.name = "com.lightstats.titlebar-gestures"
        thread.qualityOfService = .userInteractive
        tapThread = thread
        thread.start()
        return true
    }

    func stop() {
        stateLock.lock()
        guard running else { stateLock.unlock(); return }
        running = false
        let loop = tapRunLoop
        stateLock.unlock()

        cancelPreviewTimeout()
        invalidatePreviewToken()
        hidePreview()

        if let loop {
            CFRunLoopStop(loop)
        }
        tapThread = nil
    }

    func setSuspended(_ suspended: Bool) {
        stateLock.lock()
        self.suspended = suspended
        if suspended {
            gestureState = GestureState()
            previewToken += 1
        }
        stateLock.unlock()

        guard suspended else { return }
        cancelPreviewTimeout()
        hidePreview()
    }

    private func runTapLoop() {
        guard let (tap, source) = makeTap() else {
            setRunning(false)
            return
        }

        let runLoop = CFRunLoopGetCurrent()
        CFRunLoopAddSource(runLoop, source, .commonModes)
        CGEvent.tapEnable(tap: tap, enable: true)

        eventTap = tap
        runLoopSource = source
        setRunLoop(runLoop)
        logger.info("Titlebar gesture service started")

        while isRunning {
            let result = CFRunLoopRunInMode(.defaultMode, 1.0e10, false)
            if result == .stopped { break }
        }

        CFRunLoopRemoveSource(runLoop, source, .commonModes)
        CGEvent.tapEnable(tap: tap, enable: false)
        eventTap = nil
        runLoopSource = nil
        setRunLoop(nil)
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
            return nil
        }
        return (tap, source)
    }

    private func setRunning(_ value: Bool) {
        stateLock.lock(); defer { stateLock.unlock() }
        running = value
    }

    private func setRunLoop(_ loop: CFRunLoop?) {
        stateLock.lock(); defer { stateLock.unlock() }
        tapRunLoop = loop
    }

    private func handle(type: CGEventType, event: CGEvent) {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            EventTapDiagnostics.recordDisabled(tap: "titlebarGesture", type: type)
            resetGestureAndHidePreview()
            if let eventTap {
                CGEvent.tapEnable(tap: eventTap, enable: true)
            }
            return
        }

        stateLock.lock()
        let isSuspended = suspended
        stateLock.unlock()
        guard !isSuspended else { return }

        let isContinuous = event.getIntegerValueField(.scrollWheelEventIsContinuous) != 0
        guard isContinuous else { return }

        // Momentum is the coasting tail after the fingers have left the trackpad, not input. Feeding
        // it into the accumulator let an ordinary scroll keep adding after the gesture it belongs to
        // had already been released, which is how scrolling used to end up tiling a window.
        guard event.getIntegerValueField(.scrollWheelEventMomentumPhase) == 0 else { return }

        switch releaseDisposition(for: event) {
        case .ended:
            handleGestureEvent(releaseGesture())
            // Hard guarantee, independent of what the state machine decided: once the fingers are
            // up no preview may survive. A preview that outlives its gesture is the one failure
            // users actually notice.
            endPreviewSession()
            return
        case .cancelled:
            handleGestureEvent(cancelGesture())
            endPreviewSession()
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
            let shouldCancel = gestureState.thresholdAction != nil || gestureState.readyAction != nil
            gestureState = GestureState()
            if shouldCancel {
                previewToken += 1
                return .cancel
            }
        }
        gestureState.lastEventAt = now
        gestureState.deltaX += deltaX
        gestureState.deltaY += deltaY
        gestureState.lastPoint = point
        gestureState.zone = zone

        guard let resistanceAction = dominantAction(
            deltaX: gestureState.deltaX,
            deltaY: gestureState.deltaY,
            threshold: resistanceThreshold,
            allowsVertical: zone == .pointer
        ) else {
            let shouldCancel = gestureState.thresholdAction != nil || gestureState.readyAction != nil
            if shouldCancel {
                gestureState = GestureState(lastEventAt: now)
                previewToken += 1
                return .cancel
            }
            return nil
        }

        if let readyAction = gestureState.readyAction, readyAction != resistanceAction {
            gestureState = GestureState(lastEventAt: now)
            previewToken += 1
            return .cancel
        }

        if let action = dominantAction(
            deltaX: gestureState.deltaX,
            deltaY: gestureState.deltaY,
            threshold: hapticThreshold,
            allowsVertical: zone == .pointer
        ),
           gestureState.thresholdAction != action {
            gestureState.thresholdAction = action
            return .threshold(action, point, zone)
        }

        guard now - gestureState.lastTriggeredAt >= triggerCooldown else { return nil }
        guard let action = dominantAction(
            deltaX: gestureState.deltaX,
            deltaY: gestureState.deltaY,
            threshold: completionThreshold,
            allowsVertical: zone == .pointer
        ) else {
            return nil
        }

        if gestureState.readyAction != action {
            gestureState.readyAction = action
            return .ready(action, point, zone)
        }
        return nil
    }

    private func hasActivePreviewGesture() -> Bool {
        stateLock.lock()
        defer { stateLock.unlock() }
        return gestureState.thresholdAction != nil || gestureState.readyAction != nil
    }

    private func releaseGesture() -> GestureEvent? {
        stateLock.lock()
        defer { stateLock.unlock() }

        guard let point = gestureState.lastPoint else { return nil }
        let zone = gestureState.zone
        if let action = gestureState.readyAction {
            gestureState = GestureState(lastEventAt: ProcessInfo.processInfo.systemUptime)
            previewToken += 1
            return .commit(action, point, zone)
        }
        if gestureState.thresholdAction != nil {
            gestureState = GestureState(lastEventAt: ProcessInfo.processInfo.systemUptime)
            previewToken += 1
            return .cancel
        }
        gestureState = GestureState()
        return nil
    }

    private func cancelGesture() -> GestureEvent? {
        stateLock.lock()
        defer { stateLock.unlock() }

        let wasActive = gestureState.thresholdAction != nil || gestureState.readyAction != nil
        gestureState = GestureState(lastEventAt: ProcessInfo.processInfo.systemUptime)
        previewToken += 1
        return wasActive ? .cancel : nil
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

    private func showPreview(for action: WindowSnapAction, at point: CGPoint, zone: SnapGestureZone, feedback: Bool = false) {
        let token = currentPreviewToken()
        Task { @MainActor [weak self] in
            guard let self, isPreviewTokenCurrent(token) else { return }

            // Refuse the whole gesture if it started on a control: the app is already reacting to
            // that swipe, and the tap cannot swallow it. Clearing the state here also stops the
            // release from committing, so nothing moves even if the finger keeps going.
            if let rejection = snappingService.gestureRejection(at: point, zone: zone) {
                rejectGesture(action, zone: zone, reason: rejection, token: token)
                return
            }

            schedulePreviewTimeout()
            guard let frame = snappingService.previewFrame(for: action, at: point, zone: zone) else {
                if isPreviewTokenCurrent(token) {
                    previewService.hide()
                }
                return
            }
            guard isPreviewTokenCurrent(token) else { return }
            if feedback {
                performElasticThresholdFeedback()
            }
            previewService.show(frame: frame)
        }
    }

    /// Drops the in-flight gesture after its start point turned out to be unusable.
    private func rejectGesture(_ action: WindowSnapAction, zone: SnapGestureZone, reason: String, token: UInt64) {
        stateLock.lock()
        guard previewToken == token else {
            stateLock.unlock()
            return
        }
        previewToken += 1
        gestureState = GestureState(lastEventAt: ProcessInfo.processInfo.systemUptime)
        stateLock.unlock()

        cancelPreviewTimeout()
        hidePreview()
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

    /// Cancels the preview timer, invalidates pending preview work, and hides the overlay.
    private func endPreviewSession() {
        cancelPreviewTimeout()
        invalidatePreviewToken()
        hidePreview()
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

    private func invalidatePreviewToken() {
        stateLock.lock()
        previewToken += 1
        gestureState = GestureState()
        stateLock.unlock()
    }

    private func resetGestureAndHidePreview() {
        cancelPreviewTimeout()
        invalidatePreviewToken()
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
            && (gestureState.thresholdAction != nil || gestureState.readyAction != nil)
        if shouldCancel {
            previewToken += 1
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

    private func performElasticThresholdFeedback() {
        Task { @MainActor in
            NSHapticFeedbackManager.defaultPerformer.perform(.levelChange, performanceTime: .now)
        }
    }
}
