import Foundation

// The system ps is setuid: native APIs cannot read every system process as a user.
// Keep one consistent CPU metric and full process coverage instead of mixing
// accessible-process interval samples with inaccessible-process lifetime averages.
nonisolated enum ProcessStats {
    private struct ParsedRow {
        let pid: Int32?
        let cpuPercent: Double
        let memPercent: Double
        let name: String
    }

    private static var currentAppProcessNames: Set<String> {
        [
            Bundle.main.executableURL?.lastPathComponent,
            Bundle.main.object(forInfoDictionaryKey: "CFBundleName") as? String
        ]
        .compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }
        .filter { !$0.isEmpty }
        .reduce(into: Set<String>()) { names, name in
            names.insert(name.lowercased())
        }
    }

    static func getTopCPUProcesses(count: Int = 5) async -> [TopProcess] {
        await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                let task = Process()
                task.executableURL = URL(fileURLWithPath: "/bin/ps")
                task.arguments = ["-Aceo", "pid,pcpu,pmem,comm", "-r"]
                var environment = ProcessInfo.processInfo.environment
                environment["LC_ALL"] = "C"
                task.environment = environment

                let pipe = Pipe()
                task.standardOutput = pipe
                task.standardError = FileHandle.nullDevice

                do {
                    try task.run()
                    let data = pipe.fileHandleForReading.readDataToEndOfFile()
                    task.waitUntilExit()
                    let output = String(data: data, encoding: .utf8) ?? ""
                    let processes = parseProcessOutput(output, maxCount: count)
                    continuation.resume(returning: processes)
                } catch {
                    continuation.resume(returning: [])
                }
            }
        }
    }

    static func parseProcessOutput(
        _ output: String,
        maxCount: Int,
        resolver: (Int32, String) -> (displayName: String, icon: ProcessIconToken) = ProcessIconCatalog.resolveLiveProcess
    ) -> [TopProcess] {
        guard maxCount > 0 else { return [] }
        let excludedNames = currentAppProcessNames
        var processes: [TopProcess] = []
        var checkedHeader = false

        for line in output.components(separatedBy: "\n") {
            let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }

            if !checkedHeader {
                checkedHeader = true
                if trimmed.lowercased().contains("cpu") || trimmed.contains("%") {
                    continue
                }
            }

            guard let parsed = parseRow(trimmed),
                  parsed.cpuPercent >= 0.1,
                  !excludedNames.contains(parsed.name.lowercased()) else {
                continue
            }

            let resolved = resolver(parsed.pid ?? 0, parsed.name)
            guard !excludedNames.contains(resolved.displayName.lowercased()) else {
                continue
            }

            processes.append(TopProcess(
                pid: parsed.pid,
                name: resolved.displayName,
                cpuPercent: parsed.cpuPercent,
                memPercent: parsed.memPercent,
                icon: resolved.icon
            ))

            if processes.count >= maxCount {
                break
            }
        }

        return processes
    }

    private static func parseRow(_ trimmedLine: String) -> ParsedRow? {
        let fourColumns = trimmedLine.split(
            maxSplits: 3,
            omittingEmptySubsequences: true,
            whereSeparator: \.isWhitespace
        )
        if fourColumns.count == 4,
           let pid = Int32(fourColumns[0]),
           let cpuPercent = Double(fourColumns[1]),
           let memPercent = Double(fourColumns[2]) {
            let name = stripLeadingPath(from: String(fourColumns[3]))
            guard !name.isEmpty else { return nil }
            return ParsedRow(pid: pid, cpuPercent: cpuPercent, memPercent: memPercent, name: name)
        }

        let threeColumns = trimmedLine.split(
            maxSplits: 2,
            omittingEmptySubsequences: true,
            whereSeparator: \.isWhitespace
        )
        if threeColumns.count == 3,
           Int32(threeColumns[0]) == nil,
           let cpuPercent = Double(threeColumns[0]),
           let memPercent = Double(threeColumns[1]) {
            let name = stripLeadingPath(from: String(threeColumns[2]))
            guard !name.isEmpty else { return nil }
            return ParsedRow(pid: nil, cpuPercent: cpuPercent, memPercent: memPercent, name: name)
        }

        return nil
    }

    private static func stripLeadingPath(from command: String) -> String {
        let trimmed = command.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let lastSlash = trimmed.lastIndex(of: "/") else { return trimmed }
        return String(trimmed[trimmed.index(after: lastSlash)...])
    }
}
