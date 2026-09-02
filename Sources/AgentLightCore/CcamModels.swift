import Foundation

/// JSON value retained at the monitoring boundary so adapters can inspect new
/// CCAM fields without forcing the transport to understand provider schemas.
public enum AgentJSONValue: Codable, Equatable, Sendable {
    case null
    case bool(Bool)
    case number(Double)
    case string(String)
    case array([AgentJSONValue])
    case object([String: AgentJSONValue])

    public init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if container.decodeNil() { self = .null }
        else if let value = try? container.decode(Bool.self) { self = .bool(value) }
        else if let value = try? container.decode(Double.self) { self = .number(value) }
        else if let value = try? container.decode(String.self) { self = .string(value) }
        else if let value = try? container.decode([AgentJSONValue].self) { self = .array(value) }
        else { self = .object(try container.decode([String: AgentJSONValue].self)) }
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        switch self {
        case .null: try container.encodeNil()
        case .bool(let value): try container.encode(value)
        case .number(let value): try container.encode(value)
        case .string(let value): try container.encode(value)
        case .array(let value): try container.encode(value)
        case .object(let value): try container.encode(value)
        }
    }

    public var stringValue: String? {
        if case .string(let value) = self { return value }
        return nil
    }

    public var boolValue: Bool? {
        if case .bool(let value) = self { return value }
        return nil
    }
}

public struct CcamRawSession: Codable, Equatable, Sendable {
    public let provider: String
    public let sessionID: String
    public let taskID: String?
    public let status: String?
    public let awaitingReason: String?
    public let awaitingInputSince: Date?
    public let cwd: String?
    public let title: String?
    public let updatedAt: Date
    public let endedAt: Date?
    public let source: String?
    public let metadata: [String: AgentJSONValue]

    public init(
        provider: String,
        sessionID: String,
        taskID: String? = nil,
        status: String? = nil,
        awaitingReason: String? = nil,
        awaitingInputSince: Date? = nil,
        cwd: String? = nil,
        title: String? = nil,
        updatedAt: Date = Date(),
        endedAt: Date? = nil,
        source: String? = nil,
        metadata: [String: AgentJSONValue] = [:]
    ) {
        self.provider = provider
        self.sessionID = sessionID
        self.taskID = taskID
        self.status = status
        self.awaitingReason = awaitingReason
        self.awaitingInputSince = awaitingInputSince
        self.cwd = cwd
        self.title = title
        self.updatedAt = updatedAt
        self.endedAt = endedAt
        self.source = source
        self.metadata = metadata
    }

    enum CodingKeys: String, CodingKey {
        case provider, status, cwd, source, metadata
        case sessionID = "id"
        case taskID = "task_id"
        case awaitingReason = "awaiting_reason"
        case awaitingInputSince = "awaiting_input_since"
        case title = "name"
        case updatedAt = "updated_at"
        case endedAt = "ended_at"
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        provider = try container.decodeIfPresent(String.self, forKey: .provider) ?? "claude"
        sessionID = try container.decode(String.self, forKey: .sessionID)
        taskID = try container.decodeIfPresent(String.self, forKey: .taskID)
        status = try container.decodeIfPresent(String.self, forKey: .status)
        awaitingReason = try container.decodeIfPresent(String.self, forKey: .awaitingReason)
        awaitingInputSince = try Self.date(in: container, key: .awaitingInputSince)
        cwd = try container.decodeIfPresent(String.self, forKey: .cwd)
        title = try container.decodeIfPresent(String.self, forKey: .title)
        updatedAt = try Self.date(in: container, key: .updatedAt) ?? Date.distantPast
        endedAt = try Self.date(in: container, key: .endedAt)
        source = try container.decodeIfPresent(String.self, forKey: .source)
        if let object = try? container.decode(
            [String: AgentJSONValue].self, forKey: .metadata
        ) {
            metadata = object
        } else if let text = try? container.decode(String.self, forKey: .metadata),
                  let data = text.data(using: .utf8),
                  let object = try? JSONDecoder().decode(
                      [String: AgentJSONValue].self, from: data
                  ) {
            metadata = object
        } else {
            metadata = [:]
        }
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(provider, forKey: .provider)
        try container.encode(sessionID, forKey: .sessionID)
        try container.encodeIfPresent(taskID, forKey: .taskID)
        try container.encodeIfPresent(status, forKey: .status)
        try container.encodeIfPresent(awaitingReason, forKey: .awaitingReason)
        try container.encodeIfPresent(Self.dateString(awaitingInputSince), forKey: .awaitingInputSince)
        try container.encodeIfPresent(cwd, forKey: .cwd)
        try container.encodeIfPresent(title, forKey: .title)
        try container.encode(Self.dateString(updatedAt), forKey: .updatedAt)
        try container.encodeIfPresent(Self.dateString(endedAt), forKey: .endedAt)
        try container.encodeIfPresent(source, forKey: .source)
        try container.encode(metadata, forKey: .metadata)
    }

    private static func date(
        in container: KeyedDecodingContainer<CodingKeys>,
        key: CodingKeys
    ) throws -> Date? {
        guard let text = try container.decodeIfPresent(String.self, forKey: key) else { return nil }
        let fractional = ISO8601DateFormatter()
        fractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return fractional.date(from: text) ?? ISO8601DateFormatter().date(from: text)
    }

    private static func dateString(_ date: Date?) -> String? {
        guard let date else { return nil }
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter.string(from: date)
    }
}

public struct CcamSessionPage: Codable, Equatable, Sendable {
    public let sessions: [CcamRawSession]
    public let limit: Int?
    public let offset: Int?
    public let total: Int?
}
