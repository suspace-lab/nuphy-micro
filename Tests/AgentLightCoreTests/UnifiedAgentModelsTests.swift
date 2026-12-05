import Foundation
import Testing
@testable import AgentLightCore

private func unifiedSession(
    _ id: String,
    provider: AgentProviderID = .codex,
    source: String = "codexMicro",
    state: UnifiedAgentState = .idle,
    projectPath: String? = nil,
    sourceSlot: Int? = nil,
    updatedAt: TimeInterval = 0
) -> UnifiedAgentSession {
    UnifiedAgentSession(
        id: SourceSessionID(rawValue: id),
        provider: provider,
        source: source,
        projectPath: projectPath,
        state: state,
        sourceSlot: sourceSlot,
        supportsSelection: provider == .codex,
        updatedAt: Date(timeIntervalSince1970: updatedAt)
    )
}

@Test("Codex Micro projection retains six-state and selection metadata")
func codexMicroProjectionPreservesSourceSlots() throws {
    let snapshot = try CodexMicroSnapshot(
        generation: 7,
        slots: [.idle, .thinking, .unassigned, .complete, .requiresInput, .error],
        selectedSlot: 4
    )

    let sessions = CodexMicroSessionProjection.sessions(
        from: snapshot,
        updatedAt: Date(timeIntervalSince1970: 123)
    )

    #expect(sessions.map(\.id.rawValue) == [
        "codex-micro:0", "codex-micro:1", "codex-micro:3",
        "codex-micro:4", "codex-micro:5",
    ])
    #expect(sessions.map(\.sourceSlot) == [0, 1, 3, 4, 5])
    #expect(sessions.map(\.state) == [.idle, .thinking, .complete, .requiresInput, .error])
    #expect(sessions.allSatisfy { $0.provider == .codex && $0.supportsSelection })
}

@Test("shared allocation prioritizes attention and keeps existing keys sticky")
func sharedAllocationIsPrioritizedAndSticky() {
    let initial = [
        unifiedSession("alpha", state: .idle, updatedAt: 1),
        unifiedSession("bravo", state: .thinking, updatedAt: 2),
        unifiedSession("charlie", state: .complete, updatedAt: 3),
    ]
    let engine = SlotAllocationEngine(
        configuration: SlotAllocationConfiguration(activeKeyCount: 3)
    )
    let first = engine.allocate(sessions: initial)
    let firstKeys = Dictionary(uniqueKeysWithValues: first.assigned.map {
        ($0.session.id.rawValue, $0.key)
    })
    #expect(firstKeys["bravo"] == 0)
    #expect(firstKeys["charlie"] == 1)
    #expect(firstKeys["alpha"] == 2)

    let updated = [
        unifiedSession("alpha", state: .idle, updatedAt: 4),
        unifiedSession("bravo", state: .requiresInput, updatedAt: 4),
        unifiedSession("charlie", state: .complete, updatedAt: 4),
    ]
    let second = engine.allocate(sessions: updated, previous: first)
    let secondKeys = Dictionary(uniqueKeysWithValues: second.assigned.map {
        ($0.session.id.rawValue, $0.key)
    })
    #expect(secondKeys == firstKeys)
    #expect(second.assigned.first?.session.id.rawValue == "bravo")
}

@Test("partitioned allocation never borrows keys from another source")
func partitionedAllocationKeepsSourceBoundaries() {
    let configuration = SlotAllocationConfiguration(
        mode: .partitioned,
        activeKeyCount: 6,
        partitions: [
            SlotAllocationRule(keys: [0, 1, 2], source: "codexMicro"),
            SlotAllocationRule(keys: [3, 4, 5], provider: .claudeCode),
        ]
    )
    let result = SlotAllocationEngine(configuration: configuration).allocate(sessions: [
        unifiedSession("codex-1", state: .thinking, updatedAt: 1),
        unifiedSession("claude-1", provider: .claudeCode, source: "huginn", state: .thinking, updatedAt: 2),
        unifiedSession("claude-2", provider: .claudeCode, source: "huginn", state: .idle, updatedAt: 3),
    ])

    let assignments = Dictionary(uniqueKeysWithValues: result.assigned.map {
        ($0.session.id.rawValue, $0.key)
    })
    #expect(assignments["codex-1"] == 0)
    #expect(assignments["claude-1"] == 3)
    #expect(assignments["claude-2"] == 4)
    #expect(result.overflowCount == 0)
}

@Test("fixed source slots win and shared pool reports overflow deterministically")
func fixedSourceSlotAndOverflow() {
    let configuration = SlotAllocationConfiguration(
        mode: .shared,
        activeKeyCount: 2,
        fixed: [SlotAllocationRule(keys: [1], source: "codexMicro", sourceSlot: 4)]
    )
    let sessions = [
        unifiedSession("micro-4", state: .idle, sourceSlot: 4, updatedAt: 1),
        unifiedSession("micro-0", state: .thinking, sourceSlot: 0, updatedAt: 2),
        unifiedSession("micro-1", state: .complete, sourceSlot: 1, updatedAt: 3),
    ]
    let result = SlotAllocationEngine(configuration: configuration).allocate(sessions: sessions)

    #expect(result.slots[1]?.session.id.rawValue == "micro-4")
    #expect(result.slots[0]?.session.id.rawValue == "micro-0")
    #expect(result.overflowCount == 1)
}

@Test("slot allocation configuration round trips its versioned rule schema")
func slotAllocationConfigurationCodable() throws {
    let original = SlotAllocationConfiguration(
        mode: .hybrid,
        activeKeyCount: 5,
        partitions: [SlotAllocationRule(keys: [0, 1], provider: .claudeCode)],
        fixed: [SlotAllocationRule(
            keys: [2],
            source: "codexMicro",
            sourceSlot: 3
        )]
    )
    let data = try JSONEncoder().encode(original)
    let decoded = try JSONDecoder().decode(SlotAllocationConfiguration.self, from: data)
    #expect(decoded == original)
    #expect(decoded.schemaVersion == SlotAllocationConfiguration.currentSchemaVersion)
}

@Test("legacy unified working state decodes as thinking")
func legacyUnifiedStateCompatibility() throws {
    let decoded = try JSONDecoder().decode(UnifiedAgentState.self, from: Data(#""working""#.utf8))
    #expect(decoded == .thinking)
    #expect(String(decoding: try JSONEncoder().encode(decoded), as: UTF8.self) == #""thinking""#)
}

@Test("Hook recent allocation replaces stale occupants and ignores state priority")
func hookRecentAllocation() {
    let old = unifiedSession("old", source: AgentObservationSource.nativeHooks.rawValue, state: .requiresInput, updatedAt: 1)
    let new = unifiedSession("new", source: AgentObservationSource.nativeHooks.rawValue, updatedAt: 2)
    let engine = SlotAllocationEngine(configuration: .init(activeKeyCount: 1))
    let previous = engine.allocate(sessions: [old])
    let result = engine.allocate(sessions: [old, new], previous: previous, hookStrategy: .recent)
    #expect(result.assigned.map(\.session.id.rawValue) == ["new"])
    #expect(result.overflowCount == 1)
    #expect(engine.allocate(sessions: [old], previous: result, hookStrategy: .recent).assigned.first?.session.id == old.id)
    #expect(engine.allocate(sessions: [], previous: result, hookStrategy: .recent).assigned.isEmpty)
}

@Test("Hook priority ranks attention then unread then running and preserves native slots")
func hookPriorityAllocation() {
    let sessions = [
        unifiedSession("idle", source: AgentObservationSource.nativeHooks.rawValue, updatedAt: 100),
        unifiedSession("working", source: AgentObservationSource.nativeHooks.rawValue, state: .thinking, updatedAt: 50),
        unifiedSession("unread", source: AgentObservationSource.nativeHooks.rawValue, state: .complete, updatedAt: 20),
        unifiedSession("waiting", source: AgentObservationSource.nativeHooks.rawValue, state: .requiresInput, updatedAt: 10),
        unifiedSession("micro", source: AgentObservationSource.codexMicro.rawValue, sourceSlot: 0)
    ]
    let engine = SlotAllocationEngine(configuration: .init(activeKeyCount: 4))
    let result = engine.allocate(sessions: sessions, hookStrategy: .priority, unreadTaskIDs: ["unread"])
    #expect(result.assigned.map(\.session.id.rawValue) == ["micro", "waiting", "unread", "working"])
    let recent = engine.allocate(sessions: sessions, previous: result, hookStrategy: .recent)
    #expect(recent.assigned.map(\.session.id.rawValue) == ["micro", "idle", "working", "unread"])
}

@Test("Custom bindings reserve exact keys, survive missing tasks, and respect device capacity")
func customTaskAllocation() {
    let task = unifiedSession("chosen", source: AgentObservationSource.nativeHooks.rawValue, state: .thinking)
    let other = unifiedSession("other", source: AgentObservationSource.nativeHooks.rawValue, state: .requiresInput)
    let bindings: [Int: SourceSessionID] = [9: "chosen", 2: "missing"]
    let engine = SlotAllocationEngine(configuration: .customTaskKeys(bindings, supportedKeyCount: 10))
    let assigned = engine.allocate(sessions: [task, other])
    #expect(assigned.assigned.map(\.key) == [9])
    #expect(assigned.overflowCount == 1)
    #expect(assigned.slots[2] == nil)
    let unavailable = engine.allocate(sessions: [other], previous: assigned)
    #expect(unavailable.assigned.isEmpty)
    #expect(engine.allocate(sessions: [task], previous: unavailable).slots[9]?.session.id == task.id)
    let legacy = SlotAllocationEngine(configuration: .customTaskKeys(bindings, supportedKeyCount: 6))
    #expect(legacy.allocate(sessions: [task, other]).assigned.isEmpty)
    let empty = SlotAllocationEngine(configuration: .customTaskKeys([:], supportedKeyCount: 10))
    #expect(empty.allocate(sessions: [task]).assigned.isEmpty)
}

@Test("Hook policies retain provider partitions and native source-slot bindings")
func hookAllocationPartitions() {
    let engine = SlotAllocationEngine(configuration: .physicalKeys(
        providers: [0: .codex, 3: .claudeCode, 9: .claudeCode], supportedKeyCount: 10
    ))
    let native = unifiedSession("native", source: AgentObservationSource.codexMicro.rawValue, sourceSlot: 0)
    let hook = unifiedSession("hook", provider: .claudeCode, source: AgentObservationSource.nativeHooks.rawValue)
    for strategy in [HookTaskAllocationStrategy.recent, .priority] {
        let result = engine.allocate(sessions: [hook, native], hookStrategy: strategy)
        #expect(result.slots[0]?.session.id == native.id)
        #expect(result.slots[3]?.session.id == hook.id)
    }
}
