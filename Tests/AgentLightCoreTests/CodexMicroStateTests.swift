import Testing
@testable import AgentLightCore

private func snapshot(
    generation: UInt32 = 1,
    _ slots: [CodexMicroSlotState],
    selected: Int? = nil
) throws -> CodexMicroSnapshot {
    try CodexMicroSnapshot(generation: generation, slots: slots, selectedSlot: selected)
}

@Test("Micro snapshots require exactly six slots and a valid selection")
func validatesMicroSnapshotShape() {
    #expect(throws: CodexMicroStateError.invalidSlotCount(1)) {
        try snapshot([.idle])
    }
    #expect(throws: CodexMicroStateError.invalidSelectedSlot(6)) {
        try snapshot(Array(repeating: .idle, count: 6), selected: 6)
    }
}

@Test("Micro aggregate priority is deterministic")
func microAggregatePriority() throws {
    #expect(try snapshot([.idle, .complete, .thinking, .requiresInput, .error, .unassigned]).aggregateStatus == .error)
    #expect(try snapshot([.idle, .complete, .thinking, .requiresInput, .unassigned, .unassigned]).aggregateStatus == .requiresInput)
    #expect(try snapshot([.idle, .complete, .thinking, .unassigned, .unassigned, .unassigned]).aggregateStatus == .thinking)
    #expect(try snapshot([.idle, .complete, .unassigned, .unassigned, .unassigned, .unassigned]).aggregateStatus == .complete)
    #expect(try snapshot([.idle, .unassigned, .unassigned, .unassigned, .unassigned, .unassigned]).aggregateStatus == .idle)
    #expect(try snapshot(Array(repeating: .unassigned, count: 6)).aggregateStatus == .unassigned)
}

@Test("Micro snapshots map all slots to stable Codex session IDs")
func microAgentEventMapping() throws {
    let events = try snapshot([.idle, .thinking, .complete, .requiresInput, .error, .unassigned]).agentEvents
    #expect(events.map(\.sessionID) == (1...6).map { "codex-micro-slot-\($0)" })
    #expect(events.map(\.status) == [.idle, .working, .complete, .waiting, .error, .idle])
    #expect(events.allSatisfy { $0.provider == .codex })
}

@Test("Micro state only atomically accepts a newer complete generation")
func microGenerationReplacement() throws {
    var state = CodexMicroState()
    let first = try snapshot(generation: 10, Array(repeating: .idle, count: 6))
    let stale = try snapshot(generation: 9, Array(repeating: .error, count: 6))
    let acceptedFirst = state.replace(with: first)
    let acceptedDuplicate = state.replace(with: first)
    let acceptedStale = state.replace(with: stale)
    #expect(acceptedFirst)
    #expect(!acceptedDuplicate)
    #expect(!acceptedStale)
    #expect(state.snapshot == first)
    state.disconnect()
    #expect(state.snapshot == nil)
}
