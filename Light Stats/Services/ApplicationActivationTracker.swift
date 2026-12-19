//
//  ApplicationActivationTracker.swift
//  Light Stats
//

import AppKit
import CoreGraphics
import Foundation

/// Records which applications and individual windows the user has focused, most recent first.
///
/// Lock-protected rather than actor-isolated because the switcher taps read it from their own
/// threads, inside event callbacks, where hopping to the main actor is not an option.
nonisolated final class ApplicationActivationTracker: @unchecked Sendable {

    static let shared = ApplicationActivationTracker()

    private let lock = NSLock()
    private var recency: [pid_t] = []
    private var focusedWindowIDs: [CGWindowID] = []
    private let maximumEntries = 40
    private let maximumWindowEntries = 80

    /// PIDs, most recently activated first.
    var order: [pid_t] {
        lock.lock()
        defer { lock.unlock() }
        return recency
    }

    /// Individual `CGWindowID`s, most recently focused first (covering intra-app `⌘~`, clicks,
    /// and cross-Space window switches).
    var windowOrder: [CGWindowID] {
        lock.lock()
        defer { lock.unlock() }
        return focusedWindowIDs
    }

    private init() {}

    func record(processID: pid_t) {
        guard processID != ProcessInfo.processInfo.processIdentifier else { return }
        lock.lock()
        recency.removeAll { $0 == processID }
        recency.insert(processID, at: 0)
        if recency.count > maximumEntries {
            recency.removeLast(recency.count - maximumEntries)
        }
        lock.unlock()
    }

    func recordWindow(_ windowID: CGWindowID) {
        guard windowID > 0 else { return }
        lock.lock()
        if focusedWindowIDs.first == windowID {
            lock.unlock()
            return
        }
        focusedWindowIDs.removeAll { $0 == windowID }
        focusedWindowIDs.insert(windowID, at: 0)
        if focusedWindowIDs.count > maximumWindowEntries {
            focusedWindowIDs.removeLast(focusedWindowIDs.count - maximumWindowEntries)
        }
        lock.unlock()
    }

    /// Seeds the order at launch from the applications already running, so the very first ⌘Tab of a
    /// session is not arbitrary.
    func seed(from applications: [NSRunningApplication]) {
        lock.lock()
        defer { lock.unlock() }
        guard recency.isEmpty else { return }
        recency = applications
            .filter {
                $0.activationPolicy == .regular
                    && $0.processIdentifier != ProcessInfo.processInfo.processIdentifier
            }
            .map(\.processIdentifier)
    }

    /// Drops entries for applications that have quit, so a long session does not accumulate PIDs
    /// that no longer mean anything.
    func prune(keeping running: Set<pid_t>) {
        lock.lock()
        recency.removeAll { !running.contains($0) }
        lock.unlock()
    }

    func pruneWindows(keeping activeWindowIDs: Set<CGWindowID>) {
        guard !activeWindowIDs.isEmpty else { return }
        lock.lock()
        focusedWindowIDs.removeAll { !activeWindowIDs.contains($0) }
        lock.unlock()
    }

    /// Test seam.
    func reset() {
        lock.lock()
        recency.removeAll()
        focusedWindowIDs.removeAll()
        lock.unlock()
    }
}
