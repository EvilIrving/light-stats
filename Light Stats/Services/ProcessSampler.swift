import Foundation
import Darwin

/// Serial native footprint sampling. No polling when the cleanup panel is hidden;
/// closely spaced requests reuse the same identity-checked snapshot.
actor ProcessSampler {
    private struct StaticProcessMetadata: Sendable {
        let name: String
        let command: String
        let bundleInfo: ProcessBundleInfo
        let arguments: [String]
    }

    static let shared = ProcessSampler()
    private var latest: [TopProcessInfo] = []
    private var sampledAt: TimeInterval?
    private var metadataByIdentity: [ProcessIdentity: StaticProcessMetadata] = [:]

    func clearCache() {
        latest.removeAll(keepingCapacity: false)
        metadataByIdentity.removeAll(keepingCapacity: false)
        sampledAt = nil
    }

    func sample(forceRefresh: Bool = false) -> [TopProcessInfo] {
        let now = ProcessInfo.processInfo.systemUptime
        if !forceRefresh, let sampledAt, now - sampledAt < 0.5 { return latest }
        guard let pids = Self.processIDs() else {
            DiagnosticLogService.record(category: "processMemory", action: "enumerationFailed", fields: [
                "reasonCode": "processListUnavailable", "source": "proc_listallpids"
            ])
            return latest
        }
        var bundles: [String: ProcessBundleInfo] = [:]
        var nextMetadata: [ProcessIdentity: StaticProcessMetadata] = [:]
        nextMetadata.reserveCapacity(pids.count)
        let rows = pids.compactMap {
            Self.read(
                $0,
                bundles: &bundles,
                cachedMetadata: metadataByIdentity,
                nextMetadata: &nextMetadata
            )
        }
        metadataByIdentity = nextMetadata
        latest = rows
        sampledAt = now
        DiagnosticLogService.recordSample(category: "processMemory", action: "nativeSample", fields: [
            "enumeratedCount": .privateValue(.integer(Int64(pids.count))),
            "sampledCount": .privateValue(.integer(Int64(rows.count))),
            "unavailableFootprintCount": .privateValue(.integer(Int64(rows.filter { $0.memoryBytes == nil }.count))),
            "durationMilliseconds": .privateValue(.double((ProcessInfo.processInfo.systemUptime - now) * 1_000))
        ])
        return rows
    }

    private static func processIDs() -> [pid_t]? {
        // proc_listallpids returns a PID count, while its buffer size is in bytes.
        var capacity = max(Int(proc_listallpids(nil, 0)) + 128, 256)
        for _ in 0..<4 {
            var pids = [pid_t](repeating: 0, count: capacity)
            let count = pids.withUnsafeMutableBytes { buffer in
                proc_listallpids(buffer.baseAddress, Int32(buffer.count))
            }
            guard count > 0 else { return nil }
            if count < capacity { return Array(Set(pids.prefix(Int(count)).filter { $0 > 0 })).sorted() }
            capacity *= 2
        }
        return nil
    }

    private static func read(
        _ pid: pid_t,
        bundles: inout [String: ProcessBundleInfo],
        cachedMetadata: [ProcessIdentity: StaticProcessMetadata],
        nextMetadata: inout [ProcessIdentity: StaticProcessMetadata]
    ) -> TopProcessInfo? {
        guard let bsd = ProcessIdentityReader.bsdInfo(for: pid) else { return nil }
        guard bsd.pbi_status != UInt32(SZOMB) else { return nil }
        let identity = ProcessIdentityReader.identity(pid: pid, info: bsd)
        var usage = rusage_info_v4()
        let result = withUnsafeMutablePointer(to: &usage) {
            proc_pid_rusage(pid, RUSAGE_INFO_V4, UnsafeMutableRawPointer($0).assumingMemoryBound(to: rusage_info_t?.self))
        }
        let failure = result == 0 ? nil : errno
        let responsible = responsibility_get_pid_responsible_for_pid(pid)
        var info = bsd
        let name = withUnsafePointer(to: &info.pbi_name) {
            $0.withMemoryRebound(to: CChar.self, capacity: Int(MAXCOMLEN * 2)) { String(cString: $0) }
        }
        let metadata: StaticProcessMetadata
        if let existing = cachedMetadata[identity], existing.name == name {
            metadata = existing
        } else {
            metadata = resolveStaticMetadata(pid: pid, name: name, bundles: &bundles)
        }
        guard ProcessIdentityReader.read(pid) == identity else { return nil }
        nextMetadata[identity] = metadata
        if let failure {
            DiagnosticLogService.recordProbe(
                component: "processMemory", operation: "footprint", identity: "footprint.\(failure)",
                status: .unavailable, reasonCode: failure == EPERM ? "permissionDenied" : "rusageFailed",
                source: "proc_pid_rusage", fields: ["errno": .publicValue(String(failure))]
            )
        }
        return TopProcessInfo(
            pid: pid, parentPid: pid_t(bsd.pbi_ppid), command: metadata.command,
            memoryBytes: result == 0 ? usage.ri_phys_footprint : nil,
            identity: identity, bundleInfo: metadata.bundleInfo, responsiblePid: responsible,
            arguments: metadata.arguments
        )
    }

    private static func resolveStaticMetadata(
        pid: pid_t,
        name: String,
        bundles: inout [String: ProcessBundleInfo]
    ) -> StaticProcessMetadata {
        var pathBuffer = [CChar](repeating: 0, count: Int(MAXPATHLEN))
        let pathLength = proc_pidpath(pid, &pathBuffer, UInt32(pathBuffer.count))
        let path = pathLength > 0 ? String(cString: pathBuffer) : nil
        let bundle: ProcessBundleInfo
        if let path {
            if let cached = bundles[path] {
                bundle = cached
            } else {
                bundle = ProcessBundleResolver.resolve(path)
                bundles[path] = bundle
            }
        } else {
            bundle = ProcessBundleInfo(execPath: nil, bundlePath: nil, bundleId: nil)
        }
        let command = path ?? name
        let execName = ChildProcessDisplayPolicy.executableName(forCommand: command)
        let arguments: [String]
        if bundle.bundlePath == nil && ProcessArgumentReader.shouldReadArguments(forExecutableName: execName) {
            arguments = ProcessArgumentReader.arguments(for: pid)
        } else {
            arguments = []
        }
        return StaticProcessMetadata(
            name: name,
            command: command,
            bundleInfo: bundle,
            arguments: arguments
        )
    }
}
