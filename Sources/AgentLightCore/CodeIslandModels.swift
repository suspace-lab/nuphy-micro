import Foundation

/// The stable envelope emitted by CodeIsland's optional webhook integration.
/// CodeIsland remains the owner of hooks and session discovery; NuphyMicro only
/// consumes the normalized event stream when the user points the webhook here.
public struct CodeIslandWebhookEvent: Equatable, Sendable {
    public let provider: AgentProviderID
    public let sourceName: String
    public let eventName: String
    public let sessionID: String
    public let toolName: String?
    public let cwd: String?
    public let timestamp: Date
    public let raw: [String: AgentJSONValue]

    public static func decode(_ payload: Data, now: Date = Date()) throws -> Self {
        guard let object = try JSONSerialization.jsonObject(with: payload) as? [String: Any],
              let eventName = nonempty(object["event"] as? String),
              let sessionID = nonempty(object["session_id"] as? String),
              let sourceName = nonempty(object["source"] as? String)
        else { throw HookEventError.invalidPayload }

        let normalizedSource = sourceName.lowercased()
        let provider: AgentProviderID = switch normalizedSource {
        case "codex": .codex
        case "claude", "claude-code", "claudecode": .claudeCode
        default: .init(rawValue: normalizedSource)
        }
        let rawObject = object["raw"] as? [String: Any] ?? [:]
        guard JSONSerialization.isValidJSONObject(rawObject) else {
            throw HookEventError.invalidPayload
        }
        let rawData = try JSONSerialization.data(withJSONObject: rawObject)
        let raw = try JSONDecoder().decode([String: AgentJSONValue].self, from: rawData)
        let timestamp = (object["timestamp"] as? String).flatMap(parseDate) ?? now
        return Self(
            provider: provider,
            sourceName: normalizedSource,
            eventName: eventName,
            sessionID: sessionID,
            toolName: nonempty(object["tool_name"] as? String),
            cwd: nonempty(object["cwd"] as? String),
            timestamp: timestamp,
            raw: raw
        )
    }

    private static func nonempty(_ value: String?) -> String? {
        guard let trimmed = value?.trimmingCharacters(in: .whitespacesAndNewlines),
              !trimmed.isEmpty else { return nil }
        return trimmed
    }

    private static func parseDate(_ value: String) -> Date? {
        let fractional = ISO8601DateFormatter()
        fractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return fractional.date(from: value) ?? ISO8601DateFormatter().date(from: value)
    }
}

public enum CodeIslandAdapter {
    public static func adapt(_ event: CodeIslandWebhookEvent) -> UnifiedTaskObservation? {
        let native = NativeHookEvent(
            provider: event.provider,
            eventName: event.eventName,
            sessionID: event.sessionID,
            turnID: event.raw["turn_id"]?.stringValue,
            toolName: event.toolName,
            cwd: event.cwd,
            timestamp: event.timestamp,
            raw: event.raw
        )
        let mapped: UnifiedTaskObservation?
        switch event.provider {
        case .codex: mapped = NativeCodexAdapter.adapt(native)
        case .claudeCode: mapped = NativeClaudeAdapter.adapt(native)
        default: mapped = adaptGeneric(native)
        }
        guard let mapped else { return nil }
        var metadata = mapped.metadata
        metadata["codeisland_source"] = .string(event.sourceName)
        return UnifiedTaskObservation(
            source: .codeIsland,
            channel: .api,
            provider: mapped.provider,
            sessionID: mapped.sessionID,
            taskID: mapped.taskID,
            status: mapped.status,
            title: mapped.title,
            cwd: mapped.cwd,
            timestamp: mapped.timestamp,
            confidence: mapped.confidence,
            reason: mapped.reason,
            unread: mapped.unread,
            sourceSlot: mapped.sourceSlot,
            supportsSelection: false,
            metadata: metadata
        )
    }

    private static func adaptGeneric(_ event: NativeHookEvent) -> UnifiedTaskObservation? {
        let mapped: (UnifiedAgentState, AgentObservationReason?)
        switch event.eventName {
        case "SessionStart", "SessionResume": mapped = (.idle, .sessionReady)
        case "UserPromptSubmit", "PreToolUse", "PostToolUse", "SubagentStart", "SubagentStop":
            mapped = (.thinking, .working)
        case "PermissionRequest": mapped = (.requiresInput, .permission)
        case "AskUserQuestion": mapped = (.requiresInput, .question)
        case "Stop", "TaskComplete": mapped = (.complete, .completed)
        case "SessionEnd": mapped = (.idle, .sessionReady)
        case "PostToolUseFailure", "StopFailure", "Error", "TaskCancel":
            mapped = (.error, .providerError)
        default: return nil
        }
        return UnifiedTaskObservation(
            source: .codeIsland,
            channel: .api,
            provider: event.provider,
            sessionID: event.sessionID,
            status: mapped.0,
            cwd: event.cwd,
            timestamp: event.timestamp,
            confidence: 1,
            reason: mapped.1,
            unread: mapped.0 == .complete,
            metadata: ["hook_event_name": .string(event.eventName)]
        )
    }
}
