//
//  ProcessArgumentReader.swift
//  Light Stats
//
//  Reads process argv (excluding envp) via sysctl(KERN_PROCARGS2) for interpreter processes
//  so Cleanup can attribute script-backed services and distinguish repeated runtime rows.
//

import Darwin
import Foundation

nonisolated enum ProcessArgumentReader {

    private static let interpreterExecutables: Set<String> = [
        "node", "bun", "deno",
        "python", "python3",
        "ruby", "perl", "php", "java",
        "bash", "zsh", "sh",
        "tmux", "uv", "tsx", "npx", "pnpm", "yarn"
    ]

    private static let genericScriptNames: Set<String> = [
        "index.js", "index.mjs", "index.cjs", "index.ts",
        "main.js", "main.mjs", "main.ts", "main.py",
        "cli.js", "cli.mjs", "cli.cjs", "cli.ts",
        "server.js", "server.mjs", "server.ts",
        "app.js", "app.py", "worker.js", "run.sh", "start.sh", "bin.js"
    ]

    private static let genericDirectoryNames: Set<String> = [
        "dist", "build", "bin", "lib", "src", "runtime", "out",
        "cjs", "esm", "libexec", "node_modules", "scripts", "current"
    ]

    private static let valueTakingOptions: Set<String> = [
        "-e", "--eval", "-p", "--print", "-r", "--require",
        "--import", "--loader", "--conditions", "--env-file",
        "-c", "-C", "--cwd", "-I", "-d", "-f", "-F", "-L", "-S"
    ]

    private static let maxBufferBytes = 64 * 1_024

    static func shouldReadArguments(forExecutableName name: String) -> Bool {
        let lower = name.lowercased()
        if interpreterExecutables.contains(lower) {
            return true
        }
        return lower.hasPrefix("python3.") || lower.hasPrefix("ruby")
    }

    /// Reads `argv[1...]` for `pid` without reading `envp`. Returns `[]` on EPERM or failure.
    static func arguments(for pid: pid_t, maxArguments: Int = 8) -> [String] {
        guard pid > 0, maxArguments > 0 else { return [] }
        var mib: [Int32] = [CTL_KERN, KERN_PROCARGS2, pid]
        var size = 0
        guard sysctl(&mib, u_int(mib.count), nil, &size, nil, 0) == 0,
              size > MemoryLayout<Int32>.size else {
            return []
        }

        let clampedSize = min(size, maxBufferBytes)
        var buffer = Data(count: clampedSize)
        var actualSize = clampedSize
        let status = buffer.withUnsafeMutableBytes { rawBuffer in
            sysctl(&mib, u_int(mib.count), rawBuffer.baseAddress, &actualSize, nil, 0)
        }
        guard status == 0, actualSize > MemoryLayout<Int32>.size else {
            return []
        }
        return parseProcArgs2(buffer.prefix(actualSize), maxArguments: maxArguments)
    }

    /// Pure parser for the XNU `KERN_PROCARGS2` byte layout:
    /// `[Int32 argc][exec_path\0][\0...][argv[0]\0]...[argv[argc-1]\0][envp...]`
    /// Returns `argv[1...]` (excluding `argv[0]` and never crossing into `envp`).
    static func parseProcArgs2(_ buffer: Data, maxArguments: Int = 8) -> [String] {
        let int32Size = MemoryLayout<Int32>.size
        guard buffer.count >= int32Size, maxArguments > 0 else { return [] }

        let argc: Int32 = buffer.withUnsafeBytes { raw in
            raw.loadUnaligned(as: Int32.self)
        }
        guard argc > 1 else { return [] }

        let bytes = [UInt8](buffer)
        var cursor = int32Size

        // Skip exec_path up to its terminating NUL.
        while cursor < bytes.count && bytes[cursor] != 0 {
            cursor += 1
        }
        // Skip NUL padding between exec_path and argv[0].
        while cursor < bytes.count && bytes[cursor] == 0 {
            cursor += 1
        }

        let totalToRead = min(Int(argc), maxArguments + 1)
        var parsed: [String] = []
        parsed.reserveCapacity(totalToRead)

        for _ in 0..<totalToRead {
            guard cursor < bytes.count else { break }
            let start = cursor
            while cursor < bytes.count && bytes[cursor] != 0 {
                cursor += 1
            }
            if cursor > start,
               let text = String(bytes: bytes[start..<cursor], encoding: .utf8) {
                parsed.append(text)
            } else {
                parsed.append("")
            }
            cursor += 1
        }

        guard parsed.count > 1 else { return [] }
        return Array(parsed.dropFirst()).filter { !$0.isEmpty }
    }

    /// Short human-readable qualifier for an interpreter/multiplexer process (e.g. `tmex/server.js`, `vite`, `tmex`).
    static func displayHint(executableName: String, arguments: [String]) -> String? {
        guard !arguments.isEmpty else { return nil }
        let lowerExec = executableName.lowercased()

        if lowerExec == "tmux" {
            return tmuxHint(arguments: arguments)
        }
        if lowerExec == "bash" || lowerExec == "zsh" || lowerExec == "sh" {
            return shellScriptHint(arguments: arguments)
        }

        var index = 0
        while index < arguments.count {
            let arg = arguments[index]
            if (lowerExec.hasPrefix("python")) && arg == "-m", index + 1 < arguments.count {
                return sanitizeHint(arguments[index + 1])
            }
            if valueTakingOptions.contains(arg) {
                index += 2
                continue
            }
            if arg.hasPrefix("-") {
                index += 1
                continue
            }
            return scriptHint(from: arg)
        }
        return nil
    }

    private static func tmuxHint(arguments: [String]) -> String? {
        for flag in ["-s", "-t"] {
            if let idx = arguments.firstIndex(of: flag), idx + 1 < arguments.count {
                return sanitizeHint(arguments[idx + 1])
            }
        }
        return nil
    }

    private static func shellScriptHint(arguments: [String]) -> String? {
        for arg in arguments {
            if arg == "-c" {
                return nil
            }
            if arg.hasPrefix("-") {
                continue
            }
            return scriptHint(from: arg)
        }
        return nil
    }

    private static func scriptHint(from rawArgument: String) -> String? {
        guard !rawArgument.isEmpty, !rawArgument.contains("\n") else { return nil }
        let components = rawArgument.split(separator: "/").map(String.init)
        guard let fileName = components.last, !fileName.isEmpty else { return nil }

        if genericScriptNames.contains(fileName.lowercased()), components.count >= 2 {
            for parent in components.dropLast().reversed() {
                let lowerParent = parent.lowercased()
                if genericDirectoryNames.contains(lowerParent) || parent.hasPrefix(".") {
                    continue
                }
                return sanitizeHint("\(parent)/\(fileName)")
            }
        }
        return sanitizeHint(fileName)
    }

    private static func sanitizeHint(_ raw: String) -> String? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.count <= 48 else { return nil }
        return trimmed
    }
}
