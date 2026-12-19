import CoreFoundation
import Darwin
import Foundation

/// Reads Apple Silicon SoC die thermal channels exposed through `IOHIDEventSystemClient`
/// (`PrimaryUsagePage: 0xff00, PrimaryUsage: 5`) when `AppleSMC` lacks legacy `Tp*`/`Te*`/`Tf*` keys.
/// Symbols resolve lazily via `dlsym` and degrade to `[]` if unavailable.
nonisolated enum HIDThermalSensorService {

    private static let vendorUsagePage = 0xff00
    private static let thermalUsage = 5
    private static let temperatureEventType: Int64 = 15
    private static let temperatureEventField = Int32(15 << 16)

    private struct Symbols {
        let createClient: @convention(c) (CFAllocator?) -> UnsafeMutableRawPointer?
        let setMatching: @convention(c) (UnsafeMutableRawPointer, CFDictionary) -> Void
        let copyServices: @convention(c) (UnsafeMutableRawPointer) -> Unmanaged<CFArray>?
        let copyProperty: @convention(c) (UnsafeMutableRawPointer, CFString) -> Unmanaged<CFTypeRef>?
        let copyEvent: @convention(c) (UnsafeMutableRawPointer, Int64, Int32, Int64) -> UnsafeMutableRawPointer?
        let getFloatValue: @convention(c) (UnsafeMutableRawPointer, Int32) -> Double

        static let resolved: Symbols? = {
            let frameworkPath = "/System/Library/Frameworks/IOKit.framework/IOKit"
            guard let handle = dlopen(frameworkPath, RTLD_LAZY),
                  let createSym = dlsym(handle, "IOHIDEventSystemClientCreate"),
                  let matchingSym = dlsym(handle, "IOHIDEventSystemClientSetMatching"),
                  let servicesSym = dlsym(handle, "IOHIDEventSystemClientCopyServices"),
                  let propertySym = dlsym(handle, "IOHIDServiceClientCopyProperty"),
                  let eventSym = dlsym(handle, "IOHIDServiceClientCopyEvent"),
                  let floatSym = dlsym(handle, "IOHIDEventGetFloatValue") else {
                return nil
            }

            return Symbols(
                createClient: unsafeBitCast(
                    createSym,
                    to: (@convention(c) (CFAllocator?) -> UnsafeMutableRawPointer?).self
                ),
                setMatching: unsafeBitCast(
                    matchingSym,
                    to: (@convention(c) (UnsafeMutableRawPointer, CFDictionary) -> Void).self
                ),
                copyServices: unsafeBitCast(
                    servicesSym,
                    to: (@convention(c) (UnsafeMutableRawPointer) -> Unmanaged<CFArray>?).self
                ),
                copyProperty: unsafeBitCast(
                    propertySym,
                    to: (@convention(c) (UnsafeMutableRawPointer, CFString) -> Unmanaged<CFTypeRef>?).self
                ),
                copyEvent: unsafeBitCast(
                    eventSym,
                    to: (@convention(c) (UnsafeMutableRawPointer, Int64, Int32, Int64) -> UnsafeMutableRawPointer?).self
                ),
                getFloatValue: unsafeBitCast(
                    floatSym,
                    to: (@convention(c) (UnsafeMutableRawPointer, Int32) -> Double).self
                )
            )
        }()
    }

    static func readDieTemperatures() -> [Double] {
        guard let symbols = Symbols.resolved else { return [] }
        return sessionStore.readTemperatures(symbols: symbols)
    }

    static func invalidateSession() {
        sessionStore.invalidate()
    }

    private struct DieSensor {
        let productName: String
        let service: UnsafeMutableRawPointer
    }

    private final class CachedSession {
        let client: Unmanaged<AnyObject>
        let services: CFArray
        let dieSensors: [DieSensor]

        init(client: Unmanaged<AnyObject>, services: CFArray, dieSensors: [DieSensor]) {
            self.client = client
            self.services = services
            self.dieSensors = dieSensors
        }

        deinit {
            client.release()
        }
    }

    private final class SessionStore: @unchecked Sendable {
        private let lock = NSLock()
        private var cachedSession: CachedSession?

        func invalidate() {
            lock.withLock {
                cachedSession = nil
            }
        }

        func readTemperatures(symbols: Symbols) -> [Double] {
            lock.lock()
            defer { lock.unlock() }

            if let existing = cachedSession {
                let values = Self.sample(session: existing, symbols: symbols)
                if !values.isEmpty {
                    return values
                }
                cachedSession = nil
            }

            guard let fresh = Self.makeSession(symbols: symbols) else {
                return []
            }
            let values = Self.sample(session: fresh, symbols: symbols)
            if !values.isEmpty {
                cachedSession = fresh
            }
            return values
        }

        private static func makeSession(symbols: Symbols) -> CachedSession? {
            guard let rawClient = symbols.createClient(kCFAllocatorDefault) else {
                return nil
            }
            let retainedClient = Unmanaged<AnyObject>.fromOpaque(rawClient)
            var shouldReleaseClient = true
            defer {
                if shouldReleaseClient {
                    retainedClient.release()
                }
            }

            let matching = [
                "PrimaryUsagePage": vendorUsagePage,
                "PrimaryUsage": thermalUsage
            ] as CFDictionary
            symbols.setMatching(rawClient, matching)

            guard let services = symbols.copyServices(rawClient)?.takeRetainedValue() else {
                return nil
            }

            let serviceCount = CFArrayGetCount(services)
            guard serviceCount > 0 else { return nil }

            var dieSensors: [DieSensor] = []
            dieSensors.reserveCapacity(serviceCount)
            for index in 0..<serviceCount {
                guard let rawService = CFArrayGetValueAtIndex(services, index) else { continue }
                let service = UnsafeMutableRawPointer(mutating: rawService)
                guard let productName = symbols.copyProperty(service, "Product" as CFString)?
                    .takeRetainedValue() as? String,
                      HIDThermalSensorPolicy.isDieTemperatureSensor(productName: productName) else {
                    continue
                }
                dieSensors.append(DieSensor(productName: productName, service: service))
            }
            guard !dieSensors.isEmpty else { return nil }

            shouldReleaseClient = false
            return CachedSession(client: retainedClient, services: services, dieSensors: dieSensors)
        }

        private static func sample(session: CachedSession, symbols: Symbols) -> [Double] {
            var readings: [HIDThermalSensorPolicy.Reading] = []
            readings.reserveCapacity(session.dieSensors.count)

            for sensor in session.dieSensors {
                guard let event = symbols.copyEvent(sensor.service, temperatureEventType, 0, 0) else {
                    continue
                }
                defer { Unmanaged<AnyObject>.fromOpaque(event).release() }
                let celsius = symbols.getFloatValue(event, temperatureEventField)
                readings.append(HIDThermalSensorPolicy.Reading(productName: sensor.productName, celsius: celsius))
            }
            return HIDThermalSensorPolicy.acceptedDieTemperatures(from: readings)
        }
    }

    private static let sessionStore = SessionStore()
}
