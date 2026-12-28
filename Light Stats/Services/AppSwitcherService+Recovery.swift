//
//  AppSwitcherService+Recovery.swift
//  Light Stats
//

import AppKit
import Carbon
import CoreGraphics
import Foundation

// MARK: - Wake & Recovery

nonisolated extension AppSwitcherService {

    func registerForWakeNotifications() {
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

    func removeWakeObserver() {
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

    func requestTapRecovery() {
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

    func scheduleSecureInputRecoveryIfNeeded() {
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

    func clearSecureInputRecoveryState() {
        stateLock.lock()
        disabledBySecureInput = false
        let task = secureInputRecoveryTask
        secureInputRecoveryTask = nil
        secureInputRecoveryToken &+= 1
        stateLock.unlock()
        task?.cancel()
    }
}
