import Foundation
import Testing
@testable import AgentLightCore

@Test("CodeIsland webhook decodes its normalized external envelope")
func codeIslandEnvelopeDecodes() throws {
    let payload = Data(#"{"event":"PreToolUse","raw_event":"pre_tool_use","session_id":"codex-1","source":"codex","cwd":"/project","tool_name":"Bash","timestamp":"2026-09-01T12:00:00.000Z","raw":{"turn_id":"turn-1"}}"#.utf8)
    let event = try CodeIslandWebhookEvent.decode(payload)
    #expect(event.provider == .codex)
    #expect(event.eventName == "PreToolUse")
    #expect(event.sessionID == "codex-1")
    #expect(event.raw["turn_id"]?.stringValue == "turn-1")
}

@Test("CodeIsland adapter preserves Codex Auto Review semantics")
func codeIslandCodexAutoReview() throws {
    let payload = Data(#"{"event":"PermissionRequest","session_id":"codex-1","source":"codex","cwd":"/project","tool_name":"Bash","timestamp":"2026-09-01T12:00:00Z","raw":{"approval_policy":"on-request","approvals_reviewer":"auto_review"}}"#.utf8)
    let observation = try #require(CodeIslandAdapter.adapt(
        try CodeIslandWebhookEvent.decode(payload)
    ))
    #expect(observation.source == .codeIsland)
    #expect(observation.channel == .api)
    #expect(observation.status == .thinking)
    #expect(observation.metadata["codeisland_source"]?.stringValue == "codex")
}

@Test("CodeIsland adapter preserves Claude question semantics")
func codeIslandClaudeQuestion() throws {
    let payload = Data(#"{"event":"AskUserQuestion","session_id":"claude-1","source":"claude","cwd":"/project","tool_name":"AskUserQuestion","timestamp":"2026-09-01T12:00:00Z","raw":{}}"#.utf8)
    let observation = try #require(CodeIslandAdapter.adapt(
        try CodeIslandWebhookEvent.decode(payload)
    ))
    #expect(observation.provider == .claudeCode)
    #expect(observation.status == .requiresInput)
    #expect(observation.reason == .question)
}

@Test("CodeIsland webhook rejects incomplete envelopes")
func codeIslandEnvelopeRejectsMalformedInput() {
    #expect(throws: HookEventError.self) {
        try CodeIslandWebhookEvent.decode(Data(#"{"event":"Stop","source":"codex"}"#.utf8))
    }
}
