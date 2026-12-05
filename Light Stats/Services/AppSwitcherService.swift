//
//  AppSwitcherService.swift
//  Light Stats
//

import AppKit
import Carbon
import CoreGraphics
import Foundation
import OSLog

/// The keys the switcher consumes.
///
/// A value type rather than raw key codes at each call site, so the mapping from a `CGEvent` to an
/// intent is one small function that can be read at a glance.
nonisolated enum AppSwitcherKey: Equatable {
    case begin(backwards: Bool)
    case next
    case previous
    case nextWindow
    case previousWindow
    case cancel
    /// Anything else: the switcher steps aside and the event continues to the application.
    case passthrough
}

protocol AppSwitcherControlling: AnyObject {
    var isRunning: Bool { get }
    /// The session moved; the controller draws it.
    var onSessionChanged: ((AppSwitcherSession) -> Void)? { get set }
    /// The user released ⌘ (commit) or pressed Escape (cancel).
    var onSessionEnded: ((_ committed: WindowPreviewItem?) -> Void)? { get set }
    func start() -> Bool
    func stop()
    func setSuspended(_ suspended: Bool)
    /// Which panel shape the next session uses. Set from the main thread when settings change.
    func setMode(_ mode: AppSwitcherMode)
    /// Supplies the applications and windows to switch between, on demand.
    var sessionProvider: (() -> AppSwitcherSession)? { get set }
    /// The pointer moved onto a row of the panel: make it the selection.
    func hover(_ target: AppSwitcherPointerTarget)
    /// The pointer clicked a row: select it and switch to it now.
    func choose(_ target: AppSwitcherPointerTarget)
    /// Where the panel is, in screen coordinates. The tap needs it to tell a click on the panel
    /// from a click anywhere else.
    func setPanelFrame(_ frame: CGRect?)
}

/// Which row of the switcher the pointer is on.
///
/// The application strip and the window strip are two levels of one session, so the pointer speaks
/// the same vocabulary as the keyboard: pick one, or take it.
nonisolated enum AppSwitcherPointerTarget: Equatable {
    case application(Int)
    case window(Int)
}

/// Replaces ⌘Tab with a window-level switcher.
///
/// **This is the one service in the app that takes a system gesture away from macOS**, and the whole
/// design is shaped by that:
///
/// - the tap is **active** (`.defaultTap`), because the system switcher has to be suppressed — a
///   listen-only tap would show our panel *and* the system's;
/// - nothing is ever swallowed unless a session actually started. If the provider returns nothing,
///   or the panel cannot be shown, the event is passed through and macOS' own switcher works
///   normally. A switcher that eats ⌘Tab and then shows nothing is worse than not having one;
/// - any key that is not part of the gesture cancels the session and is passed through, so ⌘Q while
///   a session is open still quits the frontmost application instead of being silently dropped;
/// - the tap is torn down the moment the feature is switched off, and `stop()` cancels any session.
nonisolated final class AppSwitcherService: AppSwitcherControlling, @unchecked Sendable {

    private let logger = AppLogger(category: "AppSwitcher")
    private let stateLock = NSLock()

    private var running = false
    private var suspended = false
    private var disabledBySecureInput = false
    private var session = AppSwitcherSession(groups: [])
    private var switcherMode: AppSwitcherMode = .twoLevel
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
        session.cancel()
        let loop = tapRunLoop
        tapRunLoop = nil
        tapThread = nil
        eventTap = nil
        stateLock.unlock()

        if hadSession {
            notifySessionEnded(nil)
        }
        if let loop {
            CFRunLoopStop(loop)
            CFRunLoopWakeUp(loop)
        }
    }

    nonisolated func setMode(_ mode: AppSwitcherMode) {
        stateLock.lock()
        switcherMode = mode
        stateLock.unlock()
    }

    nonisolated func setSuspended(_ suspended: Bool) {
        stateLock.lock()
        self.suspended = suspended
        if suspended {
            session.cancel()
        }
        stateLock.unlock()
        if suspended {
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

    /// 指针悬停即选中。和 Tab 走同一条会话变更路径，所以画出来的选中项永远只有一套。
    func hover(_ target: AppSwitcherPointerTarget) {
        guard mutateSession({ Self.apply(target, to: &$0) }) else { return }
        publishSession()
    }

    /// 点下去就是提交：不再等 ⌘ 抬起。抬起时那一遍会在空会话上返回 nil，什么也不做。
    func choose(_ target: AppSwitcherPointerTarget) {
        stateLock.lock()
        guard running, !suspended, session.isShowing else { stateLock.unlock(); return }
        Self.apply(target, to: &session)
        let chosen = session.commit()
        stateLock.unlock()
        notifySessionEnded(chosen)
    }

    /// 一次鼠标按下该不该被吞掉。
    ///
    /// 会话开着时鼠标是模态的：点在面板里放给面板处理（悬停、点击都靠它），点在面板外直接
    /// 吃掉——否则那一下既落到了别的 App 上，又会和 ⌘ 抬起时的提交撞在一起。
    nonisolated static func swallowsClick(isShowing: Bool, panelFrame: CGRect?, point: CGPoint) -> Bool {
        guard isShowing, let panelFrame else { return false }
        return !panelFrame.contains(point)
    }

    /// 指针目标和键盘走的是同一套会话变更：悬停选中、点击提交，都从这里进。
    static func apply(_ target: AppSwitcherPointerTarget, to session: inout AppSwitcherSession) {
        switch target {
        case .application(let index):
            // 已经选中的那个 App 不动：鼠标扫过它的图标，不该把已经选好的窗口重置回第一个。
            guard index != session.groupIndex else { return }
            session.selectGroup(at: index)
        case .window(let index):
            session.selectWindow(at: index)
        }
    }

    // MARK: - Tap

    private func isRunning(generation: UInt64) -> Bool {
        stateLock.lock(); defer { stateLock.unlock() }
        return running && tapGeneration == generation
    }

    private func runTapLoop(generation: UInt64) {
        var consecutiveFailures = 0
        var rapidRecreates = 0
        while isRunning(generation: generation) {
            guard let (tap, source) = makeTap() else {
                consecutiveFailures += 1
                if consecutiveFailures >= 3 {
                    break
                }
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
            if let current = tapRunLoop, CFEqual(current, runLoop) {
                tapRunLoop = nil
            }
            if let currentTap = eventTap, CFEqual(currentTap, tap) {
                eventTap = nil
            }
        }
        stateLock.unlock()
    }

    private func makeTap() -> (CFMachPort, CFRunLoopSource)? {
        let mask: CGEventMask = (1 << CGEventType.keyDown.rawValue)
            | (1 << CGEventType.flagsChanged.rawValue)
            // Mouse-down events so a session can be modal for the pointer as well as the keyboard.
            | (1 << CGEventType.leftMouseDown.rawValue)
            | (1 << CGEventType.rightMouseDown.rawValue)
            | (1 << CGEventType.otherMouseDown.rawValue)

        let callback: CGEventTapCallBack = { _, type, event, refcon in
            guard let refcon else { return Unmanaged.passUnretained(event) }
            let service = Unmanaged<AppSwitcherService>.fromOpaque(refcon).takeUnretainedValue()
            let disposition = service.handle(type: type, event: event)
            // The callback's contract: return the event to pass it on, `nil` to swallow it.
            return disposition == .swallow ? nil : Unmanaged.passUnretained(event)
        }

        guard let tap = CGEvent.tapCreate(
            tap: .cgSessionEventTap,
            place: .headInsertEventTap,
            // Active, not listen-only: suppressing the system switcher is the whole point.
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
            cancelIfActive()
            if shouldRecord {
                EventTapDiagnostics.recordDisabled(tap: "appSwitcher", type: type)
            }
            scheduleSecureInputRecoveryIfNeeded()
            return
        }

        CGEvent.tapEnable(tap: activeTap, enable: true)
        clearSecureInputRecoveryState()
        EventTapDiagnostics.recordDisabled(tap: "appSwitcher", type: type)
        cancelIfActive()
        if !CGEvent.tapIsEnabled(tap: activeTap) {
            CFRunLoopStop(CFRunLoopGetCurrent())
        }
    }

    private func handle(type: CGEventType, event: CGEvent) -> Disposition {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            handleTapDisabled(type: type)
            return .pass
        }

        stateLock.lock()
        let isRunning = running
        let isSuspended = suspended
        let isShowing = session.isShowing
        let currentPanelFrame = panelFrame
        stateLock.unlock()
        guard isRunning, !isSuspended else { return .pass }

        switch type {
        case .keyDown:
            return handleKeyDown(event: event, isShowing: isShowing)
        case .leftMouseDown, .rightMouseDown, .otherMouseDown:
            return Self.swallowsClick(isShowing: isShowing, panelFrame: currentPanelFrame, point: event.location)
                ? .swallow : .pass
        case .flagsChanged:
            // Command released: the gesture is over and the selection is committed.
            guard isShowing, !event.flags.contains(.maskCommand) else { return .pass }
            commit()
            // Not swallowed: the flagsChanged event carries no action, and eating it would confuse
            // anything else watching modifier state.
            return .pass
        default:
            return .pass
        }
    }

    private func handleKeyDown(event: CGEvent, isShowing: Bool) -> Disposition {
        let key = Self.intent(
            keyCode: event.getIntegerValueField(.keyboardEventKeycode),
            flags: event.flags,
            isShowing: isShowing
        )

        // Anything that is not part of the gesture ends the session and continues to the
        // application — so ⌘Q while the switcher is open still quits instead of being dropped.
        if case .passthrough = key {
            if isShowing { cancel() }
            return .pass
        }

        // Tab starts the session, and starting one is the only thing that may happen while none is
        // open. If there is nothing to switch to, the event goes back to the system switcher rather
        // than being swallowed into a panel that never appears.
        if case .begin(let backwards) = key {
            guard !isShowing, beginSession(backwards: backwards) else { return .pass }
            publishSession()
            return .swallow
        }

        guard isShowing else { return .pass }

        switch key {
        case .next:
            mutateSession { $0.advance(by: 1) }
        case .previous:
            mutateSession { $0.advance(by: -1) }
        case .nextWindow:
            mutateSession { $0.moveWindow(by: 1) }
        case .previousWindow:
            mutateSession { $0.moveWindow(by: -1) }
        case .cancel:
            // Escape while the switcher is open must not reach the application — with ⌘ held it
            // would otherwise be some other command.
            cancel()
            return .swallow
        case .begin, .passthrough:
            return .pass
        }
        publishSession()
        return .swallow
    }

    /// The keys this switcher understands, by Carbon virtual key code.
    enum KeyCode {
        static let tab: Int64 = 48
        static let escape: Int64 = 53
        static let leftArrow: Int64 = 123
        static let rightArrow: Int64 = 124
        static let downArrow: Int64 = 125
        static let upArrow: Int64 = 126
    }

    /// Maps a key event to an intent. Pure, so the whole key model is readable in one place.
    static func intent(keyCode: Int64, flags: CGEventFlags, isShowing: Bool) -> AppSwitcherKey {
        let hasCommand = flags.contains(.maskCommand)
        let hasShift = flags.contains(.maskShift)

        switch keyCode {
        case KeyCode.tab:
            return tabIntent(hasCommand: hasCommand, hasShift: hasShift, isShowing: isShowing)
        case KeyCode.upArrow, KeyCode.leftArrow:
            return hasCommand && isShowing ? .previousWindow : .passthrough
        case KeyCode.downArrow, KeyCode.rightArrow:
            return hasCommand && isShowing ? .nextWindow : .passthrough
        case KeyCode.escape:
            return isShowing ? .cancel : .passthrough
        default:
            // ⌘` walks the current application's windows on macOS; the switcher already puts every
            // window one Tab away, so it is left to the system.
            return .passthrough
        }
    }

    /// Tab is the only key whose meaning depends on whether a session is already open: it starts one
    /// when there is none, and moves the selection when there is.
    private static func tabIntent(hasCommand: Bool, hasShift: Bool, isShowing: Bool) -> AppSwitcherKey {
        guard hasCommand else { return .passthrough }
        guard isShowing else { return .begin(backwards: hasShift) }
        return hasShift ? .previous : .next
    }

    // MARK: - Session

    /// The session a start would install, or `nil` when there is nothing to switch to.
    ///
    /// Not `private`: the provider hands back its own `AppSwitcherSession` (which is `.twoLevel` by
    /// default), so what makes the user's choice reach the panel is this function overriding that
    /// mode from `setMode`. A test cannot start a real session — that needs the event tap and its
    /// Accessibility grant — so the decision itself is reachable from here.
    func candidateSession(backwards: Bool) -> AppSwitcherSession? {
        guard let provider = sessionProvider else { return nil }
        let listed = provider()
        guard !listed.flatWindows.isEmpty else { return nil }
        stateLock.lock()
        let mode = switcherMode
        stateLock.unlock()
        var candidate = listed.mode == mode
            ? listed
            : AppSwitcherSession(groups: listed.groups, mode: mode)
        candidate.selectInitialGroup(backwards: backwards)
        guard candidate.selectedWindow != nil else { return nil }
        return candidate
    }

    private func beginSession(backwards: Bool) -> Bool {
        guard let candidate = candidateSession(backwards: backwards) else { return false }

        stateLock.lock()
        guard running, !suspended else { stateLock.unlock(); return false }
        session = candidate
        stateLock.unlock()
        // Which shape the panel was actually told to draw, and what it was told to draw it from —
        // the one question a live report of "the wrong mode appeared" cannot answer any other way.
        DiagnosticLogService.record(category: "appSwitcher", action: "switcherSession", fields: [
            "mode": .publicValue(candidate.mode.rawValue),
            "groups": .publicValue(String(candidate.groups.count)),
            "flatWindows": .publicValue(String(candidate.flatWindows.count))
        ])
        return true
    }

    private func mutateSession(_ update: (inout AppSwitcherSession) -> Void) -> Bool {
        stateLock.lock(); defer { stateLock.unlock() }
        guard running, !suspended, session.isShowing else { return false }
        update(&session)
        return true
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

    private func commit() {
        stateLock.lock()
        let window = session.commit()
        stateLock.unlock()
        notifySessionEnded(window)
    }

    private func cancel() {
        stateLock.lock()
        session.cancel()
        stateLock.unlock()
        notifySessionEnded(nil)
    }

    private func cancelIfActive() {
        stateLock.lock()
        let wasShowing = session.isShowing
        session.cancel()
        stateLock.unlock()
        if wasShowing {
            notifySessionEnded(nil)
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

// MARK: - Wake & Recovery

nonisolated extension AppSwitcherService {

    private func registerForWakeNotifications() {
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

    private func removeWakeObserver() {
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

    private func requestTapRecovery() {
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

    private func scheduleSecureInputRecoveryIfNeeded() {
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

    private func clearSecureInputRecoveryState() {
        stateLock.lock()
        disabledBySecureInput = false
        let task = secureInputRecoveryTask
        secureInputRecoveryTask = nil
        secureInputRecoveryToken &+= 1
        stateLock.unlock()
        task?.cancel()
    }
}
