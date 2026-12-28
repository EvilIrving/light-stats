//
//  TrackpadSwitcherService.swift
//  Light Stats
//

import AppKit
import CoreFoundation
import CoreGraphics
import Foundation
import OSLog

nonisolated protocol TrackpadSwitcherControlling: AnyObject {
    var isRunning: Bool { get }
    /// Fired when 3 fingers land so window thumbnails warm during the 0.35s hold pause.
    var onPrepareSession: (() -> Void)? { get set }
    func start() -> Bool
    func stop()
    func setSuspended(_ suspended: Bool)
    func resetActiveSession()
}

/// Drives the full-window grid switcher from a 3-finger trackpad pause followed by horizontal or
/// vertical swiping, committing on finger release.
///
/// Architecture:
/// - **Contact detection (`MultitouchTrackpadMonitor`):** Receives raw 120 Hz hardware touch frames
///   even while fingers rest completely motionless or while macOS Three-Finger Drag is active, with
///   zero permanent `CGEventTap` in the pointer path.
/// - **Session input absorption (`absorbTap`):** A `.cgSessionEventTap` `.defaultTap` on a dedicated
///   `.userInteractive` thread that stays **disabled** (`tapEnable(..., false)`) whenever the
///   switcher is closed, and turns on only for the brief duration of an active trackpad switcher
///   session to swallow background scrolling and synthetic Three-Finger Drag cursor/drag motion.
nonisolated final class TrackpadSwitcherService: TrackpadSwitcherControlling, @unchecked Sendable {

    private let logger = AppLogger(category: "TrackpadSwitcher")
    private let switcherService: AppSwitcherControlling
    private let monitor = MultitouchTrackpadMonitor()
    private let stateLock = NSLock()

    private var running = false
    private var suspended = false
    private var tapGeneration: UInt64 = 0
    private var tapRunLoop: CFRunLoop?
    private var tapThread: Thread?
    private var absorbTap: CFMachPort?
    private var absorbEnabled = false
    private var swallowedMouseDown = false
    private var pendingMouseUpDeadline: TimeInterval = 0
    private var holdTimer: CFRunLoopTimer?
    private var kernel = TrackpadSwitcherGestureKernel()
    private var lastTouchFrameAt: TimeInterval = 0
    private var singleFingerButtonLatched = false

    private var sleepObserver: NSObjectProtocol?
    private var wakeObserver: NSObjectProtocol?
    private var wakeRecoveryTask: Task<Void, Never>?

    var onPrepareSession: (() -> Void)?

    nonisolated var isRunning: Bool {
        stateLock.lock(); defer { stateLock.unlock() }
        return running
    }

    init(
        switcherService: AppSwitcherControlling,
        configuration: TrackpadSwitcherConfiguration = .default
    ) {
        self.switcherService = switcherService
        self.kernel = TrackpadSwitcherGestureKernel(configuration: configuration)
        self.monitor.onFrame = { [weak self] samples in
            self?.enqueueSamples(samples)
        }
    }

    deinit {
        stop()
    }

    // MARK: - Lifecycle

    nonisolated func start() -> Bool {
        guard !isRunning else { return true }
        guard AccessibilityPermission.isTrusted(prompt: false) else {
            logger.debug("Trackpad switcher needs Accessibility permission")
            return false
        }
        guard monitor.start() else {
            logger.info("No multitouch trackpad available; trackpad switcher dormant")
            return false
        }

        stateLock.lock()
        guard !running else {
            stateLock.unlock()
            return true
        }
        running = true
        tapGeneration &+= 1
        let generation = tapGeneration
        let thread = Thread { [weak self] in
            self?.runTapLoop(generation: generation)
        }
        thread.name = "com.lightstats.trackpad-switcher"
        thread.qualityOfService = .userInteractive
        tapThread = thread
        stateLock.unlock()

        registerSleepWakeNotifications()
        thread.start()
        return true
    }

    nonisolated func stop() {
        removeSleepWakeNotifications()
        monitor.stop()

        stateLock.lock()
        guard running else { stateLock.unlock(); return }
        running = false
        tapGeneration &+= 1
        let loop = tapRunLoop
        tapRunLoop = nil
        tapThread = nil
        absorbTap = nil
        stateLock.unlock()

        switcherService.cancelTrackpadSession()
        if let loop {
            CFRunLoopPerformBlock(loop, CFRunLoopMode.commonModes.rawValue) { [weak self] in
                self?.teardownSessionOnTapThread()
                CFRunLoopStop(loop)
            }
            CFRunLoopWakeUp(loop)
        }
    }

    nonisolated func setSuspended(_ suspended: Bool) {
        stateLock.lock()
        self.suspended = suspended
        let loop = tapRunLoop
        stateLock.unlock()

        if suspended {
            switcherService.cancelTrackpadSession()
            if let loop {
                CFRunLoopPerformBlock(loop, CFRunLoopMode.commonModes.rawValue) { [weak self] in
                    self?.teardownSessionOnTapThread()
                }
                CFRunLoopWakeUp(loop)
            }
        }
    }

    nonisolated func resetActiveSession() {
        stateLock.lock()
        let loop = tapRunLoop
        stateLock.unlock()
        guard let loop else { return }
        CFRunLoopPerformBlock(loop, CFRunLoopMode.commonModes.rawValue) { [weak self] in
            self?.teardownSessionOnTapThread()
        }
        CFRunLoopWakeUp(loop)
    }

    // MARK: - Dedicated Tap Thread

    private func isRunning(generation: UInt64) -> Bool {
        stateLock.lock(); defer { stateLock.unlock() }
        return running && tapGeneration == generation
    }

    private func runTapLoop(generation: UInt64) {
        kernel.reset()
        singleFingerButtonLatched = false

        guard isRunning(generation: generation), let (tap, source) = makeAbsorbTap() else {
            monitor.stop()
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
        CGEvent.tapEnable(tap: tap, enable: false)
        absorbEnabled = false
        swallowedMouseDown = false

        stateLock.lock()
        let shouldRun = running && tapGeneration == generation
        if shouldRun {
            tapRunLoop = runLoop
            absorbTap = tap
        }
        stateLock.unlock()

        if shouldRun {
            logger.info("Trackpad switcher started")
            while isRunning(generation: generation) {
                let result = CFRunLoopRunInMode(.defaultMode, 1.0e10, false)
                if result == .stopped || result == .finished { break }
            }
        }

        teardownSessionOnTapThread()
        CFRunLoopRemoveSource(runLoop, source, .commonModes)
        CGEvent.tapEnable(tap: tap, enable: false)
        CFMachPortInvalidate(tap)

        stateLock.lock()
        if tapGeneration == generation {
            running = false
            tapRunLoop = nil
            tapThread = nil
            absorbTap = nil
        }
        stateLock.unlock()
        logger.info("Trackpad switcher stopped")
    }

    private func makeAbsorbTap() -> (CFMachPort, CFRunLoopSource)? {
        let mask: CGEventMask = (1 << CGEventType.scrollWheel.rawValue)
            | (1 << CGEventType.mouseMoved.rawValue)
            | (1 << CGEventType.leftMouseDown.rawValue)
            | (1 << CGEventType.leftMouseDragged.rawValue)
            | (1 << CGEventType.leftMouseUp.rawValue)

        let callback: CGEventTapCallBack = { _, type, event, refcon in
            guard let refcon else { return Unmanaged.passUnretained(event) }
            let service = Unmanaged<TrackpadSwitcherService>.fromOpaque(refcon).takeUnretainedValue()
            return service.handleAbsorbEvent(type: type, event: event)
        }

        guard let tap = CGEvent.tapCreate(
            tap: .cgSessionEventTap,
            place: .headInsertEventTap,
            options: .defaultTap,
            eventsOfInterest: mask,
            callback: callback,
            userInfo: Unmanaged.passUnretained(self).toOpaque()
        ) else {
            logger.error("Failed to create trackpad absorb event tap")
            return nil
        }
        guard let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0) else {
            CFMachPortInvalidate(tap)
            return nil
        }
        return (tap, source)
    }
}

// MARK: - Frame & Absorb Processing

nonisolated extension TrackpadSwitcherService {

    fileprivate func enqueueSamples(_ samples: [TrackpadTouchSample]) {
        stateLock.lock()
        let active = running && !suspended
        let loop = active ? tapRunLoop : nil
        stateLock.unlock()
        guard let loop else { return }

        CFRunLoopPerformBlock(loop, CFRunLoopMode.commonModes.rawValue) { [weak self] in
            self?.processSamplesOnTapThread(samples)
        }
        CFRunLoopWakeUp(loop)
    }

    private func processSamplesOnTapThread(_ samples: [TrackpadTouchSample]) {
        stateLock.lock()
        let active = running && !suspended
        stateLock.unlock()
        guard active else { return }

        let now = ProcessInfo.processInfo.systemUptime
        lastTouchFrameAt = now

        if samples.count <= 1 {
            singleFingerButtonLatched = samples.count == 1
                && !kernel.isSwitching
                && CGEventSource.buttonState(.combinedSessionState, button: .left)
        }

        let action = kernel.handleFrame(
            touches: samples,
            now: now,
            isSingleFingerButtonDown: singleFingerButtonLatched
        )
        applyKernelAction(action)
    }

    fileprivate func handleAbsorbEvent(type: CGEventType, event: CGEvent) -> Unmanaged<CGEvent>? {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            stateLock.lock()
            let tap = running ? absorbTap : nil
            stateLock.unlock()
            if let tap, absorbEnabled {
                CGEvent.tapEnable(tap: tap, enable: true)
                EventTapDiagnostics.recordDisabled(tap: "trackpadSwitcherAbsorb", type: type)
            }
            return Unmanaged.passUnretained(event)
        }

        guard absorbEnabled else {
            return Unmanaged.passUnretained(event)
        }

        let now = ProcessInfo.processInfo.systemUptime
        if !kernel.isSwitching {
            // Drain the delayed synthetic `leftMouseUp` emitted ~300ms after finger lift when
            // macOS Three-Finger Drag was active during the swipe, without blocking normal input.
            if swallowedMouseDown, now <= pendingMouseUpDeadline {
                if type == .leftMouseUp {
                    setAbsorbEnabledOnTapThread(false)
                    return nil
                }
                if type == .leftMouseDown {
                    setAbsorbEnabledOnTapThread(false)
                }
                return Unmanaged.passUnretained(event)
            }
            setAbsorbEnabledOnTapThread(false)
            return Unmanaged.passUnretained(event)
        }

        if now - lastTouchFrameAt > 15.0 {
            teardownSessionOnTapThread()
            switcherService.cancelTrackpadSession()
            return Unmanaged.passUnretained(event)
        }

        switch type {
        case .scrollWheel:
            let isContinuous = event.getIntegerValueField(.scrollWheelEventIsContinuous) != 0
            return isContinuous ? nil : Unmanaged.passUnretained(event)
        case .leftMouseDown:
            swallowedMouseDown = true
            return nil
        case .leftMouseUp:
            // Pair symmetrically: only swallow a mouse-up whose matching mouse-down we swallowed.
            if swallowedMouseDown {
                swallowedMouseDown = false
                return nil
            }
            return Unmanaged.passUnretained(event)
        case .mouseMoved, .leftMouseDragged:
            return nil
        default:
            return Unmanaged.passUnretained(event)
        }
    }

    private func applyKernelAction(_ action: TrackpadSwitcherGestureKernel.Action) {
        switch action {
        case .none:
            break

        case .scheduleHold(let deadline):
            scheduleHoldTimerOnTapThread(deadline: deadline)
            Task { @MainActor [weak self] in
                self?.onPrepareSession?()
            }

        case .cancelHold:
            cancelHoldTimerOnTapThread()

        case .activate:
            cancelHoldTimerOnTapThread()
            activateSwitcherSessionOnTapThread()

        case .pointer(let normalized):
            applyTrackpadPointerOnTapThread(normalized)

        case .commit:
            cancelHoldTimerOnTapThread()
            finishAbsorbAfterSessionOnTapThread()
            switcherService.commitTrackpadSession()
        }
    }

    private func activateSwitcherSessionOnTapThread() {
        guard switcherService.beginTrackpadSession() else {
            kernel.reset()
            setAbsorbEnabledOnTapThread(false)
            return
        }
        swallowedMouseDown = false
        pendingMouseUpDeadline = 0
        setAbsorbEnabledOnTapThread(true)
        if let initialPointer = kernel.activePointer {
            applyTrackpadPointerOnTapThread(initialPointer)
        }
        performHaptic(.alignment)
    }

    private func applyTrackpadPointerOnTapThread(_ normalized: CGPoint) {
        let result = switcherService.hoverTrackpadPointer(normalized: normalized)
        if let screenPoint = result.screenPoint {
            CGWarpMouseCursorPosition(screenPoint)
        }
        if result.moved {
            performHaptic(.levelChange)
        }
    }

    private func scheduleHoldTimerOnTapThread(deadline: TimeInterval) {
        cancelHoldTimerOnTapThread()
        guard let runLoop = CFRunLoopGetCurrent() else { return }
        let delay = max(deadline - ProcessInfo.processInfo.systemUptime, 0.01)
        let fireDate = CFAbsoluteTimeGetCurrent() + delay
        let timer = CFRunLoopTimerCreateWithHandler(kCFAllocatorDefault, fireDate, 0, 0, 0) { [weak self] _ in
            guard let self else { return }
            self.holdTimer = nil
            let action = self.kernel.handleHoldTimerFired(now: ProcessInfo.processInfo.systemUptime)
            self.applyKernelAction(action)
        }
        if let timer {
            holdTimer = timer
            CFRunLoopAddTimer(runLoop, timer, .commonModes)
        }
    }

    private func cancelHoldTimerOnTapThread() {
        guard let timer = holdTimer else { return }
        holdTimer = nil
        CFRunLoopTimerInvalidate(timer)
    }

    fileprivate func teardownSessionOnTapThread() {
        cancelHoldTimerOnTapThread()
        kernel.reset()
        singleFingerButtonLatched = false
        setAbsorbEnabledOnTapThread(false)
    }

    private func finishAbsorbAfterSessionOnTapThread() {
        if swallowedMouseDown {
            pendingMouseUpDeadline = ProcessInfo.processInfo.systemUptime + 0.8
        } else {
            setAbsorbEnabledOnTapThread(false)
        }
    }

    private func setAbsorbEnabledOnTapThread(_ enabled: Bool) {
        if !enabled {
            swallowedMouseDown = false
            pendingMouseUpDeadline = 0
        }
        guard absorbEnabled != enabled else { return }
        absorbEnabled = enabled
        stateLock.lock()
        let tap = absorbTap
        stateLock.unlock()
        if let tap {
            CGEvent.tapEnable(tap: tap, enable: enabled)
        }
    }

    private func performHaptic(_ pattern: NSHapticFeedbackManager.FeedbackPattern) {
        Task { @MainActor in
            NSHapticFeedbackManager.defaultPerformer.perform(pattern, performanceTime: .now)
        }
    }
}

// MARK: - Sleep & Wake Recovery

nonisolated extension TrackpadSwitcherService {

    fileprivate func registerSleepWakeNotifications() {
        stateLock.lock()
        let exists = wakeObserver != nil
        stateLock.unlock()
        guard !exists else { return }

        let center = NSWorkspace.shared.notificationCenter
        let sleepObs = center.addObserver(
            forName: NSWorkspace.willSleepNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            self?.handleSleep()
        }
        let wakeObs = center.addObserver(
            forName: NSWorkspace.didWakeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            self?.handleWake()
        }

        stateLock.lock()
        if running && wakeObserver == nil {
            sleepObserver = sleepObs
            wakeObserver = wakeObs
            stateLock.unlock()
        } else {
            stateLock.unlock()
            center.removeObserver(sleepObs)
            center.removeObserver(wakeObs)
        }
    }

    private func handleSleep() {
        switcherService.cancelTrackpadSession()
        resetActiveSession()
        monitor.stop()
    }

    private func handleWake() {
        let task = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(800))
            guard !Task.isCancelled, let self, self.isRunning else { return }
            self.monitor.stop()
            _ = self.monitor.start()
        }
        stateLock.lock()
        let previous = wakeRecoveryTask
        if wakeObserver != nil { wakeRecoveryTask = task }
        stateLock.unlock()
        previous?.cancel()
    }

    fileprivate func removeSleepWakeNotifications() {
        stateLock.lock()
        let sleepObs = sleepObserver
        let wakeObs = wakeObserver
        sleepObserver = nil
        wakeObserver = nil
        let task = wakeRecoveryTask
        wakeRecoveryTask = nil
        stateLock.unlock()

        task?.cancel()
        let center = NSWorkspace.shared.notificationCenter
        if let sleepObs { center.removeObserver(sleepObs) }
        if let wakeObs { center.removeObserver(wakeObs) }
    }
}
