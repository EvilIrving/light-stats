//
//  MultitouchTrackpadMonitor.swift
//  Light Stats
//
//  Lazily resolves `MultitouchSupport.framework` via `dlsym` to stream hardware contact frames
//  directly from built-in and Magic Trackpad devices. WindowServer emits no `CGEvent` gesture frames
//  while fingers rest stationary on a trackpad (and synthesizes mouse-drag events instead when
//  Three-Finger Drag is enabled), so raw multitouch frames are required to detect a stationary
//  three-finger pause. Degrades to an inert no-op if symbols are absent.
//

import CoreFoundation
import CoreGraphics
import Darwin
import Foundation

/// Decoded fingertip contact from `MultitouchSupport.framework`'s 96-byte 64-bit `MTTouch` C struct.
/// Reads fields by explicit C ABI byte offsets (`loadUnaligned`) rather than assuming Swift struct
/// layout matches C layout across compiler versions.
nonisolated struct RawMTTouch: Equatable, Sendable {
    static let cByteStride = 96
    static let timestampOffset = 8
    static let pathIDOffset = 16
    static let phaseOffset = 20
    static let normalizedXOffset = 32
    static let normalizedYOffset = 36
    static let majorAxisOffset = 60
    static let zDensityOffset = 92

    var timestamp: Double
    var pathID: Int32
    /// `3` = did touch down, `4` = touching/moving on surface.
    var phase: UInt32
    var normalizedX: Float
    var normalizedY: Float
    var majorAxis: Float
    var zDensity: Float

    static func decode(from buffer: UnsafeRawPointer, index: Int) -> RawMTTouch {
        let base = index * cByteStride
        return RawMTTouch(
            timestamp: buffer.loadUnaligned(fromByteOffset: base + timestampOffset, as: Double.self),
            pathID: buffer.loadUnaligned(fromByteOffset: base + pathIDOffset, as: Int32.self),
            phase: buffer.loadUnaligned(fromByteOffset: base + phaseOffset, as: UInt32.self),
            normalizedX: buffer.loadUnaligned(fromByteOffset: base + normalizedXOffset, as: Float.self),
            normalizedY: buffer.loadUnaligned(fromByteOffset: base + normalizedYOffset, as: Float.self),
            majorAxis: buffer.loadUnaligned(fromByteOffset: base + majorAxisOffset, as: Float.self),
            zDensity: buffer.loadUnaligned(fromByteOffset: base + zDensityOffset, as: Float.self)
        )
    }

    var isTouchingSurface: Bool {
        phase == 3 || phase == 4
    }

    /// Filters out large resting palm contacts along the pad edge while keeping flat thumbs/fingertips.
    var isLikelyPalm: Bool {
        majorAxis > 55.0
    }
}

private typealias MTContactRefconCallbackC = @convention(c) (
    UnsafeMutableRawPointer?,
    UnsafeRawPointer?,
    Int32,
    Double,
    UInt32,
    UnsafeMutableRawPointer?
) -> Int32

private nonisolated let multitouchContactTrampoline: MTContactRefconCallbackC = { device, rawTouches, count, _, _, refcon in
    guard let refcon else { return 0 }
    let monitor = Unmanaged<MultitouchTrackpadMonitor>.fromOpaque(refcon).takeUnretainedValue()
    monitor.handleRawFrame(device: device, rawTouches: rawTouches, count: Int(count))
    return 0
}

/// Streams normalized fingertip contact frames from trackpad devices without linking private
/// frameworks at build time.
nonisolated final class MultitouchTrackpadMonitor: @unchecked Sendable {

    private struct Symbols {
        var createList: @convention(c) () -> Unmanaged<CFArray>?
        var getFamilyID: (@convention(c) (UnsafeMutableRawPointer, UnsafeMutablePointer<Int32>) -> Int32)?
        var registerCallback: @convention(c) (
            UnsafeMutableRawPointer,
            MTContactRefconCallbackC,
            UnsafeMutableRawPointer?
        ) -> Int32
        var unregisterCallback: (@convention(c) (
            UnsafeMutableRawPointer,
            MTContactRefconCallbackC
        ) -> Int32)?
        var deviceStart: @convention(c) (UnsafeMutableRawPointer, Int32) -> Int32
        var deviceStop: @convention(c) (UnsafeMutableRawPointer) -> Int32

        static let resolved: Symbols? = {
            let path = "/System/Library/PrivateFrameworks/MultitouchSupport.framework/MultitouchSupport"
            guard let handle = dlopen(path, RTLD_LAZY) else { return nil }
            guard let createListSym = dlsym(handle, "MTDeviceCreateList"),
                  let registerSym = dlsym(handle, "MTRegisterContactFrameCallbackWithRefcon"),
                  let startSym = dlsym(handle, "MTDeviceStart"),
                  let stopSym = dlsym(handle, "MTDeviceStop") else {
                return nil
            }
            let familySym = dlsym(handle, "MTDeviceGetFamilyID")
            let unregisterSym = dlsym(handle, "MTUnregisterContactFrameCallback")

            return Symbols(
                createList: unsafeBitCast(createListSym, to: (@convention(c) () -> Unmanaged<CFArray>?).self),
                getFamilyID: familySym.map {
                    unsafeBitCast($0, to: (@convention(c) (UnsafeMutableRawPointer, UnsafeMutablePointer<Int32>) -> Int32).self)
                },
                registerCallback: unsafeBitCast(
                    registerSym,
                    to: (@convention(c) (UnsafeMutableRawPointer, MTContactRefconCallbackC, UnsafeMutableRawPointer?) -> Int32).self
                ),
                unregisterCallback: unregisterSym.map {
                    unsafeBitCast($0, to: (@convention(c) (UnsafeMutableRawPointer, MTContactRefconCallbackC) -> Int32).self)
                },
                deviceStart: unsafeBitCast(startSym, to: (@convention(c) (UnsafeMutableRawPointer, Int32) -> Int32).self),
                deviceStop: unsafeBitCast(stopSym, to: (@convention(c) (UnsafeMutableRawPointer) -> Int32).self)
            )
        }()
    }

    /// Magic Mouse family IDs (`112`, `113`) must not be treated as trackpads.
    private static let excludedMouseFamilyIDs: Set<Int32> = [112, 113]

    private let lifecycleLock = NSLock()
    private let lock = NSLock()
    private var retainedDeviceList: CFArray?
    private var startedDevices: [UnsafeMutableRawPointer] = []
    private var activeDevice: UnsafeMutableRawPointer?
    private var isStarted = false

    var onFrame: (([TrackpadTouchSample]) -> Void)?

    deinit {
        stop()
    }

    func start() -> Bool {
        guard let symbols = Symbols.resolved else {
            DiagnosticLogService.record(
                level: .error,
                category: "windowManagement",
                action: "trackpadMonitorUnavailable",
                fields: ["reasonCode": "multitouchSymbolsUnavailable"]
            )
            return false
        }

        lifecycleLock.lock()
        defer { lifecycleLock.unlock() }

        lock.lock()
        if isStarted {
            let hasDevices = !startedDevices.isEmpty
            lock.unlock()
            return hasDevices
        }
        lock.unlock()

        guard let unmanagedList = symbols.createList() else {
            DiagnosticLogService.record(
                level: .info,
                category: "windowManagement",
                action: "trackpadMonitorUnavailable",
                fields: ["reasonCode": "noMultitouchDeviceList"]
            )
            return false
        }

        let array = unmanagedList.takeRetainedValue()
        let total = CFArrayGetCount(array)
        var attached: [UnsafeMutableRawPointer] = []
        let refcon = Unmanaged.passUnretained(self).toOpaque()

        for index in 0..<total {
            guard let rawPtr = CFArrayGetValueAtIndex(array, index) else { continue }
            let device = UnsafeMutableRawPointer(mutating: rawPtr)
            if let getFamily = symbols.getFamilyID {
                var familyID: Int32 = -1
                if getFamily(device, &familyID) == 0, Self.excludedMouseFamilyIDs.contains(familyID) {
                    continue
                }
            }
            guard symbols.registerCallback(device, multitouchContactTrampoline, refcon) != 0 else {
                continue
            }
            let startResult = symbols.deviceStart(device, 0)
            guard startResult == 0 else {
                _ = symbols.unregisterCallback?(device, multitouchContactTrampoline)
                continue
            }
            attached.append(device)
        }

        guard !attached.isEmpty else {
            DiagnosticLogService.record(
                level: .info,
                category: "windowManagement",
                action: "trackpadMonitorUnavailable",
                fields: ["reasonCode": "noTrackpadHardwareFound"]
            )
            return false
        }

        lock.lock()
        retainedDeviceList = array
        startedDevices = attached
        activeDevice = nil
        isStarted = true
        lock.unlock()
        return true
    }

    func stop() {
        lifecycleLock.lock()
        defer { lifecycleLock.unlock() }

        lock.lock()
        guard isStarted else {
            lock.unlock()
            return
        }
        isStarted = false
        let devices = startedDevices
        let keptDeviceList = retainedDeviceList
        startedDevices = []
        activeDevice = nil
        retainedDeviceList = nil
        lock.unlock()

        guard let symbols = Symbols.resolved else { return }
        // Keep `CFArray` alive until `MTDeviceStop` finishes so `mt_ThreadedMTEntry`'s final
        // `_CFRelease` cannot race into `__MTDeviceRelease -> MTDeviceStop` on another thread.
        withExtendedLifetime(keptDeviceList) {
            for device in devices {
                _ = symbols.unregisterCallback?(device, multitouchContactTrampoline)
                _ = symbols.deviceStop(device)
            }
        }
    }

    static func decodeSamples(rawTouches: UnsafeRawPointer?, count: Int) -> [TrackpadTouchSample] {
        guard let rawTouches, count > 0 else { return [] }
        var samples: [TrackpadTouchSample] = []
        samples.reserveCapacity(count)
        for index in 0..<count {
            let raw = RawMTTouch.decode(from: rawTouches, index: index)
            guard raw.isTouchingSurface, !raw.isLikelyPalm else { continue }
            let x = CGFloat(raw.normalizedX)
            let y = CGFloat(raw.normalizedY)
            guard x.isFinite, y.isFinite else { continue }
            samples.append(
                TrackpadTouchSample(
                    id: String(raw.pathID),
                    position: CGPoint(x: x, y: y)
                )
            )
        }
        return samples
    }

    fileprivate func handleRawFrame(
        device: UnsafeMutableRawPointer?,
        rawTouches: UnsafeRawPointer?,
        count: Int
    ) {
        let samples = Self.decodeSamples(rawTouches: rawTouches, count: count)

        lock.lock()
        guard isStarted else {
            lock.unlock()
            return
        }
        if let currentActive = activeDevice, let device, currentActive != device {
            lock.unlock()
            return
        }
        activeDevice = samples.isEmpty ? nil : device
        let callback = onFrame
        lock.unlock()

        callback?(samples)
    }
}
