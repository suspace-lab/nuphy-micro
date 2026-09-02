import Foundation

public struct AgentObservationSource: RawRepresentable, Codable, Hashable, Sendable,
    ExpressibleByStringLiteral {
    public let rawValue: String

    public init(rawValue: String) { self.rawValue = rawValue }
    public init(stringLiteral value: String) { self.init(rawValue: value) }
    public init(from decoder: Decoder) throws {
        self.init(rawValue: try decoder.singleValueContainer().decode(String.self))
    }
    public func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(rawValue)
    }

    public static let nativeHooks: Self = "native-hooks"
    public static let codexMicro: Self = "codexmicro"
    public static let ccamCodex: Self = "ccam-codex"
    public static let ccamClaudeCode: Self = "ccam-claudecode"
    public static let codeIsland: Self = "codeisland"
}

public struct MonitorChannel: RawRepresentable, Codable, Hashable, Sendable,
    ExpressibleByStringLiteral {
    public let rawValue: String

    public init(rawValue: String) { self.rawValue = rawValue }
    public init(stringLiteral value: String) { self.init(rawValue: value) }
    public init(from decoder: Decoder) throws {
        self.init(rawValue: try decoder.singleValueContainer().decode(String.self))
    }
    public func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(rawValue)
    }

    public static let hook: Self = "hook"
    public static let appServer: Self = "appserver"
    public static let transcript: Self = "transcript"
    public static let rollout: Self = "rollout"
    public static let api: Self = "api"
    public static let socket: Self = "socket"
    public static let unknown: Self = "unknown"
}

public enum AgentObservationReason: String, Codable, Sendable {
    case working
    case question
    case permission
    case completed
    case sessionReady
    case interrupted
    case providerError
    case unknownWaiting
}

public struct UnifiedTaskObservation: Codable, Equatable, Sendable {
    public let source: AgentObservationSource
    public let channel: MonitorChannel
    public let provider: AgentProviderID
    public let sessionID: String
    public let taskID: String?
    public let status: UnifiedAgentState
    public let title: String?
    public let cwd: String?
    public let timestamp: Date
    public let confidence: Double
    public let reason: AgentObservationReason?
    public let unread: Bool
    public let sourceSlot: Int?
    public let supportsSelection: Bool
    public let metadata: [String: AgentJSONValue]

    public init(
        source: AgentObservationSource,
        channel: MonitorChannel = .unknown,
        provider: AgentProviderID,
        sessionID: String,
        taskID: String? = nil,
        status: UnifiedAgentState,
        title: String? = nil,
        cwd: String? = nil,
        timestamp: Date = Date(),
        confidence: Double = 1,
        reason: AgentObservationReason? = nil,
        unread: Bool = false,
        sourceSlot: Int? = nil,
        supportsSelection: Bool = false,
        metadata: [String: AgentJSONValue] = [:]
    ) {
        self.source = source
        self.channel = channel
        self.provider = provider
        self.sessionID = sessionID
        self.taskID = taskID
        self.status = status
        self.title = title
        self.cwd = cwd
        self.timestamp = timestamp
        self.confidence = min(1, max(0, confidence))
        self.reason = reason
        self.unread = unread
        self.sourceSlot = sourceSlot
        self.supportsSelection = supportsSelection
        self.metadata = metadata
    }

    private enum CodingKeys: String, CodingKey {
        case source, channel, provider, sessionID, taskID, status, title, cwd
        case timestamp, confidence, reason, unread, sourceSlot, supportsSelection, metadata
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        source = try container.decode(AgentObservationSource.self, forKey: .source)
        channel = try container.decodeIfPresent(MonitorChannel.self, forKey: .channel) ?? .unknown
        provider = try container.decode(AgentProviderID.self, forKey: .provider)
        sessionID = try container.decode(String.self, forKey: .sessionID)
        taskID = try container.decodeIfPresent(String.self, forKey: .taskID)
        status = try container.decode(UnifiedAgentState.self, forKey: .status)
        title = try container.decodeIfPresent(String.self, forKey: .title)
        cwd = try container.decodeIfPresent(String.self, forKey: .cwd)
        timestamp = try container.decode(Date.self, forKey: .timestamp)
        confidence = min(1, max(0, try container.decodeIfPresent(Double.self, forKey: .confidence) ?? 1))
        reason = try container.decodeIfPresent(AgentObservationReason.self, forKey: .reason)
        unread = try container.decodeIfPresent(Bool.self, forKey: .unread) ?? false
        sourceSlot = try container.decodeIfPresent(Int.self, forKey: .sourceSlot)
        supportsSelection = try container.decodeIfPresent(Bool.self, forKey: .supportsSelection) ?? false
        metadata = try container.decodeIfPresent([String: AgentJSONValue].self, forKey: .metadata) ?? [:]
    }
}

public enum CodexMicroAdapter {
    /// Stable IDs can be supplied when a future Codex Micro schema exposes
    /// them. Without that mapping, slots intentionally remain distinct rather
    /// than being guessed from title or cwd.
    public static func adapt(
        _ snapshot: CodexMicroSnapshot,
        stableSessionIDs: [Int: String] = [:],
        timestamp: Date = Date()
    ) -> [UnifiedTaskObservation] {
        snapshot.slots.enumerated().compactMap { slot, state in
            guard state != .unassigned else { return nil }
            return UnifiedTaskObservation(
                source: .codexMicro,
                channel: .appServer,
                provider: .codex,
                sessionID: stableSessionIDs[slot] ?? "codex-micro-slot:\(slot)",
                status: state.unifiedState,
                timestamp: timestamp,
                confidence: 1,
                reason: reason(for: state),
                unread: state == .complete,
                sourceSlot: slot,
                supportsSelection: true
            )
        }
    }

    private static func reason(for state: CodexMicroSlotState) -> AgentObservationReason? {
        switch state {
        case .thinking: .working
        case .complete: .completed
        case .requiresInput: .permission
        case .error: .providerError
        case .idle: .sessionReady
        case .unassigned: nil
        }
    }
}

public enum CcamCodexAdapter {
    public static func adapt(_ session: CcamRawSession) -> UnifiedTaskObservation {
        let mapped = map(session)
        return UnifiedTaskObservation(
            source: .ccamCodex,
            channel: .api,
            provider: .codex,
            sessionID: session.sessionID,
            taskID: session.taskID,
            status: mapped.status,
            title: session.title,
            cwd: session.cwd,
            timestamp: session.updatedAt,
            confidence: mapped.confidence,
            reason: mapped.reason,
            unread: mapped.status == .complete,
            metadata: session.metadata
        )
    }

    private static func map(_ session: CcamRawSession) -> (
        status: UnifiedAgentState, confidence: Double, reason: AgentObservationReason?
    ) {
        switch session.status?.lowercased() {
        case "error": return (.error, 1, .providerError)
        case "abandoned": return (.error, 0.7, .providerError)
        case "completed": return (.complete, 0.9, .completed)
        default: break
        }
        switch session.awaitingReason?.lowercased() {
        case "stop": return (.complete, 0.95, .completed)
        case "session_start": return (.idle, 0.95, .sessionReady)
        case "interrupted": return (.complete, 0.75, .interrupted)
        case "notification":
            if isAutoReview(session.metadata) { return (.thinking, 0.98, .permission) }
            if hasExplicitHumanRequest(session.metadata) {
                return (.requiresInput, 0.98, permissionReason(session.metadata))
            }
            // CCAM's generic notification bucket is not sufficient evidence
            // that Codex is blocked on a person (especially in Auto Review).
            return (.thinking, 0.45, .unknownWaiting)
        case .some: return (.thinking, 0.4, .unknownWaiting)
        case nil: return (.thinking, 0.9, .working)
        }
    }

    private static func isAutoReview(_ metadata: [String: AgentJSONValue]) -> Bool {
        metadata.string("approvals_reviewer", "approval_reviewer") == "auto_review"
    }

    private static func hasExplicitHumanRequest(_ metadata: [String: AgentJSONValue]) -> Bool {
        if metadata.bool("requires_human_input", "human_review_required") == true { return true }
        if metadata.string("approvals_reviewer", "approval_reviewer") == "user" { return true }
        return ["permissionrequest", "askuserquestion", "human_permission"]
            .contains(metadata.string("notification_kind", "request_kind")?.lowercased())
    }

    private static func permissionReason(
        _ metadata: [String: AgentJSONValue]
    ) -> AgentObservationReason {
        metadata.string("notification_kind", "request_kind")?.lowercased() == "askuserquestion"
            ? .question : .permission
    }
}

public enum CcamClaudeCodeAdapter {
    public static func adapt(_ session: CcamRawSession) -> UnifiedTaskObservation {
        let mapped: (UnifiedAgentState, Double, AgentObservationReason?)
        switch session.status?.lowercased() {
        case "error": mapped = (.error, 1, .providerError)
        case "abandoned": mapped = (.error, 0.7, .providerError)
        case "completed": mapped = (.complete, 0.9, .completed)
        default:
            switch session.awaitingReason?.lowercased() {
            case "notification":
                let kind = session.metadata.string("notification_kind", "request_kind")?.lowercased()
                mapped = (.requiresInput, 0.98,
                          kind == "askuserquestion" ? .question : .permission)
            case "stop": mapped = (.complete, 0.98, .completed)
            case "session_start": mapped = (.idle, 0.95, .sessionReady)
            case "interrupted": mapped = (.complete, 0.75, .interrupted)
            case .some: mapped = (.idle, 0.5, .unknownWaiting)
            case nil: mapped = (.thinking, 0.95, .working)
            }
        }
        return UnifiedTaskObservation(
            source: .ccamClaudeCode,
            channel: .api,
            provider: .claudeCode,
            sessionID: session.sessionID,
            taskID: session.taskID,
            status: mapped.0,
            title: session.title,
            cwd: session.cwd,
            timestamp: session.updatedAt,
            confidence: mapped.1,
            reason: mapped.2,
            unread: mapped.0 == .complete,
            metadata: session.metadata
        )
    }
}

private extension Dictionary where Key == String, Value == AgentJSONValue {
    func string(_ keys: String...) -> String? {
        for key in keys {
            if let value = self[key]?.stringValue { return value }
            if case .object(let context)? = self["turn_context"],
               let value = context[key]?.stringValue { return value }
        }
        return nil
    }

    func bool(_ keys: String...) -> Bool? {
        for key in keys {
            if let value = self[key]?.boolValue { return value }
            if case .object(let context)? = self["turn_context"],
               let value = context[key]?.boolValue { return value }
        }
        return nil
    }
}
