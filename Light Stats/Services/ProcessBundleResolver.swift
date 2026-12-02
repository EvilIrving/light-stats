import Foundation

nonisolated enum ProcessBundleResolver {
    private static let cacheLock = NSLock()
    private static var bundleIdCache: [String: String?] = [:]

    /// Outer `.app` bundle (embedded renderers/extensions count toward their host app),
    /// or `.systemextension` bundle when the executable lives outside any `.app`.
    static func rootBundlePath(in path: String) -> String? {
        if let range = path.range(of: ".app/") {
            return String(path[..<range.upperBound].dropLast())
        }
        if let range = path.range(of: ".systemextension/") {
            return String(path[..<range.upperBound].dropLast())
        }
        return nil
    }

    static func resolve(_ path: String) -> ProcessBundleInfo {
        guard let root = rootBundlePath(in: path) else {
            return ProcessBundleInfo(execPath: path, bundlePath: nil, bundleId: nil)
        }
        return ProcessBundleInfo(
            execPath: path,
            bundlePath: root,
            bundleId: cachedBundleIdentifier(at: root)
        )
    }

    private static func cachedBundleIdentifier(at bundlePath: String) -> String? {
        cacheLock.lock()
        if let cached = bundleIdCache[bundlePath] {
            cacheLock.unlock()
            return cached
        }
        cacheLock.unlock()

        let resolved = Bundle(path: bundlePath)?.bundleIdentifier

        cacheLock.lock()
        bundleIdCache[bundlePath] = .some(resolved)
        cacheLock.unlock()
        return resolved
    }
}
