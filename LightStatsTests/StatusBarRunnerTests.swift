import AppKit
import XCTest
@testable import Light_Stats

final class StatusBarRunnerTests: XCTestCase {

    func testNormalizedLoadForCPUGPUMemoryAndComposite() {
        XCTAssertEqual(
            RunnerSpeedPolicy.normalizedLoad(
                metric: .cpu,
                cpu: 42.5,
                gpu: 10,
                memory: 20,
                networkBytesPerSecond: 0,
                healthScore: 100
            ),
            42.5,
            accuracy: 1e-9
        )

        XCTAssertEqual(
            RunnerSpeedPolicy.normalizedLoad(
                metric: .gpu,
                cpu: 0,
                gpu: 63.0,
                memory: 0,
                networkBytesPerSecond: 0,
                healthScore: 100
            ),
            63.0,
            accuracy: 1e-9
        )

        XCTAssertEqual(
            RunnerSpeedPolicy.normalizedLoad(
                metric: .gpu,
                cpu: 80,
                gpu: nil,
                memory: 50,
                networkBytesPerSecond: 0,
                healthScore: 100
            ),
            0,
            accuracy: 1e-9
        )

        XCTAssertEqual(
            RunnerSpeedPolicy.normalizedLoad(
                metric: .memory,
                cpu: 0,
                gpu: nil,
                memory: 77.25,
                networkBytesPerSecond: 0,
                healthScore: 100
            ),
            77.25,
            accuracy: 1e-9
        )

        XCTAssertEqual(
            RunnerSpeedPolicy.normalizedLoad(
                metric: .composite,
                cpu: 0,
                gpu: nil,
                memory: 0,
                networkBytesPerSecond: 0,
                healthScore: 100
            ),
            0,
            accuracy: 1e-9
        )
        XCTAssertEqual(
            RunnerSpeedPolicy.normalizedLoad(
                metric: .composite,
                cpu: 0,
                gpu: nil,
                memory: 0,
                networkBytesPerSecond: 0,
                healthScore: 0
            ),
            100,
            accuracy: 1e-9
        )
        XCTAssertEqual(
            RunnerSpeedPolicy.normalizedLoad(
                metric: .composite,
                cpu: 0,
                gpu: nil,
                memory: 0,
                networkBytesPerSecond: 0,
                healthScore: 72
            ),
            28,
            accuracy: 1e-9
        )
    }

    func testNormalizedLoadClampsOutOfRangeAndNonFiniteValues() {
        struct ClampCase {
            let metric: RunnerDriverMetric
            let cpu: Double
            let gpu: Double?
            let memory: Double
            let healthScore: Int
            let expected: Double
        }

        let cases: [ClampCase] = [
            ClampCase(metric: .cpu, cpu: -12, gpu: nil, memory: 0, healthScore: 100, expected: 0),
            ClampCase(metric: .cpu, cpu: 145, gpu: nil, memory: 0, healthScore: 100, expected: 100),
            ClampCase(metric: .cpu, cpu: .nan, gpu: nil, memory: 0, healthScore: 100, expected: 0),
            ClampCase(metric: .cpu, cpu: .infinity, gpu: nil, memory: 0, healthScore: 100, expected: 100),
            ClampCase(metric: .cpu, cpu: -.infinity, gpu: nil, memory: 0, healthScore: 100, expected: 0),
            ClampCase(metric: .gpu, cpu: 0, gpu: -5, memory: 0, healthScore: 100, expected: 0),
            ClampCase(metric: .gpu, cpu: 0, gpu: 120, memory: 0, healthScore: 100, expected: 100),
            ClampCase(metric: .gpu, cpu: 0, gpu: .nan, memory: 0, healthScore: 100, expected: 0),
            ClampCase(metric: .memory, cpu: 0, gpu: nil, memory: -1, healthScore: 100, expected: 0),
            ClampCase(metric: .memory, cpu: 0, gpu: nil, memory: 250, healthScore: 100, expected: 100),
            ClampCase(metric: .memory, cpu: 0, gpu: nil, memory: .nan, healthScore: 100, expected: 0),
            ClampCase(metric: .composite, cpu: 0, gpu: nil, memory: 0, healthScore: -20, expected: 100),
            ClampCase(metric: .composite, cpu: 0, gpu: nil, memory: 0, healthScore: 130, expected: 0)
        ]

        for sample in cases {
            let actual = RunnerSpeedPolicy.normalizedLoad(
                metric: sample.metric,
                cpu: sample.cpu,
                gpu: sample.gpu,
                memory: sample.memory,
                networkBytesPerSecond: 0,
                healthScore: sample.healthScore
            )
            XCTAssertEqual(actual, sample.expected, accuracy: 1e-9, "metric=\(sample.metric.rawValue)")
        }
    }

    func testNetworkNormalizedLoadLogarithmicLandmarks() {
        let landmarks: [(Double, Double)] = [
            (-500, 0),
            (.nan, 0),
            (0, 0),
            (10_000, 0),
            (100_000, 25),
            (1_000_000, 50),
            (10_000_000, 75),
            (100_000_000, 100),
            (500_000_000, 100),
            (.infinity, 100)
        ]

        for (bytesPerSecond, expectedLoad) in landmarks {
            let actual = RunnerSpeedPolicy.normalizedLoad(
                metric: .network,
                cpu: 0,
                gpu: nil,
                memory: 0,
                networkBytesPerSecond: bytesPerSecond,
                healthScore: 100
            )
            XCTAssertEqual(actual, expectedLoad, accuracy: 1e-9, "bytesPerSecond=\(bytesPerSecond)")
        }
    }

    func testSnapshotNormalizationCombinesUploadAndDownloadTraffic() {
        var snapshot = StatusBarSnapshot.initial
        snapshot.upload = 400_000
        snapshot.download = 600_000

        XCTAssertEqual(
            RunnerSpeedPolicy.normalizedLoad(for: .network, snapshot: snapshot),
            50,
            accuracy: 1e-9
        )
    }

    func testPlaybackRateInNormalMode() {
        let idle = RunnerSpeedPolicy.playbackRate(loadPercent: 0, slowDownUnderLoad: false, reduceMotion: false)
        XCTAssertEqual(idle.layerSpeed, 1.0, accuracy: 1e-6)
        XCTAssertEqual(idle.framesPerSecond, 2.0, accuracy: 1e-9)

        let floor = RunnerSpeedPolicy.playbackRate(loadPercent: 5, slowDownUnderLoad: false, reduceMotion: false)
        XCTAssertEqual(floor.layerSpeed, 1.0, accuracy: 1e-6)
        XCTAssertEqual(floor.framesPerSecond, 2.0, accuracy: 1e-9)

        let moderate = RunnerSpeedPolicy.playbackRate(loadPercent: 35, slowDownUnderLoad: false, reduceMotion: false)
        XCTAssertEqual(moderate.layerSpeed, 7.0, accuracy: 1e-6)
        XCTAssertEqual(moderate.framesPerSecond, 14.0, accuracy: 1e-9)

        let peak = RunnerSpeedPolicy.playbackRate(loadPercent: 100, slowDownUnderLoad: false, reduceMotion: false)
        XCTAssertEqual(peak.layerSpeed, 20.0, accuracy: 1e-6)
        XCTAssertEqual(peak.framesPerSecond, 40.0, accuracy: 1e-9)
    }

    func testPlaybackRateWhenSlowingDownUnderLoad() {
        let idle = RunnerSpeedPolicy.playbackRate(loadPercent: 0, slowDownUnderLoad: true, reduceMotion: false)
        XCTAssertEqual(idle.layerSpeed, 10.0, accuracy: 1e-6)
        XCTAssertEqual(idle.framesPerSecond, 20.0, accuracy: 1e-9)

        let peak = RunnerSpeedPolicy.playbackRate(loadPercent: 100, slowDownUnderLoad: true, reduceMotion: false)
        XCTAssertEqual(peak.layerSpeed, 0.5, accuracy: 1e-6)
        XCTAssertEqual(peak.framesPerSecond, 1.0, accuracy: 1e-9)
    }

    func testReduceMotionPausesPlaybackRegardlessOfLoadOrDirection() {
        for load in [0.0, 35.0, 100.0] {
            for slowDown in [false, true] {
                let rate = RunnerSpeedPolicy.playbackRate(
                    loadPercent: load,
                    slowDownUnderLoad: slowDown,
                    reduceMotion: true
                )
                XCTAssertEqual(rate.layerSpeed, 0, accuracy: 1e-6)
                XCTAssertEqual(rate.framesPerSecond, 0, accuracy: 1e-9)
            }
        }
    }

    func testPlaybackIndicesForEachFrameOrder() {
        XCTAssertEqual(RunnerFrameOrder.ascending.playbackIndices(frameCount: 5), [0, 1, 2, 3, 4])
        XCTAssertEqual(RunnerFrameOrder.swing.playbackIndices(frameCount: 5), [0, 1, 2, 3, 4, 3, 2, 1])
        XCTAssertEqual(RunnerFrameOrder.pendulum.playbackIndices(frameCount: 5), [0, 1, 2, 1, 0, 3, 4, 3])
        XCTAssertEqual(RunnerFrameOrder.partyHorn.playbackIndices(frameCount: 5), [0, 1, 2, 3, 4, 4, 3, 2, 1])
    }

    func testPlaybackIndicesHandleZeroAndSingleFrameEdgeCases() {
        let orders: [RunnerFrameOrder] = [.ascending, .swing, .pendulum, .partyHorn]
        for order in orders {
            XCTAssertEqual(order.playbackIndices(frameCount: 0), [], order.rawValue)
            XCTAssertEqual(order.playbackIndices(frameCount: -3), [], order.rawValue)
            XCTAssertEqual(order.playbackIndices(frameCount: 1), [0], order.rawValue)
        }
    }

    @MainActor
    func testBundledCatalogContainsExpectedRunnersAndDecodesEverySprite() {
        let catalog = StatusBarRunnerCatalog(bundle: Bundle(for: AppDelegate.self))

        XCTAssertEqual(catalog.runners.count, 61)
        XCTAssertEqual(catalog.runners.filter(\.isTemplate).count, 53)
        XCTAssertEqual(catalog.runners.filter { !$0.isTemplate }.count, 8)

        let locales = ["en", "zh-Hans", "ja", "ko"]
        for descriptor in catalog.runners {
            for locale in locales {
                let name = descriptor.localizedName(localeCode: locale)
                XCTAssertFalse(
                    name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                    "\(descriptor.id) missing localized name for \(locale)"
                )
            }

            let frames = catalog.playbackFrames(for: descriptor)
            XCTAssertEqual(
                frames.count,
                descriptor.playbackFrameCount,
                "\(descriptor.id) decoded frame count mismatch"
            )
            if let firstFrame = frames.first {
                XCTAssertEqual(firstFrame.width, descriptor.framePixelWidth, descriptor.id)
                XCTAssertEqual(firstFrame.height, descriptor.framePixelHeight, descriptor.id)
            }

            let thumbnail = catalog.thumbnailImage(for: descriptor)
            XCTAssertNotNil(thumbnail, "\(descriptor.id) failed to decode thumbnail")
            if let thumbnail {
                XCTAssertEqual(thumbnail.isTemplate, descriptor.isTemplate, descriptor.id)
                XCTAssertEqual(thumbnail.size.width, descriptor.pointWidth, accuracy: 1e-6, descriptor.id)
                XCTAssertEqual(thumbnail.size.height, descriptor.pointHeight, accuracy: 1e-6, descriptor.id)
            }
        }
    }

    @MainActor
    func testCatalogFilteringAndSearchAcrossLocalesAndAuthors() {
        let catalog = StatusBarRunnerCatalog(bundle: Bundle(for: AppDelegate.self))

        let all = catalog.runners.filter { $0.matches(filter: .all) }
        let animals = catalog.runners.filter { $0.matches(filter: .animal) }
        let dogs = catalog.runners.filter { $0.matches(filter: .dog) }
        let objects = catalog.runners.filter { $0.matches(filter: .object) }
        let mechanisms = catalog.runners.filter { $0.matches(filter: .mechanism) }
        let color = catalog.runners.filter { $0.matches(filter: .color) }

        XCTAssertEqual(all.count, 61)
        XCTAssertGreaterThan(animals.count, 0)
        XCTAssertGreaterThan(dogs.count, 0)
        XCTAssertGreaterThan(objects.count, 0)
        XCTAssertGreaterThan(mechanisms.count, 0)
        XCTAssertEqual(color.count, 8)
        XCTAssertTrue(color.allSatisfy { !$0.isTemplate })

        let zhSushi = catalog.runners.filter { $0.matches(query: "寿司", localeCode: "zh-Hans") }
        XCTAssertTrue(zhSushi.contains { $0.id == "sushi" })

        let enCat = catalog.runners.filter { $0.matches(query: "Cat", localeCode: "zh-Hans") }
        XCTAssertTrue(enCat.contains { $0.id == "cat" })

        let jaCat = catalog.runners.filter { $0.matches(query: "ネコ", localeCode: "ja") }
        XCTAssertTrue(jaCat.contains { $0.id == "cat" })

        let byAuthor = catalog.runners.filter { $0.matches(query: "custsly", localeCode: "en") }
        XCTAssertTrue(byAuthor.contains { $0.id == "wall-breaker" })

        let whitespaceMatchesAll = catalog.runners.filter { $0.matches(query: "   ", localeCode: "en") }
        XCTAssertEqual(whitespaceMatchesAll.count, catalog.runners.count)

        let unmatched = catalog.runners.filter { $0.matches(query: "no-such-runner-xyz", localeCode: "en") }
        XCTAssertTrue(unmatched.isEmpty)
    }
}

@MainActor
final class StatusBarRunnerSettingsPersistenceTests: XCTestCase {

    private var suiteName = ""
    private var cleanDefaults: UserDefaults!

    /// Retain isolated `SettingsManager` instances for the test process to avoid macOS 14's
    /// `@MainActor` deinit double-free back-deployment bug (same pattern as `SettingsDefaultsTests`).
    private static var retained: [SettingsManager] = []

    override func setUp() {
        super.setUp()
        suiteName = "LightStatsTests.StatusBarRunner.\(UUID().uuidString)"
        cleanDefaults = UserDefaults(suiteName: suiteName)
        cleanDefaults.removePersistentDomain(forName: suiteName)
    }

    override func tearDown() {
        cleanDefaults.removePersistentDomain(forName: suiteName)
        cleanDefaults = nil
        super.tearDown()
    }

    private func freshSettings() -> SettingsManager {
        let settings = SettingsManager(defaults: cleanDefaults)
        Self.retained.append(settings)
        return settings
    }

    func testDefaultsStartOffWithDefaultConfiguration() {
        let settings = freshSettings()

        XCTAssertFalse(settings.statusBarRunnerEnabled)
        XCTAssertEqual(settings.statusBarRunner, .default)
        XCTAssertEqual(settings.statusBarRunner.runnerID, StatusBarRunnerConfiguration.defaultRunnerID)
        XCTAssertEqual(settings.statusBarRunner.driverMetric, .cpu)
        XCTAssertFalse(settings.statusBarRunner.slowDownUnderLoad)
        XCTAssertFalse(settings.statusBarRunner.isFlippedHorizontally)
        XCTAssertFalse(settings.statusBarRunner.usesAccentColor)
    }

    func testPersistsAndReloadsMutatedConfigurationAcrossInstances() {
        let writer = freshSettings()
        let custom = StatusBarRunnerConfiguration(
            runnerID: "sushi",
            driverMetric: .network,
            slowDownUnderLoad: true,
            isFlippedHorizontally: true,
            usesAccentColor: true
        )

        writer.statusBarRunnerEnabled = true
        writer.statusBarRunner = custom

        let reader = freshSettings()
        XCTAssertTrue(reader.statusBarRunnerEnabled)
        XCTAssertEqual(reader.statusBarRunner, custom)
    }

    func testInvalidJSONGracefullyFallsBackToDefault() {
        XCTAssertEqual(StatusBarRunnerConfiguration.decode(json: nil), .default)
        XCTAssertEqual(StatusBarRunnerConfiguration.decode(json: "{not valid json"), .default)
        XCTAssertEqual(StatusBarRunnerConfiguration.decode(json: "{}"), .default)

        cleanDefaults.set("corrupted-payload", forKey: "settings.statusBarRunner")
        let reader = freshSettings()
        XCTAssertEqual(reader.statusBarRunner, .default)
    }
}
