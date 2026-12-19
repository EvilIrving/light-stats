//
//  FocusedWindowObserver.swift
//  Light Stats
//

import AppKit
import ApplicationServices
import CoreFoundation
import Foundation

private nonisolated let focusedWindowAXCallback: AXObserverCallback = { _, element, notification, refcon in
    guard let refcon else { return }
    let notifName = notification as String
    let resolvedWindowID = PrivateWindowServerAPI.shared.windowID(of: element)
    let observerBox = Unmanaged<FocusedWindowObserver>.fromOpaque(refcon).takeUnretainedValue()
    Task { @MainActor in
        observerBox.handleNotification(name: notifName, windowID: resolvedWindowID)
    }
}

/// Tracks intra-application window focus changes (`⌘~`, clicking another window of the same app,
/// opening or closing a sibling window) on the single frontmost external application so multi-window
/// apps maintain exact per-window MRU order without system-wide AX observers.
@MainActor
final class FocusedWindowObserver {

    private var observedPID: pid_t?
    private var axObserver: AXObserver?
    private var appElement: AXUIElement?

    var onWindowFocusOrStructureChanged: ((CGWindowID?) -> Void)?

    func observeFrontmostApplication(_ pid: pid_t?) {
        guard let pid, pid > 0, pid != ProcessInfo.processInfo.processIdentifier else {
            stop()
            return
        }
        if observedPID == pid, axObserver != nil {
            recordCurrentFocusedWindow(of: pid)
            return
        }
        stop()

        var created: AXObserver?
        guard AXObserverCreate(pid, focusedWindowAXCallback, &created) == .success,
              let observer = created else {
            return
        }

        let element = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(element, 0.08)
        let refcon = Unmanaged.passUnretained(self).toOpaque()

        _ = AXObserverAddNotification(observer, element, kAXFocusedWindowChangedNotification as CFString, refcon)
        _ = AXObserverAddNotification(observer, element, kAXMainWindowChangedNotification as CFString, refcon)
        _ = AXObserverAddNotification(observer, element, kAXWindowCreatedNotification as CFString, refcon)
        _ = AXObserverAddNotification(observer, element, kAXUIElementDestroyedNotification as CFString, refcon)

        CFRunLoopAddSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(observer), .commonModes)
        observedPID = pid
        axObserver = observer
        appElement = element

        recordCurrentFocusedWindow(of: pid)
    }

    func stop() {
        if let observer = axObserver {
            let source = AXObserverGetRunLoopSource(observer)
            CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes)
            if let element = appElement {
                _ = AXObserverRemoveNotification(observer, element, kAXFocusedWindowChangedNotification as CFString)
                _ = AXObserverRemoveNotification(observer, element, kAXMainWindowChangedNotification as CFString)
                _ = AXObserverRemoveNotification(observer, element, kAXWindowCreatedNotification as CFString)
                _ = AXObserverRemoveNotification(observer, element, kAXUIElementDestroyedNotification as CFString)
            }
        }
        axObserver = nil
        appElement = nil
        observedPID = nil
    }

    fileprivate func handleNotification(name: String, windowID: CGWindowID?) {
        if name == (kAXFocusedWindowChangedNotification as String)
            || name == (kAXMainWindowChangedNotification as String) {
            if let windowID, windowID > 0 {
                ApplicationActivationTracker.shared.recordWindow(windowID)
                onWindowFocusOrStructureChanged?(windowID)
            } else if let pid = observedPID {
                recordCurrentFocusedWindow(of: pid)
                onWindowFocusOrStructureChanged?(nil)
            }
        } else {
            onWindowFocusOrStructureChanged?(nil)
        }
    }

    private func recordCurrentFocusedWindow(of pid: pid_t) {
        AXCommandQueue.shared.async {
            let app = AXUIElementCreateApplication(pid)
            AXUIElementSetMessagingTimeout(app, 0.06)
            if let focused: AXUIElement = AXElementReader.attribute(kAXFocusedWindowAttribute, from: app),
               let wid = PrivateWindowServerAPI.shared.windowID(of: focused),
               wid > 0 {
                ApplicationActivationTracker.shared.recordWindow(wid)
            } else if let mainWin: AXUIElement = AXElementReader.attribute(kAXMainWindowAttribute, from: app),
                      let wid = PrivateWindowServerAPI.shared.windowID(of: mainWin),
                      wid > 0 {
                ApplicationActivationTracker.shared.recordWindow(wid)
            } else if let serverTop = WindowServerInventory.onScreenWindows().first(where: {
                $0.processID == pid && SwitcherWindowPolicy.isPreviewableServerEntry($0)
            }) {
                ApplicationActivationTracker.shared.recordWindow(serverTop.windowID)
            }
        }
    }
}
