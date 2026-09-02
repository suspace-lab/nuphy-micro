import Foundation
import Testing
@testable import AgentLightCore

private func nativeEvent(
    provider: AgentProviderID = .codex,
    name: String,
    raw: [String: AgentJSONValue] = [:]
) -> NativeHookEvent {
    NativeHookEvent(
        provider: provider,
        eventName: name,
        sessionID: "session-1",
        turnID: "turn-1",
        toolName: "Bash",
        cwd: "/project",
        timestamp: Date(timeIntervalSince1970: 100),
        raw: raw
    )
}

@Test("Native Codex hooks map the complete lifecycle")
func nativeCodexLifecycle() throws {
    #expect(NativeCodexAdapter.adapt(nativeEvent(name: "SessionStart"))?.status == .idle)
    #expect(NativeCodexAdapter.adapt(nativeEvent(name: "UserPromptSubmit"))?.status == .thinking)
    #expect(NativeCodexAdapter.adapt(nativeEvent(name: "PreToolUse"))?.status == .thinking)
    #expect(NativeCodexAdapter.adapt(nativeEvent(name: "PostToolUse"))?.status == .thinking)
    let complete = try #require(NativeCodexAdapter.adapt(nativeEvent(name: "Stop")))
    #expect(complete.status == .complete)
    #expect(complete.unread)
    #expect(complete.source == .nativeHooks)
    #expect(complete.channel == .hook)
    #expect(NativeCodexAdapter.adapt(nativeEvent(name: "SessionEnd"))?.status == .idle)
}

@Test("Native Codex distinguishes automatic and human approval routes")
func nativeCodexApprovalRoutes() throws {
    let human = try #require(NativeCodexAdapter.adapt(nativeEvent(
        name: "PermissionRequest",
        raw: [
            "approval_policy": .string("on-request"),
            "approvals_reviewer": .string("user"),
        ]
    )))
    #expect(human.status == .requiresInput)
    #expect(human.confidence == 1)

    for reviewer in ["auto_review", "guardian_subagent"] {
        let automatic = try #require(NativeCodexAdapter.adapt(nativeEvent(
            name: "PermissionRequest",
            raw: [
                "approval_policy": .string("on-request"),
                "approvals_reviewer": .string(reviewer),
            ]
        )))
        #expect(automatic.status == .thinking)
        #expect(automatic.confidence == 1)
    }
    #expect(NativeCodexAdapter.adapt(nativeEvent(
        name: "PermissionRequest", raw: ["permission_mode": .string("dontAsk")]
    ))?.status == .thinking)
}

@Test("Unknown Codex permission remains visible with lower confidence")
func nativeCodexUnknownApprovalIsConservative() throws {
    let observation = try #require(
        NativeCodexAdapter.adapt(nativeEvent(name: "PermissionRequest"))
    )
    #expect(observation.status == .requiresInput)
    #expect(observation.confidence == 0.7)
}

@Test("Native Claude hooks preserve question permission complete and error semantics")
func nativeClaudeLifecycle() {
    let provider = AgentProviderID.claudeCode
    #expect(NativeClaudeAdapter.adapt(nativeEvent(provider: provider, name: "SessionStart"))?.status == .idle)
    #expect(NativeClaudeAdapter.adapt(nativeEvent(provider: provider, name: "UserPromptSubmit"))?.status == .thinking)
    #expect(NativeClaudeAdapter.adapt(nativeEvent(provider: provider, name: "PreToolUse"))?.status == .thinking)
    let permission = NativeClaudeAdapter.adapt(nativeEvent(provider: provider, name: "PermissionRequest"))
    #expect(permission?.status == .requiresInput)
    #expect(permission?.reason == .permission)
    let question = NativeClaudeAdapter.adapt(nativeEvent(provider: provider, name: "AskUserQuestion"))
    #expect(question?.status == .requiresInput)
    #expect(question?.reason == .question)
    #expect(NativeClaudeAdapter.adapt(nativeEvent(provider: provider, name: "Stop"))?.status == .complete)
    #expect(NativeClaudeAdapter.adapt(nativeEvent(provider: provider, name: "PostToolUseFailure"))?.status == .error)
    #expect(NativeClaudeAdapter.adapt(nativeEvent(provider: provider, name: "SessionEnd"))?.status == .idle)
}

@Test("Native hook envelope preserves provider metadata without inferring state")
func nativeHookEnvelopeDecoding() throws {
    let data = Data(#"{"hook_event_name":"PreToolUse","session_id":"abc","turn_id":"turn","tool_name":"Bash","cwd":"/tmp","custom":{"x":1}}"#.utf8)
    let event = try NativeHookEnvelope.decode(provider: .codex, fallbackEventName: nil, payload: data)
    #expect(event.sessionID == "abc")
    #expect(event.eventName == "PreToolUse")
    #expect(event.raw["custom"] != nil)
}

@Test("Unified observations created before channel metadata remain decodable")
func legacyObservationDecodingDefaultsChannel() throws {
    let original = try #require(NativeCodexAdapter.adapt(nativeEvent(name: "PreToolUse")))
    let encoded = try JSONEncoder().encode(original)
    var object = try #require(JSONSerialization.jsonObject(with: encoded) as? [String: Any])
    object.removeValue(forKey: "channel")

    let legacyData = try JSONSerialization.data(withJSONObject: object)
    let decoded = try JSONDecoder().decode(UnifiedTaskObservation.self, from: legacyData)
    #expect(decoded.source == .nativeHooks)
    #expect(decoded.channel == .unknown)
    #expect(decoded.sessionID == original.sessionID)
}
