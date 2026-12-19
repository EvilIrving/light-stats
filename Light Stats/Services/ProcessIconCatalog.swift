import Darwin
import Foundation

nonisolated enum ProcessIconCatalog {
    private static let fallbackToken: ProcessIconToken = .systemSymbol(name: "gearshape")

    private static let platformSuffixes: [String] = [
        "-aarch64-apple-darwin",
        "-x86_64-apple-darwin",
        "-apple-darwin",
        "-darwin-arm64",
        "-darwin-x64",
        "-macos-aarch64",
        "-macos-arm64"
    ]

    private static let brandTable: [String: ProcessIconToken] = [
        "claude": .assetLogo(name: "claudeLogo"),
        "codex": .assetLogo(name: "codexLogo"),
        "grok": .assetLogo(name: "grokLogo"),
        "gork": .assetLogo(name: "grokLogo"),
        "antigravity": .assetLogo(name: "antigravityLogo"),
        "cursor": .assetLogo(name: "cursorLogo"),
        "cursor-agent": .assetLogo(name: "cursorLogo"),
        "warp": .assetLogo(name: "warpLogo"),
        "opencode": .assetLogo(name: "opencodegoLogo"),
        "trae": .assetLogo(name: "traeLogo"),
        "qoder": .assetLogo(name: "qoderLogo"),

        "swift": .systemSymbol(name: "swift"),
        "swiftc": .systemSymbol(name: "swift"),
        "swift-frontend": .systemSymbol(name: "swift"),
        "swift-driver": .systemSymbol(name: "swift"),
        "sourcekit-lsp": .systemSymbol(name: "swift"),
        "xcodebuild": .systemSymbol(name: "swift"),

        "node": .monogram(text: "JS", palette: .node),
        "nodejs": .monogram(text: "JS", palette: .node),
        "npm": .monogram(text: "JS", palette: .node),
        "npx": .monogram(text: "JS", palette: .node),
        "pnpm": .monogram(text: "JS", palette: .node),
        "yarn": .monogram(text: "JS", palette: .node),
        "tsx": .monogram(text: "JS", palette: .node),
        "tsserver": .monogram(text: "JS", palette: .node),

        "bun": .monogram(text: "BN", palette: .bun),
        "deno": .monogram(text: "DN", palette: .deno),

        "python": .monogram(text: "PY", palette: .python),
        "python3": .monogram(text: "PY", palette: .python),
        "uv": .monogram(text: "PY", palette: .python),
        "uvx": .monogram(text: "PY", palette: .python),
        "pip": .monogram(text: "PY", palette: .python),
        "pytest": .monogram(text: "PY", palette: .python),
        "uvicorn": .monogram(text: "PY", palette: .python),
        "gunicorn": .monogram(text: "PY", palette: .python),

        "go": .monogram(text: "GO", palette: .golang),
        "gopls": .monogram(text: "GO", palette: .golang),
        "dlv": .monogram(text: "GO", palette: .golang),

        "rustc": .monogram(text: "RS", palette: .rust),
        "cargo": .monogram(text: "RS", palette: .rust),
        "rust-analyzer": .monogram(text: "RS", palette: .rust),
        "rustup": .monogram(text: "RS", palette: .rust),

        "git": .monogram(text: "GT", palette: .git),
        "git-remote-https": .monogram(text: "GT", palette: .git),
        "gh": .monogram(text: "GT", palette: .git),

        "docker": .monogram(text: "DK", palette: .docker),
        "com.docker.backend": .monogram(text: "DK", palette: .docker),
        "containerd": .monogram(text: "DK", palette: .docker),
        "orbstack": .monogram(text: "DK", palette: .docker),

        "java": .monogram(text: "JV", palette: .java),
        "javac": .monogram(text: "JV", palette: .java),
        "kotlin": .monogram(text: "JV", palette: .java),
        "gradle": .monogram(text: "JV", palette: .java),

        "ruby": .monogram(text: "RB", palette: .ruby),
        "bundle": .monogram(text: "RB", palette: .ruby),

        "zsh": .systemSymbol(name: "terminal"),
        "bash": .systemSymbol(name: "terminal"),
        "fish": .systemSymbol(name: "terminal"),
        "sh": .systemSymbol(name: "terminal"),
        "tmux": .systemSymbol(name: "terminal"),
        "ssh": .systemSymbol(name: "terminal"),
        "sshd": .systemSymbol(name: "terminal"),
        "scp": .systemSymbol(name: "terminal"),
        "sftp": .systemSymbol(name: "terminal"),

        "mihomo": .systemSymbol(name: "network"),
        "clash": .systemSymbol(name: "network"),
        "sing-box": .systemSymbol(name: "network"),
        "xray": .systemSymbol(name: "network"),
        "v2ray": .systemSymbol(name: "network"),
        "tailscaled": .systemSymbol(name: "network"),

        "windowserver": .systemSymbol(name: "macwindow"),
        "kernel_task": .systemSymbol(name: "cpu"),

        "mds": .systemSymbol(name: "magnifyingglass"),
        "mds_stores": .systemSymbol(name: "magnifyingglass"),
        "mdworker": .systemSymbol(name: "magnifyingglass"),
        "mdworker_shared": .systemSymbol(name: "magnifyingglass"),
        "corespotlightd": .systemSymbol(name: "magnifyingglass"),

        "coreaudiod": .systemSymbol(name: "speaker.wave.2")
    ]

    static func token(
        executableName: String,
        ownBundlePath: String? = nil,
        responsibleBundlePath: String? = nil
    ) -> ProcessIconToken {
        if let own = normalizedBundlePath(ownBundlePath) ?? normalizedBundlePath(executableName) {
            return .appBundle(path: own)
        }
        if let brand = lookupBrandToken(for: executableName) {
            return brand
        }
        if let responsible = normalizedBundlePath(responsibleBundlePath) {
            return .appBundle(path: responsible)
        }
        return fallbackToken
    }

    static func resolveLiveProcess(
        pid: pid_t,
        fallbackName: String
    ) -> (displayName: String, icon: ProcessIconToken) {
        let trimmedFallback = fallbackName.trimmingCharacters(in: .whitespacesAndNewlines)
        let path = executablePath(for: pid)
        let ownBundleInfo = path.map(ProcessBundleResolver.resolve)
        let ownBundlePath = normalizedBundlePath(ownBundleInfo?.bundlePath)

        let displayName: String
        if let path {
            let execName = ChildProcessDisplayPolicy.executableName(forCommand: path)
            if trimmedFallback.isEmpty {
                displayName = execName
            } else if execName.count > trimmedFallback.count,
                      execName.lowercased().hasPrefix(trimmedFallback.lowercased()) {
                displayName = execName
            } else {
                displayName = trimmedFallback
            }
        } else {
            displayName = trimmedFallback
        }

        if let ownBundlePath {
            return (displayName, .appBundle(path: ownBundlePath))
        }

        if let path {
            let execName = ChildProcessDisplayPolicy.executableName(forCommand: path)
            if let brand = lookupBrandToken(for: execName) ?? lookupBrandToken(for: displayName) {
                return (displayName, brand)
            }
        } else if let brand = lookupBrandToken(for: displayName) {
            return (displayName, brand)
        }

        let responsibleBundlePath = ownBundleInfo?.bundlePath == nil
            ? resolveResponsibleBundlePath(for: pid)
            : nil
        let icon = token(
            executableName: displayName,
            ownBundlePath: nil,
            responsibleBundlePath: responsibleBundlePath
        )
        return (displayName, icon)
    }

    private static func executablePath(for pid: pid_t) -> String? {
        guard pid > 0 else { return nil }
        var buffer = [CChar](repeating: 0, count: Int(MAXPATHLEN))
        let length = proc_pidpath(pid, &buffer, UInt32(buffer.count))
        guard length > 0 else { return nil }
        return String(cString: buffer)
    }

    private static func resolveResponsibleBundlePath(for pid: pid_t) -> String? {
        guard pid > 0 else { return nil }
        let responsiblePid = responsibility_get_pid_responsible_for_pid(pid)
        guard responsiblePid > 0,
              responsiblePid != pid,
              let responsiblePath = executablePath(for: responsiblePid) else {
            return nil
        }
        return normalizedBundlePath(ProcessBundleResolver.resolve(responsiblePath).bundlePath)
    }

    private static func normalizedBundlePath(_ rawPath: String?) -> String? {
        guard let rawPath else { return nil }
        var trimmed = rawPath.trimmingCharacters(in: .whitespacesAndNewlines)
        while trimmed.count > 1 && trimmed.hasSuffix("/") {
            trimmed.removeLast()
        }
        guard trimmed.hasPrefix("/") else { return nil }
        if let range = trimmed.range(of: ".app/", options: .caseInsensitive) {
            return String(trimmed[..<range.upperBound].dropLast())
        }
        if trimmed.lowercased().hasSuffix(".app") {
            return trimmed
        }
        return nil
    }

    private static func lookupBrandToken(for executableName: String) -> ProcessIconToken? {
        var base = ChildProcessDisplayPolicy.executableName(forCommand: executableName)
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
        guard !base.isEmpty else { return nil }
        if let exact = brandTable[base] {
            return exact
        }
        for suffix in platformSuffixes where base.hasSuffix(suffix) {
            base.removeLast(suffix.count)
            if let matched = brandTable[base] {
                return matched
            }
            break
        }
        guard let last = base.last, last.isASCII && last.isNumber else {
            return nil
        }
        var stripped = base
        while let char = stripped.last, (char.isASCII && char.isNumber) || char == "." {
            stripped.removeLast()
        }
        if stripped.last == "-" || stripped.last == "@" {
            stripped.removeLast()
        }
        guard !stripped.isEmpty else { return nil }
        return brandTable[stripped]
    }
}
