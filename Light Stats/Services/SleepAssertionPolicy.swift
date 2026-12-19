import Foundation

nonisolated enum SleepAssertionPolicy {
    private enum SleepPreventionKind {
        case display
        case system
    }

    private static let assertionKindsByType: [String: SleepPreventionKind] = [
        "PreventUserIdleDisplaySleep": .display,
        "NoDisplaySleepAssertion": .display,
        "PreventUserIdleSystemSleep": .system,
        "NoIdleSleepAssertion": .system,
        "PreventSystemSleep": .system
    ]

    private static let ignoredProcessNames: Set<String> = [
        "powerd",
        "windowserver"
    ]

    static func activeBlockers(from rawAssertionsByPID: [Int32: [[String: Any]]]) -> [SleepBlocker] {
        var mergedByLowerName: [String: SleepBlocker] = [:]

        for pid in rawAssertionsByPID.keys.sorted() where pid > 0 {
            guard let entries = rawAssertionsByPID[pid],
                  let pidBlocker = collapseEntries(entries, pid: pid) else {
                continue
            }
            let key = pidBlocker.processName.lowercased()
            if let existing = mergedByLowerName[key] {
                mergedByLowerName[key] = SleepBlocker(
                    pid: min(existing.pid, pidBlocker.pid),
                    processName: existing.pid <= pidBlocker.pid ? existing.processName : pidBlocker.processName,
                    preventsDisplaySleep: existing.preventsDisplaySleep || pidBlocker.preventsDisplaySleep
                )
            } else {
                mergedByLowerName[key] = pidBlocker
            }
        }

        return mergedByLowerName.values.sorted { lhs, rhs in
            if lhs.preventsDisplaySleep != rhs.preventsDisplaySleep {
                return lhs.preventsDisplaySleep && !rhs.preventsDisplaySleep
            }
            let comparison = lhs.processName.localizedCaseInsensitiveCompare(rhs.processName)
            if comparison != .orderedSame {
                return comparison == .orderedAscending
            }
            return lhs.pid < rhs.pid
        }
    }

    static func summaryText(for blockers: [SleepBlocker], maxVisible: Int = 2) -> String? {
        guard !blockers.isEmpty else { return nil }
        let limit = max(1, maxVisible)
        let visibleNames = blockers.prefix(limit).map(\.processName).joined(separator: ", ")
        let remaining = blockers.count - limit
        guard remaining > 0 else { return visibleNames }
        return "\(visibleNames) +\(remaining)"
    }

    private static func collapseEntries(_ entries: [[String: Any]], pid: Int32) -> SleepBlocker? {
        var resolvedName: String?
        var preventsDisplay = false
        var matchedAny = false

        for entry in entries {
            if let level = entry["AssertLevel"] as? NSNumber, level.intValue == 0 {
                continue
            }
            let rawType = (entry["AssertType"] as? String) ?? (entry["AssertionTrueType"] as? String)
            guard let rawType, let kind = assertionKindsByType[rawType] else {
                continue
            }
            guard let name = normalizedProcessName(from: entry["Process Name"] as? String) else {
                continue
            }
            matchedAny = true
            if resolvedName == nil {
                resolvedName = name
            }
            if kind == .display {
                preventsDisplay = true
            }
        }

        guard matchedAny, let resolvedName else { return nil }
        return SleepBlocker(
            pid: pid,
            processName: resolvedName,
            preventsDisplaySleep: preventsDisplay
        )
    }

    private static func normalizedProcessName(from rawName: String?) -> String? {
        guard let rawName else { return nil }
        var trimmed = rawName.trimmingCharacters(in: .whitespacesAndNewlines)
        if let lastSlash = trimmed.lastIndex(of: "/") {
            trimmed = String(trimmed[trimmed.index(after: lastSlash)...])
                .trimmingCharacters(in: .whitespacesAndNewlines)
        }
        guard !trimmed.isEmpty,
              !ignoredProcessNames.contains(trimmed.lowercased()) else {
            return nil
        }
        return trimmed
    }
}
