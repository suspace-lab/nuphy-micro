import Foundation
import Testing
@testable import AgentLightCore

private let aggregationPolicies: [AgentObservationSource: AgentSourcePolicy] = [
    .nativeHooks: .init(source: .nativeHooks, expireAfter: 100),
    .codexMicro: .init(source: .codexMicro, expireAfter: 100),
    .ccamCodex: .init(source: .ccamCodex, expireAfter: 100),
    .ccamClaudeCode: .init(
        source: .ccamClaudeCode, expireAfter: 100
    ),
    .codeIsland: .init(source: .codeIsland, expireAfter: 100),
]

private func observation(
    source: AgentObservationSource,
    provider: AgentProviderID = .codex,
    sessionID: String = "same",
    status: UnifiedAgentState,
    time: TimeInterval,
    confidence: Double = 1,
    cwd: String? = nil,
    unread: Bool = false
) -> UnifiedTaskObservation {
    UnifiedTaskObservation(
        source: source,
        provider: provider,
        sessionID: sessionID,
        status: status,
        cwd: cwd,
        timestamp: Date(timeIntervalSince1970: time),
        confidence: confidence,
        reason: status == .requiresInput ? .permission : nil,
        unread: unread
    )
}

@Test("CodeIsland can be the independently selected source for each provider")
func codeIslandCanBeSelectedPerProvider() {
    var aggregator = AgentStateAggregator(
        policies: aggregationPolicies,
        activeSources: [.codex: .codeIsland, .claudeCode: .nativeHooks]
    )
    aggregator.ingestSnapshot(source: .codeIsland, observations: [
        observation(source: .codeIsland, sessionID: "ci-codex", status: .complete, time: 100),
        observation(
            source: .codeIsland, provider: .claudeCode, sessionID: "ci-claude",
            status: .requiresInput, time: 101
        ),
    ])
    aggregator.ingestSnapshot(source: .nativeHooks, observations: [
        observation(
            source: .nativeHooks, provider: .claudeCode, sessionID: "native-claude",
            status: .thinking, time: 102
        ),
    ])
    let tasks = aggregator.tasks(now: Date(timeIntervalSince1970: 103))
    #expect(tasks.count == 2)
    #expect(tasks.contains { $0.sessionID == "ci-codex" && $0.authoritativeSource == .codeIsland })
    #expect(tasks.contains { $0.sessionID == "native-claude" && $0.authoritativeSource == .nativeHooks })
    #expect(!tasks.contains { $0.sessionID == "ci-claude" })
}

@Test("Codex emits tasks only from its active monitoring source")
func aggregationFiltersInactiveCodexSources() {
    var aggregator = AgentStateAggregator(
        policies: aggregationPolicies,
        activeSources: [.codex: .codexMicro]
    )
    aggregator.ingestSnapshot(source: .nativeHooks, observations: [
        observation(source: .nativeHooks, sessionID: "native", status: .thinking, time: 101),
    ])
    aggregator.ingestSnapshot(source: .codexMicro, observations: [
        observation(source: .codexMicro, sessionID: "slot-0", status: .thinking, time: 100),
    ])
    aggregator.ingestSnapshot(source: .ccamCodex, observations: [
        observation(source: .ccamCodex, sessionID: "ccam", status: .complete, time: 102),
    ])
    let tasks = aggregator.tasks(now: Date(timeIntervalSince1970: 103))
    #expect(tasks.count == 1)
    #expect(tasks[0].sessionID == "slot-0")
    #expect(tasks[0].observations.count == 1)
    #expect(tasks[0].authoritativeSource == .codexMicro)
}

@Test("different providers select independent monitoring sources")
func providersSelectIndependentSources() {
    var aggregator = AgentStateAggregator(
        policies: aggregationPolicies,
        activeSources: [.codex: .codexMicro, .claudeCode: .nativeHooks]
    )
    aggregator.ingestSnapshot(source: .codexMicro, observations: [
        observation(source: .codexMicro, sessionID: "codex", status: .thinking, time: 100),
    ])
    aggregator.ingestSnapshot(source: .nativeHooks, observations: [
        observation(
            source: .nativeHooks, provider: .claudeCode, sessionID: "claude",
            status: .requiresInput,
            time: 112, confidence: 1
        ),
    ])
    let tasks = aggregator.tasks(now: Date(timeIntervalSince1970: 113))
    #expect(tasks.count == 2)
    #expect(tasks.contains { $0.provider == .codex && $0.authoritativeSource == .codexMicro })
    #expect(tasks.contains { $0.provider == .claudeCode && $0.authoritativeSource == .nativeHooks })
}

@Test("switching active source immediately uses its retained snapshot")
func activeSourceSwitchUsesRetainedSnapshot() {
    var aggregator = AgentStateAggregator(
        policies: aggregationPolicies,
        activeSources: [.codex: .nativeHooks]
    )
    aggregator.ingestSnapshot(source: .nativeHooks, observations: [
        observation(source: .nativeHooks, status: .thinking, time: 100),
    ])
    aggregator.ingestSnapshot(source: .ccamCodex, observations: [
        observation(source: .ccamCodex, status: .complete, time: 112),
    ])
    #expect(aggregator.tasks(now: Date(timeIntervalSince1970: 113))[0].authoritativeSource == .nativeHooks)
    aggregator.setActiveSource(.ccamCodex, for: .codex)
    let switched = aggregator.tasks(now: Date(timeIntervalSince1970: 113))[0]
    #expect(switched.state == .complete)
    #expect(switched.authoritativeSource == .ccamCodex)
}

@Test("inactive source metadata cannot leak into selected source tasks")
func inactiveSourceFieldsAreFiltered() {
    var aggregator = AgentStateAggregator(
        policies: aggregationPolicies,
        activeSources: [.codex: .codexMicro]
    )
    aggregator.ingestSnapshot(source: .codexMicro, observations: [
        observation(source: .codexMicro, status: .thinking, time: 100),
    ])
    aggregator.ingestSnapshot(source: .ccamCodex, observations: [
        observation(source: .ccamCodex, status: .complete, time: 101, cwd: "/project"),
    ])
    let tasks = aggregator.tasks(now: Date(timeIntervalSince1970: 102))
    #expect(tasks.count == 1)
    #expect(tasks[0].state == .thinking)
    #expect(tasks[0].authoritativeSource == .codexMicro)
    #expect(tasks[0].cwd == nil)
    #expect(tasks[0].observations.count == 1)
}

@Test("selected source does not silently fall back to another source")
func selectedSourceDoesNotFallback() {
    var aggregator = AgentStateAggregator(
        policies: aggregationPolicies,
        activeSources: [.codex: .codexMicro]
    )
    aggregator.ingestSnapshot(source: .codexMicro, observations: [
        observation(source: .codexMicro, status: .thinking, time: 100),
    ])
    aggregator.ingestSnapshot(source: .ccamCodex, observations: [
        observation(source: .ccamCodex, status: .complete, time: 112),
    ])
    let task = aggregator.tasks(now: Date(timeIntervalSince1970: 113))[0]
    #expect(task.state == .thinking)
    #expect(task.authoritativeSource == .codexMicro)
}

@Test("newer low confidence CCAM cannot override fresh Micro")
func lowConfidenceDoesNotOverrideAuthority() {
    var aggregator = AgentStateAggregator(
        policies: aggregationPolicies,
        activeSources: [.codex: .codexMicro]
    )
    aggregator.ingestSnapshot(source: .codexMicro, observations: [
        observation(source: .codexMicro, status: .thinking, time: 100),
    ])
    aggregator.ingestSnapshot(source: .ccamCodex, observations: [
        observation(
            source: .ccamCodex, status: .requiresInput, time: 105, confidence: 0.4
        ),
    ])
    #expect(aggregator.tasks(now: Date(timeIntervalSince1970: 106))[0].state == .thinking)
}

@Test("inactive human request cannot override the selected source")
func inactiveAttentionDoesNotOverrideSelectedSource() {
    var aggregator = AgentStateAggregator(
        policies: aggregationPolicies,
        activeSources: [.codex: .codexMicro]
    )
    aggregator.ingestSnapshot(source: .codexMicro, observations: [
        observation(source: .codexMicro, status: .thinking, time: 100),
    ])
    aggregator.ingestSnapshot(source: .ccamCodex, observations: [
        observation(
            source: .ccamCodex, status: .requiresInput, time: 112, confidence: 0.98
        ),
    ])
    #expect(aggregator.tasks(now: Date(timeIntervalSince1970: 113))[0].state == .thinking)
}

@Test("complete unread acknowledges to idle and resume clears terminal state")
func completeUnreadLifecycleAndResume() {
    var aggregator = AgentStateAggregator(
        policies: aggregationPolicies,
        activeSources: [.codex: .ccamCodex]
    )
    aggregator.ingestSnapshot(source: .ccamCodex, observations: [
        observation(source: .ccamCodex, status: .complete, time: 100, unread: true),
    ])
    let id = aggregator.tasks(now: Date(timeIntervalSince1970: 101))[0].id
    #expect(aggregator.tasks(now: Date(timeIntervalSince1970: 101))[0].unread)
    aggregator.acknowledge(taskID: id, at: Date(timeIntervalSince1970: 102))
    #expect(aggregator.tasks(now: Date(timeIntervalSince1970: 103))[0].state == .idle)
    aggregator.ingestSnapshot(source: .ccamCodex, observations: [
        observation(source: .ccamCodex, status: .thinking, time: 104),
    ])
    #expect(aggregator.tasks(now: Date(timeIntervalSince1970: 105))[0].state == .thinking)
}

@Test("monitor disappearance retains then expires a task")
func monitorDisappearanceUsesExpiry() {
    var aggregator = AgentStateAggregator(
        policies: aggregationPolicies,
        activeSources: [.claudeCode: .ccamClaudeCode]
    )
    aggregator.ingestSnapshot(source: .ccamClaudeCode, observations: [
        observation(
            source: .ccamClaudeCode, provider: .claudeCode,
            sessionID: "claude", status: .thinking, time: 100
        ),
    ])
    aggregator.ingestSnapshot(source: .ccamClaudeCode, observations: [])
    #expect(aggregator.tasks(now: Date(timeIntervalSince1970: 150)).count == 1)
    #expect(aggregator.tasks(now: Date(timeIntervalSince1970: 201)).isEmpty)
}

@Test("same cwd never merges distinct stable sessions")
func sameCwdDoesNotMergeSessions() {
    var aggregator = AgentStateAggregator(
        policies: aggregationPolicies,
        activeSources: [.codex: .ccamCodex]
    )
    aggregator.ingestSnapshot(source: .ccamCodex, observations: [
        observation(source: .ccamCodex, sessionID: "one", status: .thinking,
                    time: 100, cwd: "/same"),
        observation(source: .ccamCodex, sessionID: "two", status: .thinking,
                    time: 100, cwd: "/same"),
    ])
    #expect(aggregator.tasks(now: Date(timeIntervalSince1970: 101)).count == 2)
}
