//
//  KeyboardLockEventPolicy.swift
//  Light Stats
//
//  Pure event-filtering policy for Cleaning Mode.
//
//  Cleaning Mode allows only basic pointer movement and left-clicks so the user
//  can click "End Cleaning Mode", plus AppKit internal non-input events. Every
//  keyboard event, system-defined media/brightness/volume key, trackpad gesture,
//  Touch Bar touch, scroll, and undocumented HID event type is swallowed.
//

import CoreGraphics

nonisolated enum KeyboardLockEventPolicy {

    /// Raw CGEventType values that must NOT be intercepted by the cleaning tap.
    ///
    /// Keeping pointer movement and left-clicks outside the tap mask ensures the
    /// cursor never stalls and the user can always click the exit button.
    static let passThroughEventTypes: Set<UInt32> = [
        0,  // kCGEventNull
        1,  // kCGEventLeftMouseDown
        2,  // kCGEventLeftMouseUp
        5,  // kCGEventMouseMoved
        6,  // kCGEventLeftMouseDragged
        8,  // NX_MOUSEENTERED
        9,  // NX_MOUSEEXITED
        13, // NX_KITDEFINED (AppKit internal)
        15, // NX_APPDEFINED (AppKit internal)
        16, // NSEventTypePeriodic (AppKit internal)
        17, // NSEventTypeCursorUpdate (AppKit internal)
        40, // NSEventTypeMouseCancelled (left-mouse tracking cancellation)
    ]

    /// Bitmask passed to `CGEvent.tapCreate`: every event bit except `passThroughEventTypes`.
    static let swallowedEventMask: CGEventMask = {
        var passThroughMask: CGEventMask = 0
        for rawValue in passThroughEventTypes where rawValue < 64 {
            passThroughMask |= (CGEventMask(1) << CGEventMask(rawValue))
        }
        return ~passThroughMask
    }()

    /// Final per-event guard inside the tap callback.
    static func shouldSwallow(eventTypeRawValue: UInt32) -> Bool {
        if eventTypeRawValue == CGEventType.tapDisabledByTimeout.rawValue
            || eventTypeRawValue == CGEventType.tapDisabledByUserInput.rawValue {
            return false
        }
        return !passThroughEventTypes.contains(eventTypeRawValue)
    }
}
