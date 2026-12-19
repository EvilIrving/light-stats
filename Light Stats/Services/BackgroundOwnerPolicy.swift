//
//  BackgroundOwnerPolicy.swift
//  Light Stats
//
//  Pure rules for naming the application or launchd service behind a background process,
//  plus parent/responsibility owner inheritance within the background bucket.
//

import Foundation

/// Finds the installed application (or launchd service) behind a process that no running application claims.
///
/// A background process carries two usable identifiers: the bundle it lives in, and the label of
/// the launchd job that starts it. Neither names an application on its own — the job label adds a
/// role (`…mac.helper`, `…chargelimiter.daemon`) — so the identifier is offered to the resolver
/// first as-is, then with each trailing role removed.
///
/// The process's own bundle is the stronger evidence: a helper living inside
/// `/Applications/UURemote.app` declares `com.netease.uuremote` itself, while a privileged helper
/// installed outside every bundle has only its job label to go on.
nonisolated enum BackgroundOwnerPolicy {

    /// An installed application or launchd service behind background processes.
    struct Owner: Sendable, Equatable {
        let key: String
        let name: String
        var bundlePath: String?

        init(key: String, name: String, bundlePath: String? = nil) {
            self.key = key
            self.name = name
            self.bundlePath = bundlePath
        }
    }

    /// Trailing label components that name a job's role rather than a product.
    private static let jobSuffixes: Set<String> = [
        "helper", "daemon", "agent", "service", "xpcservice", "xpc",
        "network-extension", "systemextension", "appex", "plugin", "wake"
    ]

    private static let genericLabelComponents: Set<String> = [
        "com", "org", "io", "net", "app", "mac", "macos", "osx", "client", "mobileclient"
    ]

    /// Identifiers to ask about, strongest evidence first, without repeats.
    static func candidateIdentifiers(for process: TopProcessInfo, launchdLabel: String?) -> [String] {
        var identifiers: [String] = []
        if let bundleId = process.bundleInfo.bundleId, !bundleId.isEmpty {
            identifiers.append(bundleId)
        }
        if let launchdLabel, !launchdLabel.isEmpty {
            identifiers.append(launchdLabel)
        }
        var seen = Set<String>()
        return identifiers.flatMap(strippingJobSuffixes).filter { seen.insert($0).inserted }
    }

    /// An identifier followed by each variant with one more trailing job role removed.
    static func strippingJobSuffixes(_ identifier: String) -> [String] {
        var parts = identifier.split(separator: ".").map(String.init)
        var variants: [String] = []
        while parts.count > 1 {
            variants.append(parts.joined(separator: "."))
            guard let last = parts.last, jobSuffixes.contains(last.lowercased()) else { break }
            parts.removeLast()
        }
        return variants
    }

    /// The installed application to show the process under, or `nil` when nothing installed owns it.
    static func owner(
        for process: TopProcessInfo,
        launchdLabel: String?,
        resolve: (String) -> Owner?
    ) -> Owner? {
        for identifier in candidateIdentifiers(for: process, launchdLabel: launchdLabel) {
            guard let owner = resolve(identifier) else { continue }
            return owner
        }
        return nil
    }

    /// Fallback owner for a non-bundled daemon/agent matched to an installed launchd plist
    /// when no `.app` bundle resolves its label (e.g. `com.tmex.tmex` -> `tmex`).
    static func launchdServiceOwner(forLabel launchdLabel: String?) -> Owner? {
        guard let launchdLabel, !launchdLabel.isEmpty else { return nil }
        let stripped = strippingJobSuffixes(launchdLabel).last ?? launchdLabel
        let parts = stripped.split(separator: ".").map(String.init)
        guard parts.count >= 2, let rawName = parts.last else { return nil }
        guard !genericLabelComponents.contains(rawName.lowercased()) else { return nil }
        return Owner(key: "launchd:\(stripped)", name: rawName)
    }

    /// Resolves background owners with two passes:
    /// 1) Direct attribution for each background process.
    /// 2) Unowned background processes inherit the owner of their responsible process or parent chain.
    static func resolveOwners(
        for processes: [TopProcessInfo],
        parentByPid: [pid_t: pid_t],
        directOwner: (TopProcessInfo) -> Owner?
    ) -> [pid_t: Owner] {
        var owners: [pid_t: Owner] = [:]
        for process in processes {
            if let direct = directOwner(process) {
                owners[process.pid] = direct
            }
        }

        for process in processes where owners[process.pid] == nil {
            if process.responsiblePid > 0, let responsibleOwner = owners[process.responsiblePid] {
                owners[process.pid] = responsibleOwner
                continue
            }
            var currentPid = process.parentPid
            var visited = Set<pid_t>([process.pid])
            var depth = 0
            while currentPid > 1 && depth < 32 {
                if let ancestorOwner = owners[currentPid] {
                    owners[process.pid] = ancestorOwner
                    break
                }
                guard visited.insert(currentPid).inserted else { break }
                guard let nextParent = parentByPid[currentPid] else { break }
                currentPid = nextParent
                depth += 1
            }
        }

        // Pass 3: Detached tmux servers (ppid == 1) inherit the owner of any owned background
        // client targeting the same tmux session (`-s` / `-t`).
        var ownerByTmuxSession: [String: Owner] = [:]
        for process in processes {
            guard let owner = owners[process.pid],
                  let session = tmuxSessionName(for: process) else { continue }
            ownerByTmuxSession[session.lowercased()] = owner
        }
        if !ownerByTmuxSession.isEmpty {
            for process in processes where owners[process.pid] == nil {
                if let session = tmuxSessionName(for: process),
                   let owner = ownerByTmuxSession[session.lowercased()] {
                    owners[process.pid] = owner
                }
            }
        }

        return owners
    }

    private static func tmuxSessionName(for process: TopProcessInfo) -> String? {
        let exec = ChildProcessDisplayPolicy.executableName(forCommand: process.command)
        guard exec.lowercased() == "tmux" else { return nil }
        return ProcessArgumentReader.displayHint(executableName: exec, arguments: process.arguments)
    }
}
