import Testing
@testable import AgentLightCore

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
