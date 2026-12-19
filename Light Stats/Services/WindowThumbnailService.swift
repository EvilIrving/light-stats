//
//  WindowThumbnailService.swift
//  Light Stats
//

import AppKit
import CoreGraphics
import os
import OSLog
import ScreenCaptureKit

/// Captures and caches window thumbnails with a lock-guarded synchronous read mirror so the window
/// switcher renders cached previews on its very first frame without placeholder flicker.
actor WindowThumbnailService {

    private struct CacheKey: Hashable {
        var windowID: CGWindowID
        var width: Int
    }

    private struct CacheEntry {
        var image: CGImage
        var capturedAt: TimeInterval
    }

    private struct SyncSnapshot: @unchecked Sendable {
        var image: CGImage
        var width: Int
        var capturedAt: TimeInterval
    }

    private let logger = AppLogger(category: "WindowThumbnails", mirrorsToJournal: false)

    /// Bounded in-memory TTL. `cachedThumbnail` still serves the latest resident image during an
    /// active switcher session while a background refresh updates stale pixels without blanking.
    private let cacheLifetime: TimeInterval = 4
    private let shareableLifetime: TimeInterval = 2
    private let maximumCacheEntries = 48

    private var cache: [CacheKey: CacheEntry] = [:]
    private var shareableWindows: [CGWindowID: SCWindow] = [:]
    private var shareableRefreshedAt: TimeInterval = -.infinity
    private var isCaptureDenied = false
    private var inFlight: [CacheKey: Task<CGImage?, Never>] = [:]
    private var generation: UInt64 = 0
    private var shareableTask: Task<ShareableSnapshot?, Never>?

    nonisolated private let syncMirror = OSAllocatedUnfairLock<[CGWindowID: SyncSnapshot]>(initialState: [:])

    private struct ShareableSnapshot: @unchecked Sendable {
        var windows: [CGWindowID: SCWindow]
    }

    // MARK: - Synchronous First-Frame Mirror

    nonisolated static var isAuthorized: Bool {
        ScreenRecordingPermission.isGranted
    }

    /// Returns the newest resident thumbnail synchronously on `@MainActor` so opening the switcher
    /// never flashes an empty placeholder while actor tasks spin up.
    nonisolated func cachedThumbnail(for windowID: CGWindowID) -> CGImage? {
        syncMirror.withLock { $0[windowID]?.image }
    }

    /// Whether the resident thumbnail already satisfies `pixelWidth` within `cacheLifetime`.
    nonisolated func hasFreshThumbnail(for windowID: CGWindowID, pixelWidth: Int) -> Bool {
        let now = ProcessInfo.processInfo.systemUptime
        let ttl = cacheLifetime
        return syncMirror.withLock { snapshots in
            guard let entry = snapshots[windowID] else { return false }
            return entry.width >= pixelWidth && now - entry.capturedAt < ttl
        }
    }

    // MARK: - Lifecycle & Cache Hygiene

    func clearCache() {
        generation &+= 1
        for task in inFlight.values { task.cancel() }
        shareableTask?.cancel()
        shareableTask = nil
        cache.removeAll()
        shareableWindows.removeAll()
        shareableRefreshedAt = -.infinity
        inFlight.removeAll()
        syncMirror.withLock { $0.removeAll() }
    }

    func purgeExpired() {
        let now = ProcessInfo.processInfo.systemUptime
        let ttl = cacheLifetime
        cache = cache.filter { now - $0.value.capturedAt < ttl }
        if now - shareableRefreshedAt >= shareableLifetime { shareableWindows.removeAll() }
        syncMirror.withLock { snapshots in
            snapshots = snapshots.filter { now - $0.value.capturedAt < ttl }
        }
    }

    func notePermissionDenied() {
        isCaptureDenied = true
    }

    func notePermissionGranted() {
        isCaptureDenied = false
        shareableRefreshedAt = -.infinity
    }

    /// Captures or returns a cached thumbnail of `windowID` at `width` pixels.
    func thumbnail(
        for windowID: CGWindowID,
        width: CGFloat,
        title: String?,
        maxAge: TimeInterval? = nil
    ) async -> CGImage? {
        guard !isCaptureDenied, ScreenRecordingPermission.isGranted else {
            return nil
        }

        let targetWidth = Self.pixelWidth(for: width)
        let key = CacheKey(windowID: windowID, width: targetWidth)
        let now = ProcessInfo.processInfo.systemUptime
        let effectiveMaxAge = maxAge ?? cacheLifetime
        if let entry = cache.first(where: {
            $0.key.windowID == windowID && $0.key.width >= targetWidth && now - $0.value.capturedAt < effectiveMaxAge
        })?.value {
            return entry.image
        }
        if let task = inFlight.first(where: { $0.key.windowID == windowID && $0.key.width >= targetWidth })?.value {
            return await task.value
        }
        let token = generation
        let task = Task { [weak self] () -> CGImage? in
            guard let self, !Task.isCancelled else { return nil }
            if let window = await self.shareableWindow(for: windowID), !Task.isCancelled {
                return await self.capture(window: window, width: targetWidth)
            }
            guard !Task.isCancelled else { return nil }
            return await self.captureByWindowID(windowID, width: targetWidth)
        }
        inFlight[key] = task
        let image = await task.value
        guard generation == token else { return nil }
        inFlight[key] = nil
        guard let image, !Task.isCancelled else { return nil }
        let capturedAt = ProcessInfo.processInfo.systemUptime
        cache[key] = CacheEntry(image: image, capturedAt: capturedAt)
        publishSyncSnapshot(windowID: windowID, image: image, width: targetWidth, capturedAt: capturedAt)
        trimCache()
        return image
    }

    /// Concurrently pre-captures the leading windows so the grid opens with every visible tile warm.
    func prewarm(_ items: [WindowPreviewItem], width: CGFloat, freshenLeadingCount: Int = 0) async {
        guard !isCaptureDenied, ScreenRecordingPermission.isGranted else { return }
        let candidates = Array(items.prefix(12))
        guard !candidates.isEmpty else { return }
        if !isShareableFresh {
            await refreshShareableWindows()
        }
        guard !Task.isCancelled else { return }

        let batchSize = 4
        var start = 0
        while start < candidates.count, !Task.isCancelled {
            let end = min(start + batchSize, candidates.count)
            let slice = candidates[start..<end]
            let baseIndex = start
            await withTaskGroup(of: Void.self) { group in
                for (offset, item) in slice.enumerated() {
                    guard let windowID = item.windowID else { continue }
                    let maxAge: TimeInterval? = (baseIndex + offset) < freshenLeadingCount ? 1.2 : nil
                    group.addTask { [weak self] in
                        _ = await self?.thumbnail(for: windowID, width: width, title: item.title, maxAge: maxAge)
                    }
                }
            }
            start = end
        }
    }

    // MARK: - Enumeration

    private func shareableWindow(for windowID: CGWindowID) async -> SCWindow? {
        if isShareableFresh {
            return shareableWindows[windowID]
        }
        await refreshShareableWindows()
        return shareableWindows[windowID]
    }

    private var isShareableFresh: Bool {
        ProcessInfo.processInfo.systemUptime - shareableRefreshedAt < shareableLifetime
    }

    private func refreshShareableWindows() async {
        let token = generation
        let task: Task<ShareableSnapshot?, Never>
        if let pending = shareableTask {
            task = pending
        } else {
            task = Task { [weak self] in await self?.readShareableSnapshot() }
            shareableTask = task
        }
        let snapshot = await task.value
        guard generation == token, !Task.isCancelled else { return }
        shareableTask = nil
        if let snapshot {
            shareableWindows = snapshot.windows
            shareableRefreshedAt = ProcessInfo.processInfo.systemUptime
        }
    }

    private func readShareableSnapshot() async -> ShareableSnapshot? {
        do {
            let content = try await SCShareableContent.excludingDesktopWindows(
                false,
                onScreenWindowsOnly: false
            )
            guard !Task.isCancelled else { return nil }
            let ownPID = ProcessInfo.processInfo.processIdentifier
            var windows: [CGWindowID: SCWindow] = [:]
            for window in content.windows where window.owningApplication?.processID != ownPID {
                windows[window.windowID] = window
            }
            return ShareableSnapshot(windows: windows)
        } catch {
            let nsError = error as NSError
            logger.debug("Shareable content unavailable: \(nsError.domain)/\(nsError.code)")
            DiagnosticLogService.record(level: .error, category: "windowManagement", action: "thumbnailUnavailable", fields: [
                "reasonCode": "shareableContentFailed", "domain": nsError.domain, "code": String(nsError.code)
            ])
            if nsError.domain == SCStreamErrorDomain, nsError.code == SCStreamError.Code.userDeclined.rawValue {
                isCaptureDenied = true
            }
            return nil
        }
    }

    // MARK: - Capture

    private func capture(window: SCWindow, width: Int) async -> CGImage? {
        let started = ProcessInfo.processInfo.systemUptime
        let height = Self.pixelHeight(for: window.frame.size, width: width)
        let filter = SCContentFilter(desktopIndependentWindow: window)

        let configuration = SCStreamConfiguration()
        configuration.width = width
        configuration.height = height
        configuration.showsCursor = false
        configuration.scalesToFit = true
        configuration.captureResolution = .best
        configuration.ignoreShadowsSingleWindow = true
        configuration.ignoreGlobalClipSingleWindow = true

        do {
            let image = try await SCScreenshotManager.captureImage(
                contentFilter: filter,
                configuration: configuration
            )
            DiagnosticLogService.record(category: "windowManagement", action: "thumbnailCaptured", fields: [
                "width": String(image.width), "height": String(image.height),
                "durationMS": String(format: "%.1f", (ProcessInfo.processInfo.systemUptime - started) * 1000)
            ])
            return image
        } catch {
            let nsError = error as NSError
            logger.debug("Thumbnail capture failed for window \(window.windowID): \(nsError.code)")
            DiagnosticLogService.record(level: .error, category: "windowManagement", action: "thumbnailUnavailable", fields: [
                "reasonCode": "captureFailed", "domain": nsError.domain, "code": String(nsError.code)
            ])
            if nsError.domain == SCStreamErrorDomain, nsError.code == SCStreamError.Code.userDeclined.rawValue {
                isCaptureDenied = true
            }
            return nil
        }
    }

    private func captureByWindowID(_ windowID: CGWindowID, width: Int) -> CGImage? {
        let started = ProcessInfo.processInfo.systemUptime
        guard let fullSize = PrivateWindowServerAPI.shared.captureImage(windowID: windowID) else {
            DiagnosticLogService.record(level: .error, category: "windowManagement", action: "thumbnailUnavailable", fields: [
                "reasonCode": "windowServerCaptureUnavailable", "windowID": String(windowID)
            ])
            return nil
        }
        let height = Self.pixelHeight(
            for: CGSize(width: fullSize.width, height: fullSize.height), width: width
        )
        guard let image = Self.resized(fullSize, to: CGSize(width: width, height: height)) else { return nil }
        DiagnosticLogService.record(category: "windowManagement", action: "thumbnailCaptured", fields: [
            "source": "windowServer", "width": String(image.width), "height": String(image.height),
            "durationMS": String(format: "%.1f", (ProcessInfo.processInfo.systemUptime - started) * 1000)
        ])
        return image
    }

    static func resized(_ image: CGImage, to size: CGSize) -> CGImage? {
        let width = Int(size.width.rounded())
        let height = Int(size.height.rounded())
        guard width > 0, height > 0 else { return nil }
        guard let context = CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue
        ) else { return nil }
        context.interpolationQuality = .high
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        return context.makeImage()
    }

    // MARK: - Sizing

    /// Pixel width for a requested pixel target, clamped to keep memory bounded even on Retina tiles.
    static func pixelWidth(for width: CGFloat) -> Int {
        Int(min(max(width, 120), 960))
    }

    static func pixelHeight(for size: CGSize, width: Int) -> Int {
        guard size.width > 1, size.height > 1 else { return Int(Double(width) * 0.60) }
        let ratio = size.height / size.width
        return min(max(Int((Double(width) * ratio).rounded()), 80), 1_200)
    }

    private func publishSyncSnapshot(windowID: CGWindowID, image: CGImage, width: Int, capturedAt: TimeInterval) {
        syncMirror.withLock { snapshots in
            if let existing = snapshots[windowID], existing.width > width, capturedAt - existing.capturedAt < 1.0 {
                return
            }
            snapshots[windowID] = SyncSnapshot(image: image, width: width, capturedAt: capturedAt)
        }
    }

    private func trimCache() {
        guard cache.count > maximumCacheEntries else { return }
        let sorted = cache.sorted { $0.value.capturedAt < $1.value.capturedAt }
        for entry in sorted.prefix(cache.count - maximumCacheEntries) {
            cache[entry.key] = nil
        }
        let activeIDs = Set(cache.keys.map(\.windowID))
        syncMirror.withLock { snapshots in
            snapshots = snapshots.filter { activeIDs.contains($0.key) }
        }
    }
}
