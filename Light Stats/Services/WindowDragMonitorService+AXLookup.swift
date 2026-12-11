//
//  WindowDragMonitorService+AXLookup.swift
//  Light Stats
//
//  Accessibility window element lookup helpers for WindowDragMonitorService.
//

import ApplicationServices
import CoreGraphics

nonisolated extension WindowDragMonitorService {

    static func windowFromServer(at point: CGPoint) -> AXUIElement? {
        guard let entry = WindowServerInventory.onScreenWindows().first(where: {
            $0.layer == 0 && $0.bounds.contains(point) && $0.bounds.width > 80 && $0.bounds.height > 60
        }) else { return nil }
        let application = AXUIElementCreateApplication(entry.processID)
        AXUIElementSetMessagingTimeout(application, 0.08)
        var windows = AXElementReader.elements(kAXWindowsAttribute, from: application)
        if windows.isEmpty {
            WindowFrameResolver.enableEnhancedUserInterface(for: entry.processID)
            windows = AXElementReader.elements(kAXWindowsAttribute, from: application)
        }
        return windows.first { window in
            AXUIElementSetMessagingTimeout(window, 0.06)
            if WindowFrameResolver.windowNumber(of: window) == entry.windowID { return true }
            guard let frame = WindowFrameResolver.frameFromAttributes(of: window) else { return false }
            return WindowSnapGeometry.framesApproximatelyEqual(frame, entry.bounds, tolerance: 3)
        }
    }

    static func windowElement(from element: AXUIElement) -> AXUIElement? {
        AXUIElementSetMessagingTimeout(element, 0.06)
        if let window: AXUIElement = AXElementReader.attribute(kAXWindowAttribute, from: element) {
            AXUIElementSetMessagingTimeout(window, 0.06)
            return window
        }
        var current: AXUIElement? = element
        for _ in 0..<8 {
            guard let candidate = current else { return nil }
            AXUIElementSetMessagingTimeout(candidate, 0.06)
            let role: String? = AXElementReader.attribute(kAXRoleAttribute, from: candidate)
            if role == kAXWindowRole as String { return candidate }
            current = AXElementReader.attribute(kAXParentAttribute, from: candidate)
        }
        return nil
    }
}
