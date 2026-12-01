//
//  EventTapDiagnostics.swift
//  Light Stats
//

import CoreGraphics
import Foundation

/// Records silent macOS CGEventTap disables so stalls and dropped input leave evidence.
nonisolated enum EventTapDiagnostics {

    private static let lock = NSLock()
    nonisolated(unsafe) private static var disableCounts: [String: Int] = [:]

    static func recordDisabled(tap: String, type: CGEventType) {
        let reason: String
        switch type {
        case .tapDisabledByTimeout:
            reason = "timeout"
        case .tapDisabledByUserInput:
            reason = "userInput"
        default:
            reason = "other"
        }

        let key = "\(tap)|\(reason)"
        let count: Int = lock.withLock {
            let next = (disableCounts[key] ?? 0) + 1
            disableCounts[key] = next
            return next
        }

        DiagnosticLogService.recordThrottled(
            level: .warning,
            category: "eventTap",
            action: "disabled",
            identity: key,
            interval: 5,
            fields: [
                "tap": .publicValue(tap),
                "reason": .publicValue(reason),
                "totalCount": .publicValue(String(count))
            ]
        )
    }

    static func snapshot() -> [String: Int] {
        lock.withLock { disableCounts }
    }

    static func resetForTesting() {
        lock.withLock { disableCounts.removeAll() }
    }
}
