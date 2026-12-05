import Testing
import AgentLightCore
@testable import AgentLightApp

@MainActor
@Test("source order includes every compatible source for each Agent")
func monitoringSourceOrdersIncludeAllCompatibleSources() {
    let order = AppModel.monitoringSourceOrders(for: [.codeIsland, .codexMicro, .nativeHooks, .externalCCAM])
    #expect(order[.codex] == [.codeIsland, .codexMicro, .nativeHooks, .ccamCodex])
    #expect(order[.claudeCode] == [.codeIsland, .nativeHooks, .ccamClaudeCode])
}

@Test("an absent winner never marks an incompatible Agent as selected")
func sourceBadgesRequireACompatibleActualWinner() {
    #expect(MonitoringSourcePriorityItem.codexMicro.adoptedProviders(in: [:]).isEmpty)
    #expect(MonitoringSourcePriorityItem.codexMicro.adoptedProviders(in: [.codex: .nativeHooks]).isEmpty)
    #expect(MonitoringSourcePriorityItem.nativeHooks.adoptedProviders(in: [
        .codex: .nativeHooks, .claudeCode: .nativeHooks
    ]) == [.codex, .claudeCode])
}
