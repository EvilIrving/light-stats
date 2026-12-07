import Foundation

nonisolated enum RunnerDriverMetric: String, CaseIterable, Codable, Identifiable, Sendable {
    case cpu
    case gpu
    case memory
    case network
    case composite

    var id: String { rawValue }

    var titleKey: String { "statusBarRunner.metric.\(rawValue)" }

    var shortTitleKey: String { "statusBarRunner.metric.short.\(rawValue)" }
}

nonisolated enum RunnerFrameOrder: String, Codable, Equatable, Sendable {
    case ascending
    case swing
    case pendulum
    case partyHorn

    func playbackIndices(frameCount: Int) -> [Int] {
        guard frameCount > 0 else { return [] }
        switch self {
        case .ascending:
            return Array(0..<frameCount)
        case .swing:
            guard frameCount >= 3 else { return Array(0..<frameCount) }
            return Array(0..<frameCount) + Array((1..<(frameCount - 1)).reversed())
        case .pendulum:
            guard frameCount >= 5 else { return Array(0..<frameCount) }
            return [0, 1, 2, 1, 0, 3, 4, 3]
        case .partyHorn:
            guard frameCount >= 5 else { return Array(0..<frameCount) }
            return [0, 1, 2, 3, 4, 4, 3, 2, 1]
        }
    }
}

nonisolated enum RunnerFilterCategory: String, CaseIterable, Identifiable, Sendable {
    case all
    case animal
    case dog
    case object
    case mechanism
    case color

    var id: String { rawValue }

    var titleKey: String { "statusBarRunner.filter.\(rawValue)" }
}

nonisolated struct StatusBarRunnerDescriptor: Codable, Equatable, Identifiable, Sendable {
    let id: String
    let resourceName: String
    let author: String
    let displayName: [String: String]
    let isTemplate: Bool
    let tags: [String]
    let frameCount: Int
    let frameOrder: RunnerFrameOrder
    let framePixelWidth: Int
    let framePixelHeight: Int
    let source: String

    var pointWidth: Double { Double(framePixelWidth) / 2.0 }

    var pointHeight: Double { Double(framePixelHeight) / 2.0 }

    var playbackFrameCount: Int {
        frameOrder.playbackIndices(frameCount: frameCount).count
    }

    func localizedName(localeCode: String) -> String {
        if let exact = displayName[localeCode], !exact.isEmpty {
            return exact
        }
        let lower = localeCode.lowercased()
        let mappedKey: String?
        if lower.hasPrefix("zh") {
            mappedKey = "zh-Hans"
        } else if lower.hasPrefix("ja") {
            mappedKey = "ja"
        } else if lower.hasPrefix("ko") {
            mappedKey = "ko"
        } else if lower.hasPrefix("en") {
            mappedKey = "en"
        } else {
            mappedKey = nil
        }
        if let mappedKey, let matched = displayName[mappedKey], !matched.isEmpty {
            return matched
        }
        return displayName["en"] ?? id
    }

    func matches(filter: RunnerFilterCategory) -> Bool {
        switch filter {
        case .all:
            return true
        case .color:
            return !isTemplate
        case .animal, .dog, .object, .mechanism:
            return tags.contains(filter.rawValue)
        }
    }

    func matches(query: String, localeCode: String) -> Bool {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return true }
        if localizedName(localeCode: localeCode).localizedCaseInsensitiveContains(trimmed) {
            return true
        }
        if let english = displayName["en"], english.localizedCaseInsensitiveContains(trimmed) {
            return true
        }
        if id.localizedCaseInsensitiveContains(trimmed) || author.localizedCaseInsensitiveContains(trimmed) {
            return true
        }
        return tags.contains { $0.localizedCaseInsensitiveContains(trimmed) }
    }
}

nonisolated struct StatusBarRunnerCatalogDocument: Codable, Equatable, Sendable {
    let schemaVersion: Int
    let runners: [StatusBarRunnerDescriptor]
}

nonisolated struct StatusBarRunnerConfiguration: Equatable, Sendable {
    static let defaultRunnerID = "cat"

    var runnerID: String
    var driverMetric: RunnerDriverMetric
    var slowDownUnderLoad: Bool
    var isFlippedHorizontally: Bool
    var usesAccentColor: Bool

    init(
        runnerID: String = defaultRunnerID,
        driverMetric: RunnerDriverMetric = .cpu,
        slowDownUnderLoad: Bool = false,
        isFlippedHorizontally: Bool = false,
        usesAccentColor: Bool = false
    ) {
        self.runnerID = runnerID
        self.driverMetric = driverMetric
        self.slowDownUnderLoad = slowDownUnderLoad
        self.isFlippedHorizontally = isFlippedHorizontally
        self.usesAccentColor = usesAccentColor
    }

    static let `default` = StatusBarRunnerConfiguration(
        runnerID: defaultRunnerID,
        driverMetric: .cpu,
        slowDownUnderLoad: false,
        isFlippedHorizontally: false,
        usesAccentColor: false
    )

    var diagnosticSummary: String {
        "runner=\(runnerID) metric=\(driverMetric.rawValue) "
            + "slow=\(slowDownUnderLoad ? 1 : 0) "
            + "flip=\(isFlippedHorizontally ? 1 : 0) "
            + "accent=\(usesAccentColor ? 1 : 0)"
    }
}

nonisolated extension StatusBarRunnerConfiguration {
    static func decode(json: String?) -> StatusBarRunnerConfiguration {
        json.flatMap(Self.init(json:)) ?? .default
    }

    init?(json: String) {
        guard let data = json.data(using: .utf8),
              let decoded = try? JSONDecoder().decode(StatusBarRunnerConfiguration.self, from: data) else {
            return nil
        }
        self = decoded
    }

    var json: String {
        guard let data = try? JSONEncoder().encode(self),
              let string = String(data: data, encoding: .utf8) else {
            return ""
        }
        return string
    }
}

nonisolated extension StatusBarRunnerConfiguration: Codable {
    private enum CodingKeys: String, CodingKey {
        case runnerID
        case driverMetric
        case slowDownUnderLoad
        case isFlippedHorizontally
        case usesAccentColor
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(runnerID, forKey: .runnerID)
        try container.encode(driverMetric, forKey: .driverMetric)
        try container.encode(slowDownUnderLoad, forKey: .slowDownUnderLoad)
        try container.encode(isFlippedHorizontally, forKey: .isFlippedHorizontally)
        try container.encode(usesAccentColor, forKey: .usesAccentColor)
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            runnerID: try container.decodeIfPresent(String.self, forKey: .runnerID) ?? Self.defaultRunnerID,
            driverMetric: try container.decodeIfPresent(RunnerDriverMetric.self, forKey: .driverMetric) ?? .cpu,
            slowDownUnderLoad: try container.decodeIfPresent(Bool.self, forKey: .slowDownUnderLoad) ?? false,
            isFlippedHorizontally: try container.decodeIfPresent(Bool.self, forKey: .isFlippedHorizontally) ?? false,
            usesAccentColor: try container.decodeIfPresent(Bool.self, forKey: .usesAccentColor) ?? false
        )
    }
}

nonisolated struct RunnerPlaybackRate: Equatable, Sendable {
    let loadPercent: Double
    let layerSpeed: Float
    let framesPerSecond: Double
}
