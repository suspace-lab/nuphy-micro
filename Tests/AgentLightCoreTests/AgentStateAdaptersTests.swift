import Foundation
import Testing
@testable import AgentLightCore

private let adapterDate = Date(timeIntervalSince1970: 100)

private func ccam(
    provider: String = "codex",
    status: String = "active",
    awaiting: String? = nil,
    metadata: [String: AgentJSONValue] = [:]
) -> CcamRawSession {
    CcamRawSession(
        provider: provider,
        sessionID: "session-1",
        status: status,
        awaitingReason: awaiting,
        cwd: "/project",
        title: "Task",
        updatedAt: adapterDate,
        metadata: metadata
    )
}

@Test("Codex Micro adapter preserves all assigned six-state semantics")
func codexMicroAdapterStates() throws {
    let snapshot = try CodexMicroSnapshot(
        generation: 1,
        slots: [.thinking, .complete, .requiresInput, .error, .idle, .unassigned]
    )
    let observations = CodexMicroAdapter.adapt(snapshot, timestamp: adapterDate)
    #expect(observations.map(\.status) == [
        .thinking, .complete, .requiresInput, .error, .idle,
    ])
    #expect(observations.map(\.sourceSlot) == [0, 1, 2, 3, 4])
}

@Test("CCAM Codex maps lifecycle and does not mistake auto review for human input")
func ccamCodexAdapterStates() {
    #expect(CcamCodexAdapter.adapt(ccam()).status == .thinking)
    #expect(CcamCodexAdapter.adapt(ccam(awaiting: "stop")).status == .complete)
    #expect(CcamCodexAdapter.adapt(ccam(awaiting: "session_start")).status == .idle)
    #expect(CcamCodexAdapter.adapt(ccam(status: "error")).status == .error)
    #expect(CcamCodexAdapter.adapt(ccam(
        awaiting: "notification",
        metadata: ["approvals_reviewer": .string("auto_review")]
    )).status == .thinking)
    let human = CcamCodexAdapter.adapt(ccam(
        awaiting: "notification",
        metadata: ["approvals_reviewer": .string("user")]
    ))
    #expect(human.status == .requiresInput)
    #expect(human.reason == .permission)
}

@Test("CCAM Codex generic notification stays low-confidence thinking")
func ccamCodexGenericWaitingIsNotAttention() {
    let observation = CcamCodexAdapter.adapt(ccam(awaiting: "notification"))
    #expect(observation.status == .thinking)
    #expect(observation.confidence < 0.5)
}

@Test("CCAM Claude maps questions permissions stop error and idle")
func ccamClaudeAdapterStates() {
    #expect(CcamClaudeCodeAdapter.adapt(ccam(provider: "claude")).status == .thinking)
    let question = CcamClaudeCodeAdapter.adapt(ccam(
        provider: "claude",
        awaiting: "notification",
        metadata: ["notification_kind": .string("AskUserQuestion")]
    ))
    #expect(question.status == .requiresInput)
    #expect(question.reason == .question)
    #expect(CcamClaudeCodeAdapter.adapt(ccam(
        provider: "claude", awaiting: "notification"
    )).reason == .permission)
    #expect(CcamClaudeCodeAdapter.adapt(ccam(
        provider: "claude", awaiting: "stop"
    )).status == .complete)
    #expect(CcamClaudeCodeAdapter.adapt(ccam(
        provider: "claude", status: "error"
    )).status == .error)
    #expect(CcamClaudeCodeAdapter.adapt(ccam(
        provider: "claude", awaiting: "session_start"
    )).status == .idle)
}

@Test("CCAM REST rows decode snake-case dates and JSON-string metadata")
func ccamRestRowDecoding() throws {
    let data = Data(#"""
    {
      "sessions": [{
        "id": "codex-123", "provider": "codex", "status": "active",
        "name": "Build", "cwd": "/tmp/project",
        "updated_at": "2026-08-31T12:34:56.123Z",
        "awaiting_input_since": "2026-08-31T12:34:55.000Z",
        "awaiting_reason": "notification",
        "metadata": "{\"approvals_reviewer\":\"auto_review\"}"
      }], "limit": 200, "offset": 0, "total": 1
    }
    """#.utf8)
    let page = try JSONDecoder().decode(CcamSessionPage.self, from: data)
    let session = try #require(page.sessions.first)
    #expect(session.sessionID == "codex-123")
    #expect(session.updatedAt != .distantPast)
    let reviewer = AgentJSONValue.string("auto_review")
    #expect(session.metadata["approvals_reviewer"] == reviewer)
    #expect(CcamCodexAdapter.adapt(session).status == .thinking)
}
