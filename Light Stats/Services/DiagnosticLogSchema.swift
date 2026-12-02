//
//  DiagnosticLogSchema.swift
//  Light Stats
//

import Foundation

extension DiagnosticLogService {

    enum Level: String, Codable, Sendable {
        case debug
        case info
        case warning
        case error
    }

    enum Privacy: String, Codable, Sendable {
        case `public`
        case privateLocal
        case secret
    }

    enum Value: Codable, Sendable, Equatable {
        case string(String)
        case integer(Int64)
        case unsignedInteger(UInt64)
        case double(Double)
        case bool(Bool)
        case array([Value])
        case object([String: Value])
        case null

        init(from decoder: Decoder) throws {
            let container = try decoder.singleValueContainer()
            if container.decodeNil() { self = .null } else if let value = try? container.decode(Bool.self) {
                self = .bool(value)
            } else if let value = try? container.decode(Int64.self) {
                self = .integer(value)
            } else if let value = try? container.decode(UInt64.self) {
                self = .unsignedInteger(value)
            } else if let value = try? container.decode(Double.self) {
                self = .double(value)
            } else if let value = try? container.decode(String.self) {
                self = .string(value)
            } else if let value = try? container.decode([Value].self) {
                self = .array(value)
            } else {
                self = .object(try container.decode([String: Value].self))
            }
        }

        func encode(to encoder: Encoder) throws {
            var container = encoder.singleValueContainer()
            switch self {
            case .string(let value): try container.encode(value)
            case .integer(let value): try container.encode(value)
            case .unsignedInteger(let value): try container.encode(value)
            case .double(let value): try container.encode(value)
            case .bool(let value): try container.encode(value)
            case .array(let value): try container.encode(value)
            case .object(let value): try container.encode(value)
            case .null: try container.encodeNil()
            }
        }
    }

    struct Field: Codable, Sendable, Equatable {
        let value: Value
        let privacy: Privacy

        static func publicValue(_ value: String) -> Field {
            Field(value: .string(value), privacy: .public)
        }

        static func privateValue(_ value: String) -> Field {
            Field(value: .string(value), privacy: .privateLocal)
        }

        static func privateValue(_ value: Value) -> Field {
            Field(value: value, privacy: .privateLocal)
        }

        static let secret = Field(value: .string("<redacted>"), privacy: .secret)
    }

    struct Record: Codable, Sendable, Equatable {
        let schemaVersion: Int
        let eventVersion: Int
        let sessionID: String
        let timestamp: Date
        let timestampMs: Int64?
        let sequence: UInt64?
        let correlationID: String?
        let level: Level
        let category: String
        let action: String
        let fields: [String: Field]

        init(
            timestamp: Date,
            level: Level,
            category: String,
            action: String,
            fields: [String: Field],
            eventVersion: Int = 1,
            sessionID: String = DiagnosticLogService.sessionID,
            sequence: UInt64? = DiagnosticSequenceCounter.next(),
            correlationID: String? = nil
        ) {
            schemaVersion = 3
            self.eventVersion = eventVersion
            self.sessionID = sessionID
            self.timestamp = timestamp
            self.timestampMs = Int64(timestamp.timeIntervalSince1970 * 1_000)
            self.sequence = sequence
            self.correlationID = correlationID
            self.level = level
            self.category = category
            self.action = action
            self.fields = fields
        }

        func withSanitizedFields() -> Record {
            Record(
                timestamp: timestamp,
                level: level,
                category: category,
                action: action,
                fields: DiagnosticLogService.sanitized(fields),
                eventVersion: eventVersion,
                sessionID: sessionID,
                sequence: sequence,
                correlationID: correlationID
            )
        }
    }

    enum ProbeStatus: String, Codable, Sendable {
        case success
        case degraded
        case unavailable
        case unsupported
        case failure
    }

    struct Configuration: Sendable {
        let directory: URL
        let retentionDays: Int
        let maximumBytes: UInt64

        static var production: Configuration {
            let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
                ?? FileManager.default.temporaryDirectory
            return Configuration(
                directory: base.appendingPathComponent("Light Stats/Diagnostics", isDirectory: true),
                retentionDays: 7,
                maximumBytes: 50 * 1_024 * 1_024
            )
        }
    }
}
