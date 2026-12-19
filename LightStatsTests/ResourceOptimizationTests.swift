//
//  ResourceOptimizationTests.swift
//  LightStatsTests
//
//  Regression coverage for standalone bitmap detachment, click-vs-drag AX
//  gating, demand-driven background sampling, SMC metadata caching, and
//  non-mutating diagnostic sample peeks.
//

import AppKit
import CoreGraphics
import XCTest
@testable import Light_Stats

final class ResourceOptimizationTests: XCTestCase {

    // MARK: - Standalone bitmap & sprite sheet detachment

    func testCroppedCopyDetachesFromParentAtlasBufferAndPreservesPixels() throws {
        let atlasWidth = 768
        let atlasHeight = 1_024
        var parentBytes = [UInt8](repeating: 0, count: atlasWidth * atlasHeight * 4)
        // Paint a distinct RGBA signature inside the crop box (x: 16..<112, y: 0..<128).
        let targetX = 40
        let targetY = 25
        let parentOffset = (targetY * atlasWidth + targetX) * 4
        parentBytes[parentOffset] = 200
        parentBytes[parentOffset + 1] = 120
        parentBytes[parentOffset + 2] = 60
        parentBytes[parentOffset + 3] = 255

        let colorSpace = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        let parentImage: CGImage = try parentBytes.withUnsafeMutableBytes { rawBuffer in
            let context = try XCTUnwrap(
                CGContext(
                    data: rawBuffer.baseAddress,
                    width: atlasWidth,
                    height: atlasHeight,
                    bitsPerComponent: 8,
                    bytesPerRow: atlasWidth * 4,
                    space: colorSpace,
                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
                )
            )
            return try XCTUnwrap(context.makeImage())
        }

        let cropRect = CGRect(x: 16, y: 0, width: 96, height: 128)
        let detached = try XCTUnwrap(StandaloneBitmap.croppedCopy(of: parentImage, to: cropRect))

        XCTAssertEqual(detached.width, 96)
        XCTAssertEqual(detached.height, 128)
        XCTAssertEqual(
            detached.bytesPerRow,
            96 * 4,
            "Cropped bitmap must own a tight 96px stride rather than retaining the 768px atlas stride"
        )
        let backingData = try XCTUnwrap(detached.dataProvider?.data as Data?)
        XCTAssertEqual(
            backingData.count,
            96 * 128 * 4,
            "Cropped bitmap provider must hold 48 KB rather than the 3 MB parent atlas"
        )

        var readback = [UInt8](repeating: 0, count: 96 * 128 * 4)
        readback.withUnsafeMutableBytes { rawBuffer in
            guard let context = CGContext(
                data: rawBuffer.baseAddress,
                width: 96,
                height: 128,
                bitsPerComponent: 8,
                bytesPerRow: 96 * 4,
                space: colorSpace,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            ) else { return }
            context.draw(detached, in: CGRect(x: 0, y: 0, width: 96, height: 128))
        }
        let croppedOffset = (targetY * 96 + (targetX - 16)) * 4
        XCTAssertEqual(readback[croppedOffset], 200)
        XCTAssertEqual(readback[croppedOffset + 1], 120)
        XCTAssertEqual(readback[croppedOffset + 2], 60)
        XCTAssertEqual(readback[croppedOffset + 3], 255)
    }

    func testPresentationCursorPreviewDoesNotRetainFullAtlasStride() throws {
        defer { PresentationCursorAtlas.clearPreviewCache() }
        let preview = try XCTUnwrap(PresentationCursorAtlas.previewImage(for: .obsidian))
        var proposedRect = NSRect(origin: .zero, size: preview.size)
        let cgImage = try XCTUnwrap(preview.cgImage(forProposedRect: &proposedRect, context: nil, hints: nil))
        XCTAssertEqual(cgImage.width, 96)
        XCTAssertEqual(cgImage.height, 128)
        XCTAssertLessThanOrEqual(
            cgImage.bytesPerRow,
            512,
            "Preview still must not retain the 768x1024 (3072 B/row) sprite atlas"
        )
    }

    @MainActor
    func testRunnerThumbnailDoesNotRetainMultiFrameSpriteStrip() throws {
        let catalog = StatusBarRunnerCatalog(bundle: Bundle(for: AppDelegate.self))
        defer { catalog.clearThumbnailCache() }
        let multiFrame = try XCTUnwrap(catalog.runners.first { $0.frameCount >= 4 })
        let thumbnail = try XCTUnwrap(catalog.thumbnailImage(for: multiFrame))
        var proposedRect = NSRect(origin: .zero, size: thumbnail.size)
        let cgImage = try XCTUnwrap(thumbnail.cgImage(forProposedRect: &proposedRect, context: nil, hints: nil))
        XCTAssertEqual(cgImage.width, multiFrame.framePixelWidth)
        XCTAssertEqual(cgImage.height, multiFrame.framePixelHeight)
        XCTAssertEqual(
            cgImage.bytesPerRow,
            multiFrame.framePixelWidth * 4,
            "Runner thumbnail must hold frame 0 alone instead of the full multi-frame strip"
        )
    }

    func testRasterizeDownsamplesMultiRepIconAndSVGLoaderPurgesVectorDOM() throws {
        let largeImage = NSImage(size: NSSize(width: 512, height: 512))
        let largeRep = try XCTUnwrap(
            NSBitmapImageRep(
                bitmapDataPlanes: nil,
                pixelsWide: 512,
                pixelsHigh: 512,
                bitsPerSample: 8,
                samplesPerPixel: 4,
                hasAlpha: true,
                isPlanar: false,
                colorSpaceName: .calibratedRGB,
                bytesPerRow: 512 * 4,
                bitsPerPixel: 32
            )
        )
        largeImage.addRepresentation(largeRep)

        let compact = try XCTUnwrap(
            StandaloneBitmap.rasterize(largeImage, pointSize: NSSize(width: 22, height: 22), scale: 2)
        )
        XCTAssertEqual(compact.representations.count, 1)
        let compactRep = try XCTUnwrap(compact.representations.first as? NSBitmapImageRep)
        XCTAssertEqual(compactRep.pixelsWide, 44)
        XCTAssertEqual(compactRep.pixelsHigh, 44)

        defer { SVGIconLoader.shared.purge() }
        let svgBitmap = try XCTUnwrap(SVGIconLoader.shared.image(named: AppSVGIcon.cpu.rawValue))
        XCTAssertTrue(svgBitmap.isTemplate)
        XCTAssertEqual(svgBitmap.representations.count, 1)
        let svgRep = try XCTUnwrap(svgBitmap.representations.first as? NSBitmapImageRep)
        XCTAssertEqual(svgRep.pixelsWide, 48)
        XCTAssertEqual(svgRep.pixelsHigh, 48)
    }

    // MARK: - Click vs drag Accessibility gating

    func testOrdinaryClicksBelowFourPointsNeverTriggerAccessibilityResolve() {
        let down = CGPoint(x: 300, y: 200)
        XCTAssertNil(
            WindowDragResolvePolicy.resolvePoint(
                downPoint: down,
                currentPoint: down,
                hasResolvedWindow: false,
                resolveInFlight: false,
                resolveAttempts: 0,
                lastResolveAt: 0,
                now: 10.0
            ),
            "Plain mouse-down without movement must not dispatch an AX hit test"
        )
        XCTAssertNil(
            WindowDragResolvePolicy.resolvePoint(
                downPoint: down,
                currentPoint: CGPoint(x: 302.5, y: 202.5),
                hasResolvedWindow: false,
                resolveInFlight: false,
                resolveAttempts: 0,
                lastResolveAt: 0,
                now: 10.02
            ),
            "Sub-4pt click jitter (3.54pt) must not dispatch an AX hit test"
        )
    }

    func testFirstDragPastThresholdResolvesAtInitialDownPointAndRetriesFollowPointer() {
        let down = CGPoint(x: 300, y: 200)
        let firstDrag = CGPoint(x: 305, y: 200)
        XCTAssertEqual(
            WindowDragResolvePolicy.resolvePoint(
                downPoint: down,
                currentPoint: firstDrag,
                hasResolvedWindow: false,
                resolveInFlight: false,
                resolveAttempts: 0,
                lastResolveAt: 0,
                now: 10.01
            ),
            down,
            "Attempt 0 must hit-test at the initial grab point immediately without retry delay"
        )

        let laterDrag = CGPoint(x: 340, y: 215)
        XCTAssertNil(
            WindowDragResolvePolicy.resolvePoint(
                downPoint: down,
                currentPoint: laterDrag,
                hasResolvedWindow: false,
                resolveInFlight: false,
                resolveAttempts: 1,
                lastResolveAt: 10.01,
                now: 10.05
            ),
            "Retry must respect the 80 ms backoff interval"
        )
        XCTAssertEqual(
            WindowDragResolvePolicy.resolvePoint(
                downPoint: down,
                currentPoint: laterDrag,
                hasResolvedWindow: false,
                resolveInFlight: false,
                resolveAttempts: 1,
                lastResolveAt: 10.01,
                now: 10.10
            ),
            laterDrag,
            "Subsequent retries after attempt 0 follow the moving pointer"
        )
        XCTAssertNil(
            WindowDragResolvePolicy.resolvePoint(
                downPoint: down,
                currentPoint: laterDrag,
                hasResolvedWindow: false,
                resolveInFlight: true,
                resolveAttempts: 1,
                lastResolveAt: 10.01,
                now: 10.20
            )
        )
        XCTAssertNil(
            WindowDragResolvePolicy.resolvePoint(
                downPoint: down,
                currentPoint: laterDrag,
                hasResolvedWindow: true,
                resolveInFlight: false,
                resolveAttempts: 1,
                lastResolveAt: 10.01,
                now: 10.20
            )
        )
    }

    // MARK: - Demand-driven MonitorSamplingPlan

    func testHiddenDefaultLaptopSkipsExpensiveCollectorsAndSubprocesses() {
        let baseInputs = MonitorSamplingPlan.Inputs(
            popoverVisible: false,
            activePopoverTab: 0,
            isSelfMonitoring: false,
            diagnosticSampleDue: false,
            trendBucketDue: false,
            hasCompletedInitialHardwareProbe: true,
            hasFanHardware: true,
            hasBatteryHardware: true,
            showGPU: false,
            showDisk: false,
            showFan: false,
            showBattery: false,
            showHealth: true,
            statusBarRunnerEnabled: false,
            runnerDriverMetric: .cpu,
            healthToggles: .all,
            exitNodeDetectionEnabled: true,
            secondsSinceLastTopProcessSample: 100,
            secondsSinceLastDiskSample: 100,
            secondsSinceLastTemperatureSample: 2
        )

        let planAt2s = MonitorSamplingPlan.resolve(baseInputs)
        XCTAssertFalse(planAt2s.collectTopProcesses, "Hidden popover must never spawn /bin/ps")
        XCTAssertFalse(planAt2s.collectPerCoreCPU)
        XCTAssertFalse(planAt2s.collectDisk, "Hidden popover without DISK menu item must skip CacheDelete")
        XCTAssertFalse(planAt2s.collectDiskIO, "Laptops use battery for HealthScore power, not DiskIO")
        XCTAssertFalse(planAt2s.collectFan, "Hidden popover without FAN menu item must skip fan SMC reads")
        XCTAssertFalse(planAt2s.includeBatterySystemHealth, "Background ticks must never spawn system_profiler")
        XCTAssertFalse(planAt2s.collectSleepBlockers, "Background ticks must skip IOPM sleep-assertion snapshots")
        XCTAssertFalse(planAt2s.collectNetworkDetails, "Background ticks must skip SCDynamicStore proxy queries")
        XCTAssertFalse(planAt2s.collectExitNode, "Background ticks must skip Geo-IP network fetches")
        XCTAssertFalse(planAt2s.collectCPUTemperature, "Background SMC temperature is throttled to 6s")
        XCTAssertTrue(planAt2s.collectGPU, "Default HealthScore includes GPU")
        XCTAssertTrue(planAt2s.collectBattery, "Default HealthScore on laptops includes battery")

        var inputsAt6s = baseInputs
        inputsAt6s.secondsSinceLastTemperatureSample = 6
        XCTAssertTrue(MonitorSamplingPlan.resolve(inputsAt6s).collectCPUTemperature)
    }

    func testHiddenDiskMenuItemThrottlesToSixtySecondsAndMinimalMenuSkipsAllOptionalSensors() {
        var diskInputs = MonitorSamplingPlan.Inputs(
            popoverVisible: false,
            activePopoverTab: 0,
            isSelfMonitoring: false,
            diagnosticSampleDue: false,
            trendBucketDue: false,
            hasCompletedInitialHardwareProbe: true,
            hasFanHardware: true,
            hasBatteryHardware: true,
            showGPU: false,
            showDisk: true,
            showFan: false,
            showBattery: false,
            showHealth: false,
            statusBarRunnerEnabled: false,
            runnerDriverMetric: .cpu,
            healthToggles: .all,
            exitNodeDetectionEnabled: false,
            secondsSinceLastTopProcessSample: 100,
            secondsSinceLastDiskSample: 30,
            secondsSinceLastTemperatureSample: 30
        )

        let throttledPlan = MonitorSamplingPlan.resolve(diskInputs)
        XCTAssertFalse(throttledPlan.collectDisk)
        XCTAssertFalse(throttledPlan.collectGPU)
        XCTAssertFalse(throttledPlan.collectCPUTemperature)
        XCTAssertFalse(throttledPlan.collectBattery)
        XCTAssertFalse(throttledPlan.collectFan)
        XCTAssertFalse(throttledPlan.collectDiskIO)

        diskInputs.secondsSinceLastDiskSample = 60
        XCTAssertTrue(MonitorSamplingPlan.resolve(diskInputs).collectDisk)

        diskInputs.trendBucketDue = true
        XCTAssertTrue(
            MonitorSamplingPlan.resolve(diskInputs).collectGPU,
            "45s trend bucket boundary still samples GPU once so Overview sparklines stay continuous"
        )
    }

    func testCleanupTabDoesNotSpawnPSOrSystemProfilerWhileOverviewDoes() {
        var cleanupInputs = MonitorSamplingPlan.Inputs(
            popoverVisible: true,
            activePopoverTab: 1,
            isSelfMonitoring: false,
            diagnosticSampleDue: false,
            trendBucketDue: false,
            hasCompletedInitialHardwareProbe: true,
            hasFanHardware: true,
            hasBatteryHardware: true,
            showGPU: false,
            showDisk: false,
            showFan: false,
            showBattery: false,
            showHealth: true,
            statusBarRunnerEnabled: false,
            runnerDriverMetric: .cpu,
            healthToggles: .all,
            exitNodeDetectionEnabled: true,
            secondsSinceLastTopProcessSample: 30,
            secondsSinceLastDiskSample: 30,
            secondsSinceLastTemperatureSample: 30
        )

        let cleanupPlan = MonitorSamplingPlan.resolve(cleanupInputs)
        XCTAssertFalse(cleanupPlan.collectTopProcesses, "Viewing Cleanup must not spawn /bin/ps")
        XCTAssertFalse(
            cleanupPlan.includeBatterySystemHealth,
            "Viewing Cleanup must not spawn /usr/sbin/system_profiler"
        )
        XCTAssertFalse(cleanupPlan.collectSleepBlockers, "Viewing Cleanup must skip IOPM sleep-assertion snapshots")

        cleanupInputs.activePopoverTab = 0
        let overviewPlan = MonitorSamplingPlan.resolve(cleanupInputs)
        XCTAssertTrue(overviewPlan.collectTopProcesses)
        XCTAssertTrue(overviewPlan.includeBatterySystemHealth)
        XCTAssertTrue(overviewPlan.collectSleepBlockers)
        XCTAssertTrue(overviewPlan.collectNetworkDetails)
        XCTAssertTrue(overviewPlan.collectExitNode)
    }

    // MARK: - SMC parsing & Diagnostic non-mutating sample peek

    func testSMCParseTemperatureBufferAndMetadataCacheReset() throws {
        // sp78: 0x3880 = 14464 -> 14464 / 256.0 = 56.5°C
        let sp78Bytes: [UInt8] = [0x38, 0x80]
        let sp78Value = sp78Bytes.withUnsafeBytes { ptr in
            SMCInfo.parseTemperatureBuffer(ptr, count: 2, dataType: 0x7370_3738)
        }
        XCTAssertEqual(try XCTUnwrap(sp78Value), 56.5, accuracy: 0.0001)

        // flt : 48.25°C little-endian IEEE754
        var floatSample: Float = 48.25
        let fltValue = withUnsafeBytes(of: &floatSample) { ptr in
            SMCInfo.parseTemperatureBuffer(ptr, count: 4, dataType: 0x666C_7420)
        }
        XCTAssertEqual(try XCTUnwrap(fltValue), 48.25, accuracy: 0.0001)

        let testKey: UInt32 = 0x5470_3031
        SMCInfo.keyMetadataCache.store(.valid(dataSize: 2, dataType: 0x7370_3738), for: testKey)
        XCTAssertEqual(
            SMCInfo.keyMetadataCache.lookup(testKey),
            .valid(dataSize: 2, dataType: 0x7370_3738)
        )
        SMCInfo.invalidateConnection()
        XCTAssertNil(
            SMCInfo.keyMetadataCache.lookup(testKey),
            "Invalidating the SMC connection must clear cached key metadata"
        )
    }

    func testDiagnosticPolicyWouldAllowSampleDoesNotConsumeSlotUntilCommitted() {
        let policy = DiagnosticJournalPolicy(sampleInterval: 45, stateHeartbeatInterval: 3_600)
        let start = Date(timeIntervalSince1970: 1_700_000_000)

        XCTAssertTrue(policy.wouldAllowSample(category: "system", action: "collected", at: start))
        XCTAssertTrue(
            policy.wouldAllowSample(category: "system", action: "collected", at: start),
            "Peeking sample eligibility must not consume the sample window"
        )
        XCTAssertTrue(policy.allowsSample(category: "system", action: "collected", at: start))
        XCTAssertFalse(
            policy.wouldAllowSample(
                category: "system",
                action: "collected",
                at: start.addingTimeInterval(10)
            )
        )
        XCTAssertTrue(
            policy.wouldAllowSample(
                category: "system",
                action: "collected",
                at: start.addingTimeInterval(45)
            )
        )
    }

    @MainActor
    func testOverviewSortedCoresHandlesEmptyAndPartialUsagesAgainstNonZeroTopology() {
        let topology = CoreTopology(performanceCores: 6, efficiencyCores: 4, totalCores: 10)
        XCTAssertEqual(
            OverviewTabView.sortedCores(usages: [], topology: topology),
            [],
            "Empty coreUsages during lazy panel open must never form a negative Range"
        )
        let partial = OverviewTabView.sortedCores(usages: [12, 34, 56], topology: topology)
        XCTAssertEqual(partial.count, 3)
        XCTAssertTrue(partial.allSatisfy { $0.type == CoreType.performance })

        let full = OverviewTabView.sortedCores(
            usages: [10, 20, 30, 40, 50, 60, 1, 2, 3, 4],
            topology: topology
        )
        XCTAssertEqual(full.count, 10)
        XCTAssertEqual(full.prefix(6).map { $0.type }, Array(repeating: CoreType.performance, count: 6))
        XCTAssertEqual(full.suffix(4).map { $0.type }, Array(repeating: CoreType.efficiency, count: 4))
    }

    func testBundleIconThumbnailDecodesToCompactBitmapAndTiledGrainSheetStaysRightSized() throws {
        let hostBundlePath = Bundle(for: AppDelegate.self).bundlePath
        let icon = try XCTUnwrap(
            StandaloneBitmap.decodeBundleIcon(
                bundlePath: hostBundlePath,
                pointSize: NSSize(width: 22, height: 22),
                scale: 2
            )
        )
        XCTAssertEqual(icon.representations.count, 1)
        let rep = try XCTUnwrap(icon.representations.first as? NSBitmapImageRep)
        XCTAssertEqual(rep.pixelsWide, 44)
        XCTAssertEqual(rep.pixelsHigh, 44)

        defer { OpticalAssetStore.purge() }
        let grainSheet = try XCTUnwrap(
            OpticalAssetStore.tiledGrainImage(named: OpticalSceneSpec.inkNight.grainAssetName)
        )
        XCTAssertEqual(grainSheet.width, 512)
        XCTAssertEqual(grainSheet.height, 1_024)
        XCTAssertEqual(
            grainSheet.bytesPerRow,
            512 * 4,
            "Tiled grain sheet must hold 2.1 MB (512x1024 RGBA8) rather than 8.4 MB (1024x2048)"
        )
    }

    func testHIDThermalSensorServiceReusesCachedSessionAndRecoversAfterInvalidation() {
        HIDThermalSensorService.invalidateSession()
        let firstRead = HIDThermalSensorService.readDieTemperatures()
        let secondCachedRead = HIDThermalSensorService.readDieTemperatures()
        HIDThermalSensorService.invalidateSession()
        let rebuiltRead = HIDThermalSensorService.readDieTemperatures()

        if !firstRead.isEmpty {
            XCTAssertFalse(secondCachedRead.isEmpty, "Cached IOHID session must return die readings on steady-state polls")
            XCTAssertFalse(rebuiltRead.isEmpty, "Rebuilt IOHID session must recover after invalidation")
            XCTAssertTrue(secondCachedRead.allSatisfy { $0 > 5.0 && $0 < 115.0 })
        }
    }
}
