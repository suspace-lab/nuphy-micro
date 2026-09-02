import Foundation
import Testing
@testable import AgentLightCore

private actor RecordingAgentController: AgentController {
    private(set) var commands: [AgentCommand] = []
    let acceptedProvider: AgentProviderID

    init(acceptedProvider: AgentProviderID) {
        self.acceptedProvider = acceptedProvider
    }

    func canHandle(task: CanonicalAgentTask, command: AgentCommand) -> Bool {
        task.provider == acceptedProvider && command == .select
    }

    func execute(task: CanonicalAgentTask, command: AgentCommand) {
        commands.append(command)
    }
}

@Test("command router selects the controller for the canonical provider")
func commandRouterUsesCanonicalTask() async throws {
    let codex = RecordingAgentController(acceptedProvider: .codex)
    let claude = RecordingAgentController(acceptedProvider: .claudeCode)
    let router = AgentCommandRouter(controllers: [claude, codex])
    let observation = UnifiedTaskObservation(
        source: .codexMicro,
        provider: .codex,
        sessionID: "session",
        status: .idle
    )
    let task = CanonicalAgentTask(
        id: "codex:session",
        provider: .codex,
        sessionID: "session",
        taskID: nil,
        observations: [.codexMicro: observation],
        state: .idle,
        title: nil,
        cwd: nil,
        unread: false,
        authoritativeSource: .codexMicro,
        updatedAt: observation.timestamp,
        sourceSlot: 0,
        supportsSelection: true
    )

    try await router.route(.select, to: task)
    #expect(await codex.commands == [.select])
    #expect(await claude.commands.isEmpty)
}

@Test("command router rejects unsupported commands")
func commandRouterRejectsUnsupportedCommand() async {
    let router = AgentCommandRouter()
    let observation = UnifiedTaskObservation(
        source: .ccamClaudeCode,
        provider: .claudeCode,
        sessionID: "session",
        status: .thinking
    )
    let task = CanonicalAgentTask(
        id: "claude-code:session",
        provider: .claudeCode,
        sessionID: "session",
        taskID: nil,
        observations: [.ccamClaudeCode: observation],
        state: .thinking,
        title: nil,
        cwd: nil,
        unread: false,
        authoritativeSource: .ccamClaudeCode,
        updatedAt: observation.timestamp,
        sourceSlot: nil,
        supportsSelection: false
    )
    await #expect(throws: AgentCommandRouterError.unsupported) {
        try await router.route(.approve, to: task)
    }
}
