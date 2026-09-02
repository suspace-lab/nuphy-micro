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
