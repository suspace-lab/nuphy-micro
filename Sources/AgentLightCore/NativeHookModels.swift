import Foundation

public struct NativeHookEvent: Codable, Equatable, Sendable {
    public let source: AgentObservationSource
    public let provider: AgentProviderID
    public let eventName: String
    public let sessionID: String
    public let turnID: String?
    public let toolName: String?
    public let cwd: String?
    public let timestamp: Date
    public let raw: [String: AgentJSONValue]

    public init(
        provider: AgentProviderID,
        eventName: String,
        sessionID: String,
        turnID: String? = nil,
        toolName: String? = nil,
        cwd: String? = nil,
        timestamp: Date = Date(),
        raw: [String: AgentJSONValue] = [:]
    ) {
        source = .nativeHooks
        self.provider = provider
        self.eventName = eventName
        self.sessionID = sessionID
        self.turnID = turnID
        self.toolName = toolName
        self.cwd = cwd
        self.timestamp = timestamp
        self.raw = raw
    }

    enum CodingKeys: String, CodingKey {
        case source, provider, raw
        case eventName = "hook_event_name"
        case sessionID = "session_id"
        case turnID = "turn_id"
        case toolName = "tool_name"
        case cwd, timestamp
    }
}

public enum NativeHookEnvelope {
    public static func decode(
        provider: AgentProviderID,
        fallbackEventName: String?,
        payload: Data,
        now: Date = Date()
    ) throws -> NativeHookEvent {
        guard let object = try JSONSerialization.jsonObject(with: payload) as? [String: Any],
              JSONSerialization.isValidJSONObject(object),
              let sessionID = string(object, "session_id", "sessionId", "conversation_id", "conversationId"),
              !sessionID.isEmpty,
              let eventName = string(object, "hook_event_name", "hookEventName") ?? fallbackEventName,
              !eventName.isEmpty
        else { throw HookEventError.invalidPayload }

        let rawData = try JSONSerialization.data(withJSONObject: object)
        let raw = try JSONDecoder().decode([String: AgentJSONValue].self, from: rawData)
        let milliseconds = number(object, "timestamp")
        let timestamp = milliseconds.map {
            Date(timeIntervalSince1970: $0 > 10_000_000_000 ? $0 / 1_000 : $0)
        } ?? now
        return NativeHookEvent(
            provider: provider,
            eventName: eventName,
            sessionID: sessionID,
            turnID: string(object, "turn_id", "turnId"),
            toolName: string(object, "tool_name", "toolName"),
            cwd: string(object, "cwd"),
            timestamp: timestamp,
            raw: raw
        )
    }

    private static func string(_ object: [String: Any], _ keys: String...) -> String? {
        for key in keys where object[key] is String { return object[key] as? String }
        return nil
    }

    private static func number(_ object: [String: Any], _ key: String) -> Double? {
        (object[key] as? NSNumber)?.doubleValue
    }
}

public enum NativeCodexAdapter {
    public static func adapt(_ event: NativeHookEvent) -> UnifiedTaskObservation? {
        guard event.provider == .codex else { return nil }
        let mapped: (UnifiedAgentState, Double, AgentObservationReason?)
        switch event.eventName {
        case "SessionStart": mapped = (.idle, 1, .sessionReady)
        case "UserPromptSubmit", "PreToolUse", "PostToolUse", "SubagentStart", "SubagentStop":
            mapped = (.thinking, 1, .working)
        case "PermissionRequest":
            if suppressCodexPermission(event) {
                mapped = (.thinking, 1, .permission)
            } else {
                mapped = (.requiresInput, explicitHumanRequest(event.raw) ? 1 : 0.7, .permission)
            }
        case "Stop": mapped = (.complete, 1, .completed)
        case "SessionEnd": mapped = (.idle, 1, .sessionReady)
        case "PostToolUseFailure", "Error": mapped = (.error, 1, .providerError)
        default: return nil
        }
        return observation(event, mapped)
    }

    private static func suppressCodexPermission(_ event: NativeHookEvent) -> Bool {
        let mode = event.raw.string("permission_mode", "permissionMode")?.lowercased()
        if mode == "dontask" || mode == "bypasspermissions" { return true }
        guard let data = try? JSONEncoder().encode(event.raw) else { return false }
        return CodexPermissionRequestFilter.shouldSuppress(payload: data)
    }

    private static func explicitHumanRequest(_ raw: [String: AgentJSONValue]) -> Bool {
        let reviewer = raw.string("approvals_reviewer", "approvalsReviewer")?.lowercased()
        return reviewer == "user" || raw.bool("requires_human_input") == true
    }
}

public enum NativeClaudeAdapter {
    public static func adapt(_ event: NativeHookEvent) -> UnifiedTaskObservation? {
        guard event.provider == .claudeCode else { return nil }
        let kind = event.raw.string("notification_type", "notificationType")?.lowercased()
            ?? event.toolName?.lowercased()
        let mapped: (UnifiedAgentState, Double, AgentObservationReason?)
        switch event.eventName {
        case "SessionStart": mapped = (.idle, 1, .sessionReady)
        case "UserPromptSubmit", "PreToolUse", "PostToolUse", "SubagentStart", "SubagentStop":
            mapped = (.thinking, 1, .working)
        case "PermissionRequest": mapped = (.requiresInput, 1, .permission)
        case "AskUserQuestion": mapped = (.requiresInput, 1, .question)
        case "Notification" where kind == "agent_needs_input" || kind == "elicitation_dialog":
            mapped = (.requiresInput, 1, kind == "elicitation_dialog" ? .question : .permission)
        case "Stop": mapped = (.complete, 1, .completed)
        case "PostToolUseFailure", "StopFailure", "Error": mapped = (.error, 1, .providerError)
        case "SessionEnd": mapped = (.idle, 1, .sessionReady)
        default: return nil
        }
        return observation(event, mapped)
    }
}

private func observation(
    _ event: NativeHookEvent,
    _ mapped: (UnifiedAgentState, Double, AgentObservationReason?)
) -> UnifiedTaskObservation {
    var metadata: [String: AgentJSONValue] = [
        "hook_event_name": .string(event.eventName),
    ]
    if let turnID = event.turnID { metadata["turn_id"] = .string(turnID) }
    if let toolName = event.toolName { metadata["tool_name"] = .string(toolName) }
    for key in [
        "permission_mode", "approvals_reviewer", "approval_policy",
        "notification_type", "requires_human_input",
        "host_bundle_id", "terminal_tty",
    ] where event.raw[key] != nil {
        metadata[key] = event.raw[key]
    }
    return UnifiedTaskObservation(
        source: .nativeHooks,
        channel: .hook,
        provider: event.provider,
        sessionID: event.sessionID,
        status: mapped.0,
        title: event.raw.string("session_title", "thread_name", "title"),
        cwd: event.cwd,
        timestamp: event.timestamp,
        confidence: mapped.1,
        reason: mapped.2,
        unread: mapped.0 == .complete,
        metadata: metadata
    )
}

private extension Dictionary where Key == String, Value == AgentJSONValue {
    func string(_ keys: String...) -> String? {
        for key in keys {
            if let value = self[key]?.stringValue { return value }
            if case .object(let context)? = self["approval_context"],
               let value = context[key]?.stringValue { return value }
        }
        return nil
    }

    func bool(_ keys: String...) -> Bool? {
        for key in keys where self[key]?.boolValue != nil { return self[key]?.boolValue }
        return nil
    }
}
