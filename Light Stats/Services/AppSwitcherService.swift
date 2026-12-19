//
//  AppSwitcherService.swift
//  Light Stats
//

import AppKit
import Carbon
import CoreGraphics
import Foundation
import OSLog

/// Keyboard intents recognized by the full-window grid switcher.
nonisolated enum AppSwitcherKey: Equatable {
    case begin(backwards: Bool)
    case next
    case previous
    case upRow
    case downRow
    case confirm
    case cancel
    /// Anything else: the switcher steps aside and the event continues to the application.
    case passthrough
}

/// How the active switcher session was opened.
nonisolated enum AppSwitcherOrigin: String, Sendable {
    case commandTab
    case trackpad
}

nonisolated protocol AppSwitcherControlling: AnyObject {
    var isRunning: Bool { get }
    var onSessionChanged: ((AppSwitcherSession) -> Void)? { get set }
    var onSessionEnded: ((_ committed: WindowPreviewItem?) -> Void)? { get set }
    /// Fired when keyboard or pointer ends a trackpad-initiated session so the trackpad tap resets.
    var onTrackpadSessionEndedExternally: (() -> Void)? { get set }
    var sessionProvider: (() -> AppSwitcherSession)? { get set }
    func start() -> Bool
    func stop()
    func setSuspended(_ suspended: Bool)
    func setCapturesCommandTab(_ enabled: Bool)
    func setGridColumns(_ columns: Int)
    func hover(_ windowIndex: Int)
    func choose(_ windowIndex: Int)
    func setPanelFrame(_ frame: CGRect?)
    func beginTrackpadSession() -> Bool
    func stepTrackpadHorizontal(_ steps: Int) -> Bool
    func stepTrackpadVertical(_ rowSteps: Int) -> Bool
    func commitTrackpadSession()
    func cancelTrackpadSession()
}

/// Coordinates the full-window grid switcher session across keyboard (`⌘Tab`) and trackpad gestures.
///
/// Safety invariants:
/// - Never swallows `⌘Tab` when `capturesCommandTab` is off or when `sessionProvider` yields no windows;
/// - Any unrelated key cancels an open session and passes straight through (so `⌘Q` still quits);
/// - `Command` release commits only `⌘Tab`-initiated sessions; trackpad sessions commit on finger release,
///   `Return`, or clicking a tile, and cancel on `Escape` or clicking outside the panel;
/// - Never performs Accessibility queries or `@MainActor` hops synchronously inside the event tap.
nonisolated final class AppSwitcherService: AppSwitcherControlling, @unchecked Sendable {

    private let logger = AppLogger(category: "AppSwitcher")
    private let stateLock = NSLock()

    private var running = false
    private var suspended = false
    private var capturesCommandTab = true
    private var disabledBySecureInput = false
    private var session = AppSwitcherSession(windows: [])
    private var sessionOrigin: AppSwitcherOrigin = .commandTab
    private var gridColumns = AppSwitcherGridLayout.preferredColumns
    private var deliveryRevision: UInt64 = 0
    private var tapGeneration: UInt64 = 0
    private var secureInputRecoveryToken: UInt64 = 0

    private var tapRunLoop: CFRunLoop?
    private var tapThread: Thread?
    private var eventTap: CFMachPort?
    private var wakeObserver: NSObjectProtocol?
    private var wakeRecoveryTask: Task<Void, Never>?
    private var secureInputRecoveryTask: Task<Void, Never>?
    private var panelFrame: CGRect?

    var onSessionChanged: ((AppSwitcherSession) -> Void)?
    var onSessionEnded: ((WindowPreviewItem?) -> Void)?
    var onTrackpadSessionEndedExternally: (() -> Void)?
    var sessionProvider: (() -> AppSwitcherSession)?

    nonisolated var isRunning: Bool {
        stateLock.lock(); defer { stateLock.unlock() }
        return running
    }

    var isSessionActive: Bool {
        stateLock.lock(); defer { stateLock.unlock() }
        return session.isShowing
    }

    deinit {
        stop()
    }

    // MARK: - Lifecycle

    nonisolated func start() -> Bool {
        guard !isRunning else { return true }
        guard AccessibilityPermission.isTrusted(prompt: false) else {
            logger.debug("App switcher needs Accessibility for an active event tap")
            return false
        }

        stateLock.lock()
        guard !running else { stateLock.unlock(); return true }
        running = true
        disabledBySecureInput = false
        tapGeneration &+= 1
        let generation = tapGeneration
        let thread = Thread { [weak self] in self?.runTapLoop(generation: generation) }
        thread.name = "com.lightstats.app-switcher"
        thread.qualityOfService = .userInteractive
        tapThread = thread
        stateLock.unlock()

        registerForWakeNotifications()
        thread.start()
        return true
    }

    nonisolated func stop() {
        removeWakeObserver()

        stateLock.lock()
        guard running else { stateLock.unlock(); return }
        running = false
        disabledBySecureInput = false
        tapGeneration &+= 1
        let hadSession = session.isShowing
        let origin = sessionOrigin
        session.cancel()
        let loop = tapRunLoop
        tapRunLoop = nil
        tapThread = nil
        eventTap = nil
        stateLock.unlock()

        if hadSession {
            if origin == .trackpad { notifyTrackpadEndedExternally() }
            notifySessionEnded(nil)
        }
        if let loop {
            CFRunLoopStop(loop)
            CFRunLoopWakeUp(loop)
        }
    }

    nonisolated func setCapturesCommandTab(_ enabled: Bool) {
        stateLock.lock()
        let shouldCancel = !enabled && session.isShowing && sessionOrigin == .commandTab
        capturesCommandTab = enabled
        if shouldCancel {
            session.cancel()
        }
        stateLock.unlock()
        if shouldCancel {
            notifySessionEnded(nil)
        }
    }

    nonisolated func setGridColumns(_ columns: Int) {
        stateLock.lock()
        gridColumns = max(columns, 1)
        stateLock.unlock()
    }

    nonisolated func setSuspended(_ suspended: Bool) {
        stateLock.lock()
        self.suspended = suspended
        let hadSession = suspended && session.isShowing
        let origin = sessionOrigin
        if suspended {
            session.cancel()
        }
        stateLock.unlock()
        if suspended {
            if hadSession, origin == .trackpad { notifyTrackpadEndedExternally() }
            notifySessionEnded(nil)
        } else {
            requestTapRecovery()
        }
    }

    // MARK: - Pointer

    func setPanelFrame(_ frame: CGRect?) {
        stateLock.lock()
        panelFrame = frame
        stateLock.unlock()
    }

    func hover(_ windowIndex: Int) {
        guard mutateSession({ $0.selectWindow(at: windowIndex) }) else { return }
        publishSession()
    }

    func choose(_ windowIndex: Int) {
        stateLock.lock()
        guard running, !suspended, session.isShowing else { stateLock.unlock(); return }
        let origin = sessionOrigin
        _ = session.selectWindow(at: windowIndex)
        let chosen = session.commit()
        stateLock.unlock()
        if origin == .trackpad { notifyTrackpadEndedExternally() }
        notifySessionEnded(chosen)
    }

    nonisolated static func swallowsClick(isShowing: Bool, panelFrame: CGRect?, point: CGPoint) -> Bool {
        guard isShowing, let panelFrame else { return false }
        return !panelFrame.contains(point)
    }

    // MARK: - Trackpad Session Entry Points

    func beginTrackpadSession() -> Bool {
        guard beginSession(backwards: false, origin: .trackpad) else { return false }
        publishSession()
        return true
    }

    func stepTrackpadHorizontal(_ steps: Int) -> Bool {
        guard steps != 0 else { return false }
        let moved = mutateSession { session in
            session.advance(by: steps, wraps: false)
        }
        if moved { publishSession() }
        return moved
    }

    func stepTrackpadVertical(_ rowSteps: Int) -> Bool {
        guard rowSteps != 0 else { return false }
        stateLock.lock()
        guard running, !suspended, session.isShowing else { stateLock.unlock(); return false }
        let cols = gridColumns
        let moved = session.moveRow(by: rowSteps, columns: cols, wraps: false)
        stateLock.unlock()
        if moved { publishSession() }
        return moved
    }

    func commitTrackpadSession() {
        stateLock.lock()
        guard session.isShowing, sessionOrigin == .trackpad else { stateLock.unlock(); return }
        let chosen = session.commit()
        stateLock.unlock()
        notifySessionEnded(chosen)
    }

    func cancelTrackpadSession() {
        stateLock.lock()
        guard session.isShowing, sessionOrigin == .trackpad else { stateLock.unlock(); return }
        session.cancel()
        stateLock.unlock()
        notifySessionEnded(nil)
    }

    // MARK: - Candidate & Session Mutation

    func candidateSession(backwards: Bool, origin: AppSwitcherOrigin = .commandTab) -> AppSwitcherSession? {
        guard let provider = sessionProvider else { return nil }
        var candidate = provider()
        guard !candidate.windows.isEmpty else { return nil }
        candidate.selectInitialWindow(
            backwards: backwards,
            startsAtCurrentWindow: origin == .trackpad
        )
        guard candidate.selectedWindow != nil else { return nil }
        return candidate
    }

    private func beginSession(backwards: Bool, origin: AppSwitcherOrigin) -> Bool {
        guard let candidate = candidateSession(backwards: backwards, origin: origin) else { return false }

        stateLock.lock()
        guard running, !suspended else { stateLock.unlock(); return false }
        session = candidate
        sessionOrigin = origin
        stateLock.unlock()

        DiagnosticLogService.record(category: "appSwitcher", action: "switcherSession", fields: [
            "origin": .publicValue(origin.rawValue),
            "windows": .publicValue(String(candidate.windows.count))
        ])
        return true
    }

    private func mutateSession(_ update: (inout AppSwitcherSession) -> Bool) -> Bool {
        stateLock.lock(); defer { stateLock.unlock() }
        guard running, !suspended, session.isShowing else { return false }
        return update(&session)
    }

    private func isCurrentDelivery(_ revision: UInt64) -> Bool {
        stateLock.lock(); defer { stateLock.unlock() }
        return deliveryRevision == revision
    }

    private func publishSession() {
        stateLock.lock()
        let current = session
        deliveryRevision &+= 1
        let revision = deliveryRevision
        stateLock.unlock()
        Task { @MainActor [weak self] in
            guard let self, self.isCurrentDelivery(revision) else { return }
            self.onSessionChanged?(current)
        }
    }

    private func commitFromKeyboard() {
        stateLock.lock()
        let origin = sessionOrigin
        let window = session.commit()
        stateLock.unlock()
        if origin == .trackpad { notifyTrackpadEndedExternally() }
        notifySessionEnded(window)
    }

    private func cancelFromInput() {
        stateLock.lock()
        let wasShowing = session.isShowing
        let origin = sessionOrigin
        session.cancel()
        stateLock.unlock()
        guard wasShowing else { return }
        if origin == .trackpad { notifyTrackpadEndedExternally() }
        notifySessionEnded(nil)
    }

    private func notifyTrackpadEndedExternally() {
        Task { @MainActor [weak self] in
            self?.onTrackpadSessionEndedExternally?()
        }
    }

    private func notifySessionEnded(_ window: WindowPreviewItem?) {
        stateLock.lock()
        deliveryRevision &+= 1
        let revision = deliveryRevision
        stateLock.unlock()
        Task { @MainActor [weak self] in
            guard let self, self.isCurrentDelivery(revision) else { return }
            self.onSessionEnded?(window)
        }
    }
}

// MARK: - Event Tap & Key Model

nonisolated extension AppSwitcherService {

    enum KeyCode {
        static let returnKey: Int64 = 36
        static let tab: Int64 = 48
        static let escape: Int64 = 53
        static let enterKey: Int64 = 76
        static let leftArrow: Int64 = 123
        static let rightArrow: Int64 = 124
        static let downArrow: Int64 = 125
        static let upArrow: Int64 = 126
    }

    static func intent(
        keyCode: Int64,
        flags: CGEventFlags,
        isShowing: Bool,
        origin: AppSwitcherOrigin = .commandTab,
        capturesCommandTab: Bool = true
    ) -> AppSwitcherKey {
        let hasCommand = flags.contains(.maskCommand)
        let hasShift = flags.contains(.maskShift)
        let allowsBareNavigation = isShowing && origin == .trackpad

        switch keyCode {
        case KeyCode.tab:
            if isShowing && (hasCommand || allowsBareNavigation) {
                return hasShift ? .previous : .next
            }
            guard !isShowing, hasCommand, capturesCommandTab else { return .passthrough }
            return .begin(backwards: hasShift)
        case KeyCode.leftArrow:
            return isShowing && (hasCommand || allowsBareNavigation) ? .previous : .passthrough
        case KeyCode.rightArrow:
            return isShowing && (hasCommand || allowsBareNavigation) ? .next : .passthrough
        case KeyCode.upArrow:
            return isShowing && (hasCommand || allowsBareNavigation) ? .upRow : .passthrough
        case KeyCode.downArrow:
            return isShowing && (hasCommand || allowsBareNavigation) ? .downRow : .passthrough
        case KeyCode.returnKey, KeyCode.enterKey:
            return isShowing ? .confirm : .passthrough
        case KeyCode.escape:
            return isShowing ? .cancel : .passthrough
        default:
            return .passthrough
        }
    }

    fileprivate func isRunning(generation: UInt64) -> Bool {
        stateLock.lock(); defer { stateLock.unlock() }
        return running && tapGeneration == generation
    }

    fileprivate func runTapLoop(generation: UInt64) {
        var consecutiveFailures = 0
        var rapidRecreates = 0
        while isRunning(generation: generation) {
            guard let (tap, source) = makeTap() else {
                consecutiveFailures += 1
                if consecutiveFailures >= 3 { break }
                Thread.sleep(forTimeInterval: 0.2 * Double(consecutiveFailures))
                continue
            }
            consecutiveFailures = 0
            let startedAt = ProcessInfo.processInfo.systemUptime
            runTapSession(tap: tap, source: source, generation: generation)
            let elapsed = ProcessInfo.processInfo.systemUptime - startedAt
            if isRunning(generation: generation) {
                if elapsed < 0.05 {
                    rapidRecreates += 1
                    Thread.sleep(forTimeInterval: min(0.5, 0.05 * Double(rapidRecreates)))
                } else {
                    rapidRecreates = 0
                }
            }
        }

        stateLock.lock()
        if tapGeneration == generation {
            running = false
            tapRunLoop = nil
            tapThread = nil
            eventTap = nil
            disabledBySecureInput = false
        }
        stateLock.unlock()
        logger.info("App switcher stopped")
    }

    private func runTapSession(tap: CFMachPort, source: CFRunLoopSource, generation: UInt64) {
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
            logger.info("App switcher started")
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
            if let current = tapRunLoop, CFEqual(current, runLoop) { tapRunLoop = nil }
            if let currentTap = eventTap, CFEqual(currentTap, tap) { eventTap = nil }
        }
        stateLock.unlock()
    }

    private func makeTap() -> (CFMachPort, CFRunLoopSource)? {
        let mask: CGEventMask = (1 << CGEventType.keyDown.rawValue)
            | (1 << CGEventType.flagsChanged.rawValue)
            | (1 << CGEventType.leftMouseDown.rawValue)
            | (1 << CGEventType.rightMouseDown.rawValue)
            | (1 << CGEventType.otherMouseDown.rawValue)

        let callback: CGEventTapCallBack = { _, type, event, refcon in
            guard let refcon else { return Unmanaged.passUnretained(event) }
            let service = Unmanaged<AppSwitcherService>.fromOpaque(refcon).takeUnretainedValue()
            let disposition = service.handle(type: type, event: event)
            return disposition == .swallow ? nil : Unmanaged.passUnretained(event)
        }

        guard let tap = CGEvent.tapCreate(
            tap: .cgSessionEventTap,
            place: .headInsertEventTap,
            options: .defaultTap,
            eventsOfInterest: mask,
            callback: callback,
            userInfo: Unmanaged.passUnretained(self).toOpaque()
        ) else {
            logger.error("Failed to create app switcher event tap")
            return nil
        }
        guard let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0) else {
            logger.error("Failed to create run loop source for app switcher tap")
            CGEvent.tapEnable(tap: tap, enable: false)
            CFMachPortInvalidate(tap)
            return nil
        }
        return (tap, source)
    }

    private enum Disposition { case pass, swallow }

    private func handle(type: CGEventType, event: CGEvent) -> Disposition {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            handleTapDisabled(type: type)
            return .pass
        }

        stateLock.lock()
        let active = running && !suspended
        let isShowing = session.isShowing
        let origin = sessionOrigin
        let commandTabOn = capturesCommandTab
        let currentPanelFrame = panelFrame
        let cols = gridColumns
        stateLock.unlock()
        guard active else { return .pass }

        switch type {
        case .keyDown:
            return handleKeyDown(
                event: event,
                isShowing: isShowing,
                origin: origin,
                capturesCommandTab: commandTabOn,
                columns: cols
            )
        case .leftMouseDown, .rightMouseDown, .otherMouseDown:
            guard Self.swallowsClick(isShowing: isShowing, panelFrame: currentPanelFrame, point: event.location) else {
                return .pass
            }
            if origin == .trackpad {
                cancelFromInput()
            }
            return .swallow
        case .flagsChanged:
            guard isShowing, origin == .commandTab, !event.flags.contains(.maskCommand) else { return .pass }
            commitFromKeyboard()
            return .pass
        default:
            return .pass
        }
    }

    private func handleKeyDown(
        event: CGEvent,
        isShowing: Bool,
        origin: AppSwitcherOrigin,
        capturesCommandTab: Bool,
        columns: Int
    ) -> Disposition {
        let key = Self.intent(
            keyCode: event.getIntegerValueField(.keyboardEventKeycode),
            flags: event.flags,
            isShowing: isShowing,
            origin: origin,
            capturesCommandTab: capturesCommandTab
        )

        if case .passthrough = key {
            if isShowing { cancelFromInput() }
            return .pass
        }

        if case .begin(let backwards) = key {
            guard !isShowing, beginSession(backwards: backwards, origin: .commandTab) else { return .pass }
            publishSession()
            return .swallow
        }

        guard isShowing else { return .pass }

        switch key {
        case .next:
            _ = mutateSession { $0.advance(by: 1, wraps: true) }
        case .previous:
            _ = mutateSession { $0.advance(by: -1, wraps: true) }
        case .upRow:
            _ = mutateSession { $0.moveRow(by: -1, columns: columns, wraps: true) }
        case .downRow:
            _ = mutateSession { $0.moveRow(by: 1, columns: columns, wraps: true) }
        case .confirm:
            commitFromKeyboard()
            return .swallow
        case .cancel:
            cancelFromInput()
            return .swallow
        case .begin, .passthrough:
            return .pass
        }
        publishSession()
        return .swallow
    }

    private func handleTapDisabled(type: CGEventType) {
        stateLock.lock()
        let activeTap = running ? eventTap : nil
        stateLock.unlock()
        guard let activeTap else { return }

        if type == .tapDisabledByUserInput && IsSecureEventInputEnabled() {
            stateLock.lock()
            let shouldRecord = !disabledBySecureInput
            disabledBySecureInput = true
            stateLock.unlock()
            cancelFromInput()
            if shouldRecord {
                EventTapDiagnostics.recordDisabled(tap: "appSwitcher", type: type)
            }
            scheduleSecureInputRecoveryIfNeeded()
            return
        }

        CGEvent.tapEnable(tap: activeTap, enable: true)
        clearSecureInputRecoveryState()
        EventTapDiagnostics.recordDisabled(tap: "appSwitcher", type: type)
        cancelFromInput()
        if !CGEvent.tapIsEnabled(tap: activeTap) {
            CFRunLoopStop(CFRunLoopGetCurrent())
        }
    }
}

// MARK: - Wake & Recovery

nonisolated extension AppSwitcherService {

    fileprivate func registerForWakeNotifications() {
        stateLock.lock()
        let alreadyRegistered = wakeObserver != nil
        stateLock.unlock()
        guard !alreadyRegistered else { return }

        let observer = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didWakeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            self?.handleSystemWake()
        }

        stateLock.lock()
        if running && wakeObserver == nil {
            wakeObserver = observer
            stateLock.unlock()
        } else {
            stateLock.unlock()
            NSWorkspace.shared.notificationCenter.removeObserver(observer)
        }
    }

    private func handleSystemWake() {
        requestTapRecovery()
        let task = Task { [weak self] in
            try? await Task.sleep(for: .seconds(1))
            guard !Task.isCancelled else { return }
            self?.requestTapRecovery()
        }
        stateLock.lock()
        let previous = wakeRecoveryTask
        let shouldKeep = wakeObserver != nil
        if shouldKeep {
            wakeRecoveryTask = task
        }
        stateLock.unlock()
        previous?.cancel()
        if !shouldKeep {
            task.cancel()
        }
    }

    fileprivate func removeWakeObserver() {
        stateLock.lock()
        let observer = wakeObserver
        wakeObserver = nil
        let wakeTask = wakeRecoveryTask
        wakeRecoveryTask = nil
        let secureTask = secureInputRecoveryTask
        secureInputRecoveryTask = nil
        secureInputRecoveryToken &+= 1
        stateLock.unlock()

        wakeTask?.cancel()
        secureTask?.cancel()
        if let observer {
            NSWorkspace.shared.notificationCenter.removeObserver(observer)
        }
    }

    fileprivate func requestTapRecovery() {
        stateLock.lock()
        let active = running
        let shouldRestart = !active && wakeObserver != nil
        let loop = active ? tapRunLoop : nil
        stateLock.unlock()

        if shouldRestart {
            _ = start()
            return
        }
        guard let loop else { return }

        CFRunLoopPerformBlock(loop, CFRunLoopMode.commonModes.rawValue) { [weak self] in
            self?.reEnableIfNeeded()
        }
        CFRunLoopWakeUp(loop)
    }

    private func reEnableIfNeeded() {
        stateLock.lock()
        let tap = running ? eventTap : nil
        stateLock.unlock()
        guard let tap else { return }
        guard !IsSecureEventInputEnabled() else { return }

        clearSecureInputRecoveryState()

        guard !CGEvent.tapIsEnabled(tap: tap) else { return }
        CGEvent.tapEnable(tap: tap, enable: true)
        if !CGEvent.tapIsEnabled(tap: tap) {
            CFRunLoopStop(CFRunLoopGetCurrent())
        }
    }

    fileprivate func scheduleSecureInputRecoveryIfNeeded() {
        stateLock.lock()
        guard running, disabledBySecureInput, secureInputRecoveryTask == nil else {
            stateLock.unlock()
            return
        }
        secureInputRecoveryToken &+= 1
        let token = secureInputRecoveryToken
        secureInputRecoveryTask = Task { [weak self] in
            defer { self?.clearSecureInputRecoveryTask(token: token) }
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(1))
                guard !Task.isCancelled, let self, self.isWaitingOnSecureInput else { return }
                guard !IsSecureEventInputEnabled() else { continue }
                self.requestTapRecovery()
            }
        }
        stateLock.unlock()
    }

    private var isWaitingOnSecureInput: Bool {
        stateLock.lock(); defer { stateLock.unlock() }
        return running && disabledBySecureInput
    }

    private func clearSecureInputRecoveryTask(token: UInt64) {
        stateLock.lock()
        if secureInputRecoveryToken == token {
            secureInputRecoveryTask = nil
        }
        stateLock.unlock()
    }

    fileprivate func clearSecureInputRecoveryState() {
        stateLock.lock()
        disabledBySecureInput = false
        let task = secureInputRecoveryTask
        secureInputRecoveryTask = nil
        secureInputRecoveryToken &+= 1
        stateLock.unlock()
        task?.cancel()
    }
}
