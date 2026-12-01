//
//  WindowSnappingService+MenuValidation.swift
//  Light Stats
//

import AppKit
import ApplicationServices
import Foundation

nonisolated extension WindowSnappingService {

    func canPerform(_ target: SnapTarget) -> Bool {
        if case .visibility(let command) = target {
            return !command.requiresHiddenApplications || hiddenApplicationCount > 0
        }
        guard checkPermission(promptIfNeeded: false),
              let processID = NSWorkspace.shared.frontmostApplication?.processIdentifier else { return false }
        return canPerform(target, forApplication: processID)
    }

    func canPerform(_ action: WindowSnapAction, forApplication processID: pid_t) -> Bool {
        canPerform(.action(action), forApplication: processID)
    }

    func canPerform(_ target: SnapTarget, forApplication processID: pid_t) -> Bool {
        if let action = target.action, action.isWindowControl {
            return WindowControlService.canPerform(action, processID: processID)
        }
        if case .visibility(let command) = target {
            return !command.requiresHiddenApplications || hiddenApplicationCount > 0
        }
        guard checkPermission(promptIfNeeded: false),
              let window = focusedWindow(forApplication: processID) else { return false }
        return canPlace(target, on: window, processID: processID)
    }

    struct MenuValidationCache {
        let processID: pid_t
        let capturedAt: TimeInterval
        let isTrusted: Bool
        let window: AXUIElement?
        let isFullScreen: Bool
        let isMinimized: Bool
        let isSettable: Bool
        var canRestore: Bool?
        var windowControlResults: [WindowSnapAction: Bool] = [:]
    }

    private static let menuValidationTTL: TimeInterval = 0.25

    /// Reuses one short-lived AX snapshot across an NSMenu validation pass so opening
    /// the menu does not issue hundreds of redundant synchronous AX round trips on MainActor.
    func canPerformForMenu(_ target: SnapTarget, forApplication processID: pid_t) -> Bool {
        if case .visibility(let command) = target {
            return !command.requiresHiddenApplications || hiddenApplicationCount > 0
        }
        let now = ProcessInfo.processInfo.systemUptime
        var snapshot = menuValidationSnapshot(for: processID, at: now)

        if let action = target.action, action.isWindowControl {
            if let cached = snapshot.windowControlResults[action] {
                return cached
            }
            let allowed = WindowControlService.canPerform(action, processID: processID)
            snapshot.windowControlResults[action] = allowed
            storeMenuValidationCache(snapshot)
            return allowed
        }

        guard snapshot.isTrusted, let window = snapshot.window, !snapshot.isFullScreen else {
            return false
        }

        switch target {
        case .action(.restore):
            if let cached = snapshot.canRestore {
                return cached
            }
            let allowed = canRestoreWindow(window)
            snapshot.canRestore = allowed
            storeMenuValidationCache(snapshot)
            return allowed
        case .action(.minimize):
            return !snapshot.isMinimized
        case .action(.nextDisplay), .action(.previousDisplay):
            return ScreenGeometryProvider.cachedScreens().count > 1
        case .visibility:
            return true
        case .region, .action:
            guard !snapshot.isMinimized else { return false }
            if supportsNativeCommand(for: target, processID: processID) {
                return true
            }
            return snapshot.isSettable
        }
    }

    private func storeMenuValidationCache(_ snapshot: MenuValidationCache) {
        menuValidationLock.lock()
        menuValidationCache = snapshot
        menuValidationLock.unlock()
    }

    private func menuValidationSnapshot(for processID: pid_t, at now: TimeInterval) -> MenuValidationCache {
        menuValidationLock.lock()
        let existing = menuValidationCache
        menuValidationLock.unlock()
        if let existing,
           existing.processID == processID,
           now - existing.capturedAt < Self.menuValidationTTL {
            return existing
        }
        let isTrusted = checkPermission(promptIfNeeded: false)
        let window = isTrusted ? focusedWindow(forApplication: processID) : nil
        let fullScreen = window.map { isWindowFullScreen($0) } ?? false
        let minimized = window.map { isWindowMinimized($0) } ?? false
        let settable = (window != nil && !fullScreen && !minimized)
            ? WindowFrameResolver.isSettable(window!)
            : false
        let fresh = MenuValidationCache(
            processID: processID,
            capturedAt: now,
            isTrusted: isTrusted,
            window: window,
            isFullScreen: fullScreen,
            isMinimized: minimized,
            isSettable: settable
        )
        storeMenuValidationCache(fresh)
        return fresh
    }
}
