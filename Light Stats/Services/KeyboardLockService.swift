//
//  KeyboardLockService.swift
//  Light Stats
//
//  清洁模式：在专用高优先级线程的独立 RunLoop 上同时挂载 HID 级与会话级
//  CGEventTap，拦截并吞掉所有键盘、系统功能键及非左键指针事件。
//  只管权限检测与 tap 生命周期，不创建任何 UI（遮罩窗口由 View 层负责）。
//

import ApplicationServices
import CoreFoundation
import CoreGraphics
import Foundation
import OSLog

protocol KeyboardLocking: AnyObject {
    func checkPermission(promptIfNeeded: Bool) -> Bool
    func start() -> Bool
    func stop()
    func ensureActive()
}

extension KeyboardLocking {
    func ensureActive() {}
}

/// 清洁模式事件拦截服务。
///
/// 关键约束：
/// 1) 优先在 `.cghidEventTap`（HID 入口）拦截，把事件挡在系统符号快捷键、媒体/亮度/音量键
///    （`NX_SYSDEFINED`）、Carbon 全局快捷键与第三方 tap 之前；同时挂载 `.cgSessionEventTap`
///    兜底会话级注入事件或在 HID tap 不可用时接管。
/// 2) 独立 `.userInteractive` 线程跑自己的 `CFRunLoop`，回调只做位判断并直接返回 `nil`，
///    彻底脱离主线程 UI/定时刷新负载，避免触发 `.tapDisabledByTimeout` 漏键。
nonisolated final class KeyboardLockService: KeyboardLocking, @unchecked Sendable {

    private final class StartOutcome: @unchecked Sendable {
        var hidTapActive = false
        var sessionTapActive = false
        var anyTapActive: Bool { hidTapActive || sessionTapActive }
    }

    private let logger = AppLogger(category: "KeyboardLock")
    private let stateLock = NSLock()
    private let sessionGroup = DispatchGroup()

    // 跨线程共享，由 stateLock 守护。
    private var running = false
    private var tapRunLoop: CFRunLoop?
    private var tapThread: Thread?

    // 仅在专用 tap 线程访问，无需加锁。
    private var hidTap: CFMachPort?
    private var hidSource: CFRunLoopSource?
    private var sessionTap: CFMachPort?
    private var sessionSource: CFRunLoopSource?

    private var isRunning: Bool {
        stateLock.lock(); defer { stateLock.unlock() }
        return running
    }

    deinit {
        stop()
    }

    func checkPermission(promptIfNeeded: Bool) -> Bool {
        AccessibilityPermission.isTrusted(prompt: promptIfNeeded)
    }

    func start() -> Bool {
        stateLock.lock()
        if running {
            stateLock.unlock()
            return true
        }
        stateLock.unlock()

        // 确保上一次停机的线程已完成 CFMachPortInvalidate。
        _ = sessionGroup.wait(timeout: .now() + 1)

        stateLock.lock()
        if running {
            stateLock.unlock()
            return true
        }
        running = true
        sessionGroup.enter()

        let ready = DispatchSemaphore(value: 0)
        let outcome = StartOutcome()
        let thread = Thread {
            self.runTapThread(ready: ready, outcome: outcome)
        }
        thread.name = "com.lightstats.keyboard-lock"
        thread.qualityOfService = .userInteractive
        tapThread = thread
        stateLock.unlock()

        thread.start()
        _ = ready.wait(timeout: .now() + 2)

        if outcome.anyTapActive {
            logger.info(
                "Keyboard lock started (hid=\(outcome.hidTapActive), session=\(outcome.sessionTapActive))"
            )
            DiagnosticLogService.record(
                category: "cleaningMode",
                action: "tapStarted",
                fields: [
                    "hidTap": outcome.hidTapActive ? "true" : "false",
                    "sessionTap": outcome.sessionTapActive ? "true" : "false",
                ]
            )
            return true
        }

        logger.error("Failed to create both HID and session keyboard event taps")
        DiagnosticLogService.record(
            level: .error,
            category: "cleaningMode",
            action: "tapStartFailed"
        )
        return false
    }

    func stop() {
        stateLock.lock()
        let wasRunning = running
        running = false
        let loop = tapRunLoop
        stateLock.unlock()

        guard wasRunning else { return }

        if let loop {
            CFRunLoopStop(loop)
            CFRunLoopWakeUp(loop)
        }
        _ = sessionGroup.wait(timeout: .now() + 1)
    }

    /// 供倒计时每秒巡检：若系统在无回调情况下静默禁用了任一 tap，在 tap 线程立即重新启用。
    func ensureActive() {
        stateLock.lock()
        let loop = running ? tapRunLoop : nil
        stateLock.unlock()

        guard let loop else { return }
        CFRunLoopPerformBlock(loop, CFRunLoopMode.commonModes.rawValue) { [weak self] in
            self?.reEnableTapsIfRunning(force: false)
        }
        CFRunLoopWakeUp(loop)
    }

    // MARK: - Tap Thread

    private func runTapThread(ready: DispatchSemaphore, outcome: StartOutcome) {
        defer {
            stateLock.lock()
            running = false
            tapRunLoop = nil
            tapThread = nil
            stateLock.unlock()
            sessionGroup.leave()
        }

        let hidPair = makeTap(location: .cghidEventTap)
        let sessionPair = makeTap(location: .cgSessionEventTap)

        outcome.hidTapActive = hidPair != nil
        outcome.sessionTapActive = sessionPair != nil

        guard outcome.anyTapActive, let runLoop = CFRunLoopGetCurrent() else {
            if let (tap, _) = hidPair {
                CGEvent.tapEnable(tap: tap, enable: false)
                CFMachPortInvalidate(tap)
            }
            if let (tap, _) = sessionPair {
                CGEvent.tapEnable(tap: tap, enable: false)
                CFMachPortInvalidate(tap)
            }
            outcome.hidTapActive = false
            outcome.sessionTapActive = false
            ready.signal()
            return
        }

        if let (tap, source) = hidPair {
            hidTap = tap
            hidSource = source
            CFRunLoopAddSource(runLoop, source, .commonModes)
            CGEvent.tapEnable(tap: tap, enable: true)
        }
        if let (tap, source) = sessionPair {
            sessionTap = tap
            sessionSource = source
            CFRunLoopAddSource(runLoop, source, .commonModes)
            CGEvent.tapEnable(tap: tap, enable: true)
        }

        stateLock.lock()
        tapRunLoop = runLoop
        let shouldRun = running
        stateLock.unlock()

        ready.signal()

        if shouldRun {
            while isRunning {
                let result = CFRunLoopRunInMode(.defaultMode, 1.0e10, false)
                if result == .stopped || result == .finished { break }
            }
        }

        teardownTaps(on: runLoop)
    }

    private func makeTap(location: CGEventTapLocation) -> (CFMachPort, CFRunLoopSource)? {
        let callback: CGEventTapCallBack = { _, type, event, refcon in
            guard let refcon else { return Unmanaged.passUnretained(event) }
            let service = Unmanaged<KeyboardLockService>.fromOpaque(refcon).takeUnretainedValue()
            return service.handle(type: type, event: event)
        }

        guard let tap = CGEvent.tapCreate(
            tap: location,
            place: .headInsertEventTap,
            options: .defaultTap,
            eventsOfInterest: KeyboardLockEventPolicy.swallowedEventMask,
            callback: callback,
            userInfo: Unmanaged.passUnretained(self).toOpaque()
        ) else {
            return nil
        }

        guard let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0) else {
            CGEvent.tapEnable(tap: tap, enable: false)
            CFMachPortInvalidate(tap)
            return nil
        }
        return (tap, source)
    }

    private func teardownTaps(on runLoop: CFRunLoop) {
        let pairs: [(CFMachPort?, CFRunLoopSource?)] = [
            (hidTap, hidSource),
            (sessionTap, sessionSource),
        ]
        hidTap = nil
        hidSource = nil
        sessionTap = nil
        sessionSource = nil

        for (tap, source) in pairs {
            if let tap {
                CGEvent.tapEnable(tap: tap, enable: false)
            }
            if let source {
                CFRunLoopRemoveSource(runLoop, source, .commonModes)
            }
            if let tap {
                CFMachPortInvalidate(tap)
            }
        }
    }

    @discardableResult
    private func reEnableTapsIfRunning(force: Bool) -> Bool {
        guard isRunning else { return false }
        if let hidTap, force || !CGEvent.tapIsEnabled(tap: hidTap) {
            CGEvent.tapEnable(tap: hidTap, enable: true)
        }
        if let sessionTap, force || !CGEvent.tapIsEnabled(tap: sessionTap) {
            CGEvent.tapEnable(tap: sessionTap, enable: true)
        }
        return true
    }

    /// 吞掉策略允许拦截的所有事件；系统因超时或用户输入临时禁用 tap 时立即恢复。
    private func handle(type: CGEventType, event: CGEvent) -> Unmanaged<CGEvent>? {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            if reEnableTapsIfRunning(force: true) {
                EventTapDiagnostics.recordDisabled(tap: "keyboardLock", type: type)
            }
            return Unmanaged.passUnretained(event)
        }

        guard isRunning else {
            return Unmanaged.passUnretained(event)
        }

        if KeyboardLockEventPolicy.shouldSwallow(eventTypeRawValue: type.rawValue) {
            return nil
        }
        return Unmanaged.passUnretained(event)
    }
}
