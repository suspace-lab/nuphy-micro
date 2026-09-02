import Foundation
import Testing
@testable import AgentLightCore

@Test("Grok Build accepts its camel-case hook payload")
func grokBuildCamelCasePayload() throws {
    let payload = Data(#"{"sessionId":"grok-session","hookEventName":"UserPromptSubmit"}"#.utf8)
    let mapped = try HookEventMapper.map(
        provider: .grokBuild,
        eventName: "UserPromptSubmit",
        payload: payload
    )
    let event = try #require(mapped)
    #expect(event.sessionID == "grok-session")
    #expect(event.status == .working)
}

@Test("Codex lifecycle hooks map to shared Agent Light states")
func codexHookMapping() throws {
    let payload = Data(#"{"session_id":"codex-1"}"#.utf8)

    #expect(try HookEventMapper.map(provider: .codex, eventName: "UserPromptSubmit", payload: payload)?.status == .working)
    #expect(try HookEventMapper.map(provider: .codex, eventName: "PermissionRequest", payload: payload)?.status == .waiting)
    #expect(try HookEventMapper.map(provider: .codex, eventName: "PostToolUse", payload: payload)?.status == .working)
    #expect(try HookEventMapper.map(provider: .codex, eventName: "Stop", payload: payload)?.status == .complete)
}

@Test("Codex suppresses permission waiting when the current turn uses Auto Review")
func codexAutoReviewPermission() throws {
    let directory = FileManager.default.temporaryDirectory
        .appending(path: UUID().uuidString, directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    let rollout = directory.appending(path: "rollout.jsonl")
    let content = """
    {"type":"turn_context","payload":{"turn_id":"old-turn","approval_policy":"on-request","approvals_reviewer":"user"}}
    {"type":"turn_context","payload":{"turn_id":"current-turn","approval_policy":"on-request","approvals_reviewer":"auto_review"}}
    """
    try Data(content.utf8).write(to: rollout)
    let payload = try JSONSerialization.data(withJSONObject: [
        "session_id": "codex-auto",
        "turn_id": "current-turn",
        "transcript_path": rollout.path,
    ])

    #expect(try HookEventMapper.map(
        provider: .codex,
        eventName: "PermissionRequest",
        payload: payload
    ) == nil)
}

@Test("Codex keeps interactive and unknown permission requests visible")
func codexInteractivePermission() throws {
    let directory = FileManager.default.temporaryDirectory
        .appending(path: UUID().uuidString, directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    let rollout = directory.appending(path: "rollout.jsonl")
    let content = """
    {"type":"turn_context","payload":{"turn_id":"interactive","approval_policy":"on-request","approvals_reviewer":"user"}}
    {"type":"turn_context","payload":{"turn_id":"other-turn","approval_policy":"on-request","approvals_reviewer":"auto_review"}}
    {"type":"turn_context","payload":{"turn_id":"incomplete"
    """
    try Data(content.utf8).write(to: rollout)

    for turnID in ["interactive", "missing"] {
        let payload = try JSONSerialization.data(withJSONObject: [
            "session_id": "codex-user",
            "turn_id": turnID,
            "transcript_path": rollout.path,
        ])
        #expect(try HookEventMapper.map(
            provider: .codex,
            eventName: "PermissionRequest",
            payload: payload
        )?.status == .waiting)
    }
}

@Test("Codex recognizes explicit hook approval routes and full access")
func codexExplicitPermissionRoutes() throws {
    let autoReview = Data(#"{"session_id":"auto","approval_context":{"approval_policy":"on-request","approvals_reviewer":"guardian_subagent"}}"#.utf8)
    let fullAccess = Data(#"{"session_id":"full","approval_policy":"never"}"#.utf8)
    let humanReview = Data(#"{"session_id":"human","approval_policy":"on-request","approvals_reviewer":"user"}"#.utf8)
    let incomplete = Data(#"{"session_id":"unknown","approvals_reviewer":"auto_review"}"#.utf8)

    #expect(try HookEventMapper.map(provider: .codex, eventName: "PermissionRequest", payload: autoReview) == nil)
    #expect(try HookEventMapper.map(provider: .codex, eventName: "PermissionRequest", payload: fullAccess) == nil)
    #expect(try HookEventMapper.map(provider: .codex, eventName: "PermissionRequest", payload: humanReview)?.status == .waiting)
    #expect(try HookEventMapper.map(provider: .codex, eventName: "PermissionRequest", payload: incomplete)?.status == .waiting)
}

@Test("Codex falls back to the full rollout when the current turn context is outside the tail")
func codexLargeRolloutFallback() throws {
    let directory = FileManager.default.temporaryDirectory
        .appending(path: UUID().uuidString, directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    let rollout = directory.appending(path: "rollout.jsonl")
    var content = """
    {"type":"turn_context","payload":{"turn_id":"resumed-turn","approval_policy":"on-request","approvals_reviewer":"auto_review"}}

    """
    content += String(repeating: #"{"type":"event_msg","payload":{"message":"padding"}}"# + "\n", count: 7_000)
    try Data(content.utf8).write(to: rollout)
    let payload = try JSONSerialization.data(withJSONObject: [
        "session_id": "codex-resumed",
        "turn_id": "resumed-turn",
        "transcript_path": rollout.path,
    ])

    #expect(try HookEventMapper.map(
        provider: .codex,
        eventName: "PermissionRequest",
        payload: payload
    ) == nil)
}

@Test("Claude only treats notifications that need user input as waiting")
func claudeHookMapping() throws {
    let needsInput = Data(#"{"session_id":"claude-1","notification_type":"agent_needs_input"}"#.utf8)
    let authSuccess = Data(#"{"session_id":"claude-1","notification_type":"auth_success"}"#.utf8)
    let payload = Data(#"{"session_id":"claude-1"}"#.utf8)

    #expect(try HookEventMapper.map(provider: .claudeCode, eventName: "Notification", payload: needsInput)?.status == .waiting)
    #expect(try HookEventMapper.map(provider: .claudeCode, eventName: "Notification", payload: authSuccess) == nil)
    #expect(try HookEventMapper.map(provider: .claudeCode, eventName: "PostToolUse", payload: payload)?.status == .working)
    #expect(try HookEventMapper.map(provider: .claudeCode, eventName: "SessionEnd", payload: payload)?.status == .idle)
}

@Test("Antigravity camel-case hooks preserve active work and completion")
func antigravityHookMapping() throws {
    let invocation = Data(#"{"conversationId":"agy-1"}"#.utf8)
    let activeStop = Data(#"{"conversationId":"agy-1","fullyIdle":false,"terminationReason":"model_stop","error":""}"#.utf8)
    let completeStop = Data(#"{"conversationId":"agy-1","fullyIdle":true,"terminationReason":"model_stop","error":""}"#.utf8)
    let errorStop = Data(#"{"conversationId":"agy-1","fullyIdle":true,"terminationReason":"error","error":"boom"}"#.utf8)

    #expect(try HookEventMapper.map(provider: .antigravity, eventName: "PreInvocation", payload: invocation)?.status == .working)
    #expect(try HookEventMapper.map(provider: .antigravity, eventName: "Stop", payload: activeStop)?.status == .working)
    #expect(try HookEventMapper.map(provider: .antigravity, eventName: "Stop", payload: completeStop)?.status == .complete)
    #expect(try HookEventMapper.map(provider: .antigravity, eventName: "Stop", payload: errorStop)?.status == .error)
}

@Test("Antigravity hooks return non-invasive responses required by Google")
func antigravityHookResponses() throws {
    let invocation = try #require(HookEventMapper.response(provider: .antigravity, eventName: "PreInvocation"))
    let stop = try #require(HookEventMapper.response(provider: .antigravity, eventName: "Stop"))

    #expect(try JSONSerialization.jsonObject(with: invocation) as? [String: String] == [:])
    #expect((try JSONSerialization.jsonObject(with: stop) as? [String: String])?["decision"] == "stop")
    #expect(HookEventMapper.response(provider: .codex, eventName: "Stop") == nil)
}

@Test("unknown hooks are ignored and malformed payloads are rejected")
func unknownAndMalformedHooks() throws {
    let payload = Data(#"{"session_id":"one"}"#.utf8)
    #expect(try HookEventMapper.map(provider: .codex, eventName: "Unrelated", payload: payload) == nil)
    #expect(throws: HookEventError.invalidPayload) {
        try HookEventMapper.map(provider: .codex, eventName: "Stop", payload: Data("{}".utf8))
    }
}
