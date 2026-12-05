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

@Test("every source can serve every compatible provider with independent whole-source winners")
func prioritySelectsWholeSourcePerProvider() {
    var aggregator = AgentStateAggregator(policies: aggregationPolicies)
    aggregator.ingestSnapshot(source: .codexMicro, observations: [
        observation(source: .codexMicro, sessionID: "micro-A", status: .thinking, time: 100),
    ])
    aggregator.ingestSnapshot(source: .nativeHooks, observations: [
        observation(source: .nativeHooks, sessionID: "hook-B", status: .error, time: 105),
        observation(source: .nativeHooks, provider: .claudeCode, sessionID: "hook-C", status: .thinking, time: 105),
    ])
    aggregator.ingestSnapshot(source: .codeIsland, observations: [
        observation(source: .codeIsland, provider: .claudeCode, sessionID: "island-D", status: .requiresInput, time: 108),
    ])
    let tasks = aggregator.tasks(now: Date(timeIntervalSince1970: 110))
    #expect(Set(tasks.map(\.sessionID)) == ["micro-A", "hook-C"])
    #expect(aggregator.activeSources == [.codex: .codexMicro, .claudeCode: .nativeHooks])
    // A newer/higher-attention lower-priority event must not be mixed in.
    #expect(!tasks.contains { $0.sessionID == "hook-B" || $0.sessionID == "island-D" })
}

@Test("unavailable preferred source falls back without hiding its provider")
func sourcePriorityFallbackAndRecovery() {
    var aggregator = AgentStateAggregator(policies: aggregationPolicies)
    aggregator.ingestSnapshot(source: .nativeHooks, observations: [
        observation(source: .nativeHooks, sessionID: "hook-B", status: .thinking, time: 100),
    ])
    #expect(aggregator.tasks(now: Date(timeIntervalSince1970: 101)).first?.authoritativeSource == .nativeHooks)
    aggregator.ingestSnapshot(source: .codexMicro, observations: [
        observation(source: .codexMicro, sessionID: "micro-A", status: .thinking, time: 102),
    ])
    #expect(aggregator.tasks(now: Date(timeIntervalSince1970: 103)).map(\.sessionID) == ["micro-A"])
    aggregator.setSourceAvailable(false, source: .codexMicro)
    #expect(aggregator.tasks(now: Date(timeIntervalSince1970: 104)).map(\.sessionID) == ["hook-B"])
    aggregator.setSourceAvailable(true, source: .codexMicro)
    #expect(aggregator.tasks(now: Date(timeIntervalSince1970: 105)).map(\.sessionID) == ["micro-A"])
}

@Test("expired preferred events fall back and an expired recovery cannot reclaim priority")
func sourceExpiryFallsBackAsAWhole() {
    var aggregator = AgentStateAggregator(policies: aggregationPolicies)
    aggregator.ingestSnapshot(source: .codexMicro, observations: [
        observation(source: .codexMicro, sessionID: "micro-A", status: .thinking, time: 100),
    ])
    aggregator.ingestSnapshot(source: .nativeHooks, observations: [
        observation(source: .nativeHooks, sessionID: "hook-B", status: .complete, time: 150),
        observation(source: .nativeHooks, sessionID: "hook-C", status: .thinking, time: 150),
    ])
    #expect(aggregator.tasks(now: Date(timeIntervalSince1970: 199)).map(\.sessionID) == ["micro-A"])
    #expect(Set(aggregator.tasks(now: Date(timeIntervalSince1970: 201)).map(\.sessionID)) == ["hook-B", "hook-C"])
    aggregator.setSourceAvailable(true, source: .codexMicro)
    #expect(aggregator.tasks(now: Date(timeIntervalSince1970: 202)).count == 2)
    #expect(aggregator.tasks(now: Date(timeIntervalSince1970: 251)).isEmpty)
    #expect(aggregator.activeSources.isEmpty)
}

@Test("reordering sources uses already received lower-priority events without merging fields")
func sourcePriorityReorderUsesCachedGroup() {
    var aggregator = AgentStateAggregator(policies: aggregationPolicies)
    aggregator.ingestSnapshot(source: .codexMicro, observations: [
        observation(source: .codexMicro, sessionID: "same", status: .thinking, time: 100),
        observation(source: .codexMicro, sessionID: "micro-only", status: .thinking, time: 100),
    ])
    aggregator.ingestSnapshot(source: .nativeHooks, observations: [
        observation(source: .nativeHooks, sessionID: "same", status: .complete, time: 110, cwd: "/hook"),
        observation(source: .nativeHooks, sessionID: "hook-only", status: .thinking, time: 110),
    ])
    let before = aggregator.tasks(now: Date(timeIntervalSince1970: 111))
    #expect(before.first { $0.sessionID == "same" }?.cwd == nil)
    aggregator.setSourcePriorities([.codex: [.nativeHooks, .codexMicro]])
    let after = aggregator.tasks(now: Date(timeIntervalSince1970: 111))
    #expect(Set(after.map(\.sessionID)) == ["same", "hook-only"])
    #expect(after.first { $0.sessionID == "same" }?.cwd == "/hook")
    #expect(after.allSatisfy { Set($0.observations.keys) == [.nativeHooks] })
}

@Test("late older events cannot overwrite a source's newest task state")
func priorityCacheRejectsOutOfOrderEvents() {
    var aggregator = AgentStateAggregator(policies: aggregationPolicies)
    aggregator.ingestSnapshot(source: .nativeHooks, observations: [
        observation(source: .nativeHooks, status: .complete, time: 110),
        observation(source: .nativeHooks, status: .thinking, time: 100),
    ])
    let task = aggregator.tasks(now: Date(timeIntervalSince1970: 111)).first
    #expect(task?.state == .complete)
    #expect(aggregator.latestObservationTimes[.nativeHooks] == Date(timeIntervalSince1970: 110))
}

@Test("Acknowledgment survives completion refresh but not the next work episode or source")
func completionAcknowledgmentEpisodes() {
    var aggregator = AgentStateAggregator(policies: aggregationPolicies, activeSources: [.codex: .ccamCodex])
    func ingest(_ state: UnifiedAgentState, _ time: Double, source: AgentObservationSource = .ccamCodex) {
        aggregator.ingestSnapshot(source: source, observations: [observation(source: source, status: state, time: time, unread: state == .complete)])
    }
    ingest(.complete, 100)
    let id = aggregator.tasks(now: Date(timeIntervalSince1970: 101))[0].id
    aggregator.acknowledge(taskID: id, at: Date(timeIntervalSince1970: 102))
    ingest(.complete, 103)
    #expect(aggregator.tasks(now: Date(timeIntervalSince1970: 104))[0].state == .idle)
    #expect(!aggregator.tasks(now: Date(timeIntervalSince1970: 104))[0].unread)
    ingest(.thinking, 105)
    aggregator.acknowledge(taskID: id, at: Date(timeIntervalSince1970: 106))
    ingest(.complete, 107)
    #expect(aggregator.tasks(now: Date(timeIntervalSince1970: 108))[0].state == .complete)
    aggregator.acknowledge(taskID: id, at: Date(timeIntervalSince1970: 109))
    ingest(.complete, 110, source: .nativeHooks)
    aggregator.setActiveSource(.nativeHooks, for: .codex)
    #expect(aggregator.tasks(now: Date(timeIntervalSince1970: 111))[0].state == .complete)
}

@Test("Completion timeout ignores refreshes, can be disabled and resets on new work")
func completionTimeoutLifecycle() {
    var aggregator = AgentStateAggregator(policies: aggregationPolicies, activeSources: [.codex: .ccamCodex])
    func ingest(_ state: UnifiedAgentState, _ time: Double) {
        aggregator.ingestSnapshot(source: .ccamCodex, observations: [observation(source: .ccamCodex, status: state, time: time, unread: state == .complete)])
    }
    func state(_ time: Double, timeout: Double = 30) -> UnifiedAgentState {
        aggregator.tasks(now: Date(timeIntervalSince1970: time), completionAutoClearAfter: timeout)[0].state
    }
    ingest(.complete, 100)
    #expect(state(129) == .complete)
    ingest(.complete, 125)
    #expect(state(130) == .idle)
    #expect(state(131, timeout: 0) == .idle)
    ingest(.thinking, 132)
    #expect(state(170) == .thinking)
    ingest(.complete, 171)
    #expect(state(202, timeout: 0) == .complete)
    #expect(state(203) == .idle)
}
