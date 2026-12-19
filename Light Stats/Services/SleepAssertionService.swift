import Foundation
import IOKit.pwr_mgt

nonisolated enum SleepAssertionService {
    static func currentBlockers() -> [SleepBlocker] {
        var unmanaged: Unmanaged<CFDictionary>?
        let result = IOPMCopyAssertionsByProcess(&unmanaged)
        let retained = unmanaged?.takeRetainedValue()
        guard result == kIOReturnSuccess,
              let raw = retained as? [NSNumber: [[String: Any]]] else {
            return []
        }

        var mapped: [Int32: [[String: Any]]] = [:]
        mapped.reserveCapacity(raw.count)
        for (number, assertions) in raw {
            let pid = number.int32Value
            guard pid > 0 else { continue }
            mapped[pid, default: []].append(contentsOf: assertions)
        }
        return SleepAssertionPolicy.activeBlockers(from: mapped)
    }
}
