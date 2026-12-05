import Foundation
import Testing
@testable import AgentLightCore

@Test("rebinding a selected native task moves it inside the new managed keys")
func tenKeyRebindingMovesSelectedTask() throws {
    let session = UnifiedAgentSession(id: "codex-0", provider: .codex,
        source: "codexMicro", state: .thinking, sourceSlot: 0)
    func configuration(key: Int) -> SlotAllocationConfiguration {
        SlotAllocationConfiguration(mode: .partitioned, activeKeyCount: 10,
            partitions: [SlotAllocationRule(keys: [key], provider: .codex)],
            fixed: [SlotAllocationRule(keys: [key], source: "codexMicro", sourceSlot: 0)])
    }
    let previous = SlotAllocationEngine(configuration: configuration(key: 0))
        .allocate(sessions: [session])
    let result = SlotAllocationEngine(configuration: configuration(key: 9))
        .allocate(sessions: [session], previous: previous)
    #expect(result.slots[0] == nil)
    #expect(result.slots[9]?.session.id == session.id)
    let snapshot = try result.physicalAgentKeySnapshot(generation: 1, managedKeys: [9],
        selectedKey: result.assigned.first?.key)
    #expect(snapshot.selectedKey == 9)
    #expect(try LightingPacketV3.decode(
        LightingPacketV3.snapshot(snapshot, features: [.taskSwitching]).encode()
    ).selectedKey == 9)
}

@Test("changing provider partitions releases old positions and preserves valid ones")
func tenKeyRebindingRespectsNewProviderPartitions() {
    let sessions = [
        UnifiedAgentSession(id: "codex", provider: .codex, source: "nativeHooks", state: .thinking),
        UnifiedAgentSession(id: "claude", provider: .claudeCode, source: "nativeHooks", state: .thinking),
    ]
    func configuration(codex: [Int], claude: [Int]) -> SlotAllocationConfiguration {
        SlotAllocationConfiguration(mode: .partitioned, activeKeyCount: 10, partitions: [
            SlotAllocationRule(keys: codex, provider: .codex),
            SlotAllocationRule(keys: claude, provider: .claudeCode),
        ])
    }
    let previous = SlotAllocationEngine(configuration: configuration(codex: [0], claude: [9]))
        .allocate(sessions: sessions)
    let swapped = SlotAllocationEngine(configuration: configuration(codex: [9], claude: [0]))
        .allocate(sessions: sessions, previous: previous)
    #expect(swapped.slots[9]?.session.provider == .codex)
    #expect(swapped.slots[0]?.session.provider == .claudeCode)
    let released = SlotAllocationEngine(configuration: configuration(codex: [], claude: [1, 0]))
        .allocate(sessions: sessions, previous: swapped)
    #expect(released.assigned.count == 1)
    #expect(released.slots[0]?.session.provider == .claudeCode)
    #expect(released.overflowCount == 1)
}

@Test("shrinking a shared layout discards previous keys outside the new bounds")
func tenKeyRebindingShrinksSharedLayout() {
    let session = UnifiedAgentSession(id: "claude", provider: .claudeCode,
        source: "nativeHooks", state: .thinking)
    var slots = Array<SlotAssignment?>(repeating: nil, count: 10)
    slots[9] = SlotAssignment(key: 9, session: session)
    let previous = SlotAllocationResult(slots: slots, overflowCount: 0)
    let result = SlotAllocationEngine(configuration: .init(mode: .shared, activeKeyCount: 6))
        .allocate(sessions: [session], previous: previous)
    #expect(result.slots.count == 6)
    #expect(result.slots[0]?.session.id == session.id)
}

@Test("Lighting v3 uses the same golden packet as the C receiver")
func lightingV3FirmwareGolden() throws {
    let physical = try PhysicalAgentKeySnapshot(
        generation: 7, managedMask: 0x0205,
        states: [.thinking] + Array(repeating: .unassigned, count: 8) + [.requiresInput],
        selectedKey: 9
    )
    let packet = try LightingPacketV3.snapshot(
        physical, features: [.slotLights, .statusBar, .taskSwitching], brightnessLevel: 11
    )
    let golden: [UInt8] = [
        0xa5, 0x03, 0x01, 0xbf, 0x07, 0x00, 0x00, 0x00, 0x09, 0x04,
        0x02, 0x00, 0x00, 0x20, 0x05, 0x02, 0x05, 0x0a, 0x00, 0x16,
    ]
    #expect(packet.encode() == golden)
    #expect(try LightingPacketV3.decode(golden) == packet)
    var reserved = golden
    reserved[13] |= 0xC0
    reserved[19] = LightingPacketV2.checksum(reserved.dropLast())
    #expect(throws: LightingProtocolV3Error.nonzeroReserved(0xC0)) {
        try LightingPacketV3.decode(reserved)
    }
    var disabledSnapshot = golden
    disabledSnapshot[3] &= ~LightingFeatureFlags.enabled.rawValue
    disabledSnapshot[19] = LightingPacketV2.checksum(disabledSnapshot.dropLast())
    #expect(throws: LightingProtocolV3Error.snapshotNotEnabled) {
        try LightingPacketV3.decode(disabledSnapshot)
    }
}

@Test("Lighting v3 control frames are canonical and round-trip")
func lightingV3ControlFrames() throws {
    for packet in [
        try LightingPacketV3.heartbeat(generation: 12),
        try LightingPacketV3.disable(generation: 13),
        try LightingPacketV3(kind: .acknowledgment, generation: 14),
    ] {
        #expect(try LightingPacketV3.decode(packet.encode()) == packet)
        var malformed = packet.encode()
        malformed[14] = 1
        malformed[19] = LightingPacketV2.checksum(malformed.dropLast())
        #expect(throws: LightingProtocolV3Error.invalidControlPayload) {
            try LightingPacketV3.decode(malformed)
        }
    }
}

@Test("Lighting v3 round-trips a sparse ten-key physical layout")
func lightingV3SparseSnapshotRoundTrip() throws {
    let physical = try PhysicalAgentKeySnapshot(
        generation: 0x1234ABCD,
        managedMask: 0b10_0100_0101,
        states: [
            .thinking, .unassigned, .requiresInput, .unassigned, .unassigned,
            .idle, .unassigned, .unassigned, .unassigned, .complete,
        ],
        selectedKey: 2
    )
    let packet = try LightingPacketV3.snapshot(
        physical,
        features: [.slotLights, .statusBar, .taskSwitching],
        brightnessLevel: 11
    )

    let bytes = packet.encode()
    #expect(bytes.count == 20)
    #expect(bytes[17] == 10)
    #expect(try LightingPacketV3.decode(bytes) == packet)
}

@Test("Lighting v3 distinguishes managed waiting keys from keyboard defaults")
func lightingV3ManagedMaskIsIndependentFromState() throws {
    let snapshot = try PhysicalAgentKeySnapshot(
        generation: 1,
        managedMask: (1 << 0) | (1 << 9),
        states: Array(repeating: .unassigned, count: 10)
    )
    let decoded = try LightingPacketV3.decode(
        LightingPacketV3.snapshot(snapshot, features: [.slotLights]).encode()
    )

    #expect(decoded.managedMask == (1 << 0) | (1 << 9))
    #expect(decoded.states[0] == .unassigned)
    #expect(decoded.states[9] == .unassigned)
}

@Test("Lighting v3 rejects corruption and invalid selected keys")
func lightingV3FailsClosed() throws {
    let snapshot = try PhysicalAgentKeySnapshot(
        generation: 2,
        managedMask: 1,
        states: [.thinking] + Array(repeating: .unassigned, count: 9),
        selectedKey: 0
    )
    var bytes = try LightingPacketV3.snapshot(snapshot, features: [.taskSwitching]).encode()
    bytes[12] ^= 0x20
    #expect(throws: LightingProtocolV3Error.invalidChecksum) {
        try LightingPacketV3.decode(bytes)
    }

    #expect(throws: PhysicalAgentKeySnapshotError.invalidSelectedKey(9)) {
        try PhysicalAgentKeySnapshot(
            generation: 2,
            managedMask: 1,
            states: [.thinking] + Array(repeating: .unassigned, count: 9),
            selectedKey: 9
        )
    }
}

@Test("ten-key allocation respects provider partitions and native source routes")
func tenKeyAllocationUsesConfiguredPhysicalKeys() {
    let configuration = SlotAllocationConfiguration(
        mode: .partitioned,
        activeKeyCount: 10,
        partitions: [
            SlotAllocationRule(keys: [2, 4, 6], provider: .codex),
            SlotAllocationRule(keys: [0, 9], provider: .claudeCode),
        ],
        fixed: [
            SlotAllocationRule(keys: [2], source: "codexMicro", sourceSlot: 0),
            SlotAllocationRule(keys: [4], source: "codexMicro", sourceSlot: 1),
        ]
    )
    let sessions = [
        UnifiedAgentSession(
            id: "codex-0", provider: .codex, source: "codexMicro",
            state: .thinking, sourceSlot: 0
        ),
        UnifiedAgentSession(
            id: "codex-1", provider: .codex, source: "codexMicro",
            state: .idle, sourceSlot: 1
        ),
        UnifiedAgentSession(
            id: "claude", provider: .claudeCode, source: "nativeHooks",
            state: .requiresInput
        ),
    ]

    let result = SlotAllocationEngine(configuration: configuration).allocate(sessions: sessions)
    #expect(result.slots.count == 10)
    #expect(result.slots[2]?.session.id.rawValue == "codex-0")
    #expect(result.slots[4]?.session.id.rawValue == "codex-1")
    #expect(result.slots[0]?.session.id.rawValue == "claude")
}

@Test("capability negotiation never moves Claude into Codex keys")
func physicalKeysCapabilityFallback() {
    let providers = Dictionary(uniqueKeysWithValues: (0..<10).map { ($0, $0 < 6 ? AgentProviderID.codex : .claudeCode) })
    let tasks = (0..<5).map { index in
        UnifiedAgentSession(id: SourceSessionID(rawValue: "claude-\(index)"), provider: .claudeCode,
                            source: AgentObservationSource.nativeHooks.rawValue, state: .thinking,
                            updatedAt: Date(timeIntervalSince1970: Double(index)))
    }
    for strategy in [HookTaskAllocationStrategy.recent, .priority] {
        // Start with the former shared-pool result to cover migration of an
        // already misassigned task as well as reconnect / capability changes.
        var previous = SlotAllocationEngine().allocate(sessions: tasks)
        for capacity in [6, 10, 6, 10] {
            let result = SlotAllocationEngine(configuration: .physicalKeys(providers: providers, supportedKeyCount: capacity))
                .allocate(sessions: tasks, previous: previous, hookStrategy: strategy)
            #expect(result.slots.count == 10)
            #expect(result.slots.prefix(6).allSatisfy { $0 == nil })
            #expect(result.assigned.map(\.key) == [6, 7, 8, 9])
            #expect(result.overflowCount == 1)
            previous = result
        }
    }
}
