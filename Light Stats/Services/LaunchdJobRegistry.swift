//
//  LaunchdJobRegistry.swift
//  Light Stats
//
//  Reads the launchd jobs installed on this Mac: program path, script argument, and
//  working directory -> job label.
//

import Foundation

/// The installed launchd jobs, as `program / script / working-directory -> label`.
///
/// A privileged helper keeps its executable outside every application bundle, so nothing about the
/// process itself names its product; the job label does. The label cannot be read from a running
/// root process, so the table is built by scanning the three install directories.
///
/// Shared interpreters (`/bin/bash`, `/usr/bin/python3`, …) are never indexed as program paths,
/// because one job would otherwise label every unrelated shell or script on the machine. Instead,
/// their script argument (`ProgramArguments[1]`) and specific `WorkingDirectory` are indexed so
/// interpreter-launched services can still be matched through `KERN_PROCARGS2` arguments.
///
/// The scan is gated on the directories' modification dates: it runs once, then only after
/// something installs or removes a job.
nonisolated final class LaunchdJobRegistry: @unchecked Sendable {

    struct Snapshot: Sendable {
        let labelsByProgramPath: [String: String]
        let labelsByScriptPath: [String: String]
        /// Keys are normalized directory paths ending with `"/"`, sorted longest-first for lookup.
        let workingDirectoryPrefixes: [(prefix: String, label: String)]

        static let empty = Snapshot(
            labelsByProgramPath: [:],
            labelsByScriptPath: [:],
            workingDirectoryPrefixes: []
        )

        func label(forProgramPath path: String, arguments: [String] = []) -> String? {
            if let direct = labelsByProgramPath[path] {
                return direct
            }
            let resolvedPath = (path as NSString).resolvingSymlinksInPath
            if resolvedPath != path, let resolvedHit = labelsByProgramPath[resolvedPath] {
                return resolvedHit
            }

            for arg in arguments where arg.hasPrefix("/") {
                if let scriptHit = labelsByScriptPath[arg] {
                    return scriptHit
                }
                let resolvedArg = (arg as NSString).resolvingSymlinksInPath
                if resolvedArg != arg, let resolvedScriptHit = labelsByScriptPath[resolvedArg] {
                    return resolvedScriptHit
                }
                if let dirHit = matchingWorkingDirectoryLabel(for: arg)
                    ?? matchingWorkingDirectoryLabel(for: resolvedArg) {
                    return dirHit
                }
            }

            if path.hasPrefix("/") {
                return matchingWorkingDirectoryLabel(for: path)
                    ?? (resolvedPath != path ? matchingWorkingDirectoryLabel(for: resolvedPath) : nil)
            }
            return nil
        }

        private func matchingWorkingDirectoryLabel(for candidatePath: String) -> String? {
            for entry in workingDirectoryPrefixes where candidatePath.hasPrefix(entry.prefix) {
                return entry.label
            }
            return nil
        }
    }

    static let shared = LaunchdJobRegistry()

    private static let defaultDirectories = [
        "/Library/LaunchDaemons",
        "/Library/LaunchAgents",
        NSHomeDirectory() + "/Library/LaunchAgents"
    ]

    /// Directories whose binaries many unrelated jobs can share.
    private static let sharedBinaryDirectories = [
        "/bin/", "/sbin/", "/usr/bin/", "/usr/sbin/", "/usr/local/bin/", "/opt/homebrew/bin/"
    ]

    /// Broad directories that many unrelated services can share as their working directory.
    private static let genericWorkingDirectories: Set<String> = {
        let home = NSHomeDirectory()
        return [
            "/", "/tmp", "/private/tmp", "/var", "/private/var", "/var/tmp", "/private/var/tmp",
            "/Users", "/Applications", "/Library", "/Library/Application Support",
            home, home + "/Library", home + "/Library/Application Support", home + "/Desktop",
            home + "/Documents", home + "/Downloads"
        ]
    }()

    private let directories: [String]
    private let lock = NSLock()
    private var cachedSnapshot = Snapshot.empty
    private var scannedStamps: [String: Date] = [:]

    init(directories: [String] = LaunchdJobRegistry.defaultDirectories) {
        self.directories = directories
    }

    /// The job label whose program/script/working directory matches `path` and `arguments`.
    func label(forProgramPath path: String, arguments: [String] = []) -> String? {
        snapshot().label(forProgramPath: path, arguments: arguments)
    }

    /// Returns a point-in-time copy of `program path -> label`, rescanning only when a
    /// watched directory's modification timestamp changed.
    func snapshotTable() -> [String: String] {
        snapshot().labelsByProgramPath
    }

    /// Returns a point-in-time snapshot of program, script, and working-directory job mappings.
    func snapshot() -> Snapshot {
        lock.lock()
        defer { lock.unlock() }
        if needsScan() {
            cachedSnapshot = Self.snapshot(in: directories)
            scannedStamps = currentStamps()
        }
        return cachedSnapshot
    }

    func clearCache() {
        lock.lock()
        cachedSnapshot = .empty
        scannedStamps.removeAll(keepingCapacity: false)
        lock.unlock()
    }

    private func needsScan() -> Bool {
        guard !scannedStamps.isEmpty else { return true }
        return currentStamps() != scannedStamps
    }

    private func currentStamps() -> [String: Date] {
        var stamps: [String: Date] = [:]
        for directory in directories {
            let attributes = try? FileManager.default.attributesOfItem(atPath: directory)
            if let modified = attributes?[.modificationDate] as? Date {
                stamps[directory] = modified
            }
        }
        return stamps
    }

    /// Reads every job plist in `directories` (`program path -> label`).
    static func labelTable(in directories: [String]) -> [String: String] {
        snapshot(in: directories).labelsByProgramPath
    }

    /// Reads every job plist in `directories`, including symlink targets, script arguments, and working directories.
    static func snapshot(in directories: [String]) -> Snapshot {
        var programTable: [String: String] = [:]
        var scriptTable: [String: String] = [:]
        var workingDirTable: [String: String] = [:]

        for directory in directories {
            guard let entries = try? FileManager.default.contentsOfDirectory(atPath: directory) else {
                continue
            }
            for entry in entries where entry.hasSuffix(".plist") {
                let path = directory + "/" + entry
                guard let data = FileManager.default.contents(atPath: path),
                      let plist = try? PropertyListSerialization.propertyList(
                          from: data,
                          format: nil
                      ) as? [String: Any],
                      let label = plist["Label"] as? String,
                      !label.isEmpty
                else { continue }

                if let program = programPath(in: plist) {
                    if !isSharedBinary(program) {
                        insertWithResolvedSymlink(program, label: label, into: &programTable)
                    } else if let scriptArg = scriptArgument(in: plist), !isSharedBinary(scriptArg) {
                        insertWithResolvedSymlink(scriptArg, label: label, into: &scriptTable)
                    }
                }

                if let workDir = plist["WorkingDirectory"] as? String,
                   isSpecificWorkingDirectory(workDir) {
                    insertWorkingDirectory(workDir, label: label, into: &workingDirTable)
                }
            }
        }

        let sortedPrefixes = workingDirTable
            .map { (prefix: $0.key, label: $0.value) }
            .sorted { lhs, rhs in
                if lhs.prefix.count == rhs.prefix.count {
                    return lhs.prefix < rhs.prefix
                }
                return lhs.prefix.count > rhs.prefix.count
            }

        return Snapshot(
            labelsByProgramPath: programTable,
            labelsByScriptPath: scriptTable,
            workingDirectoryPrefixes: sortedPrefixes
        )
    }

    private static func insertWithResolvedSymlink(
        _ path: String,
        label: String,
        into table: inout [String: String]
    ) {
        table[path] = label
        let resolved = (path as NSString).resolvingSymlinksInPath
        if resolved != path && !resolved.isEmpty && !isSharedBinary(resolved) {
            table[resolved] = label
        }
    }

    private static func insertWorkingDirectory(
        _ rawPath: String,
        label: String,
        into table: inout [String: String]
    ) {
        let normalized = normalizedDirectoryPrefix(rawPath)
        table[normalized] = label
        let resolved = (rawPath as NSString).resolvingSymlinksInPath
        if resolved != rawPath && isSpecificWorkingDirectory(resolved) {
            table[normalizedDirectoryPrefix(resolved)] = label
        }
    }

    private static func normalizedDirectoryPrefix(_ path: String) -> String {
        path.hasSuffix("/") ? path : path + "/"
    }

    private static func isSpecificWorkingDirectory(_ rawPath: String) -> Bool {
        let trimmed = rawPath.hasSuffix("/") && rawPath.count > 1
            ? String(rawPath.dropLast())
            : rawPath
        guard trimmed.hasPrefix("/"), !genericWorkingDirectories.contains(trimmed) else {
            return false
        }
        return trimmed.split(separator: "/").count >= 2
    }

    private static func isSharedBinary(_ path: String) -> Bool {
        sharedBinaryDirectories.contains { path.hasPrefix($0) }
    }

    private static func programPath(in plist: [String: Any]) -> String? {
        if let program = plist["Program"] as? String, !program.isEmpty {
            return program
        }
        guard let arguments = plist["ProgramArguments"] as? [String] else { return nil }
        return arguments.first
    }

    private static func scriptArgument(in plist: [String: Any]) -> String? {
        guard let arguments = plist["ProgramArguments"] as? [String], arguments.count > 1 else {
            return nil
        }
        for arg in arguments.dropFirst() where arg.hasPrefix("/") {
            return arg
        }
        return nil
    }
}
