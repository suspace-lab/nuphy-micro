import Testing
@testable import AgentLightHID

@Test("FULL mode encodes every delta in one write and preserves Caps Lock")
func agentWireFullDelta() throws {
    var encoder = AgentWireEncoder(capability: .full8Bit)
    for key in 0..<10 {
        for state in AgentWireState.allCases {
            let off = try #require(encoder.encodeDelta(
                keyIndex: key, state: state, capsLockOn: false
            ).only)
            let on = try #require(encoder.encodeDelta(
                keyIndex: key, state: state, capsLockOn: true
            ).only)
            #expect(off ^ on == 0x02)
            #expect(AgentWireEncoder.logicalFromFullWireByte(off) == UInt8(key * 4) + state.rawValue)
        }
    }
}

@Test("FULL snapshot carries 20 state bits in four indexed fragments")
func agentWireFullSnapshot() throws {
    let states: [AgentWireState] = [
        .off, .working, .waiting, .attention, .working,
        .off, .attention, .waiting, .working, .attention,
    ]
    var encoder = AgentWireEncoder(capability: .full8Bit)
    let wire = try encoder.encodeSnapshot(states, capsLockOn: true)
    #expect(wire.count == 5)
    let logical = wire.map(AgentWireEncoder.logicalFromFullWireByte)
    #expect((logical[0] & 0x70) == 0x60)
    var packed: UInt32 = 0
    for index in 0..<4 {
        #expect(logical[index + 1] >> 5 == UInt8(index))
        packed |= UInt32(logical[index + 1] & 0x1f) << UInt32(index * 5)
    }
    #expect((logical[0] & 0x0f) == AgentWireEncoder.snapshotCRC4(packed))
    for index in states.indices {
        #expect(UInt8((packed >> UInt32(index * 2)) & 3) == states[index].rawValue)
    }
}

@Test("SAFE mode uses only descriptor-defined bits and toggles phase")
func agentWireSafeEnvelope() throws {
    var encoder = AgentWireEncoder(capability: .safe5Bit)
    let first = try encoder.encodeDelta(keyIndex: 9, state: .attention, capsLockOn: false)
    let second = encoder.encodeControl(.heartbeat, capsLockOn: true)
    #expect(first.count == 5)
    #expect(second.count == 5)
    let all = first + second
    for byte in all {
        #expect(byte & 0xe0 == 0)
    }
    for index in 1..<all.count {
        let previous = AgentWireEncoder.safeSymbolFromWireByte(all[index - 1])
        let current = AgentWireEncoder.safeSymbolFromWireByte(all[index])
        #expect((previous ^ current) & 8 != 0)
    }
    #expect(second.allSatisfy { $0 & 0x02 != 0 })
}

@Test("LONG WAKE is out of the SAFE envelope and preserves Caps Lock")
func agentWireLongWake() throws {
    let off = AgentWireEncoder.wakeWireByte(capsLockOn: false)
    let on = AgentWireEncoder.wakeWireByte(capsLockOn: true)
    #expect(off == 0xAD)
    #expect(on == 0xAF)
    #expect(off ^ on == 0x02)
    #expect(AgentWireEncoder.isWakeWireByte(off))
    #expect(AgentWireEncoder.isWakeWireByte(on))

    var encoder = AgentWireEncoder(capability: .safe5Bit)
    let normal = try encoder.encodeSnapshot(
        Array(repeating: .attention, count: AgentWireEncoder.keyCount),
        capsLockOn: true
    )
    #expect(normal.allSatisfy { $0 & 0xE0 == 0 })
    #expect(normal.allSatisfy { !AgentWireEncoder.isWakeWireByte($0) })
}

@Test("FULL control mappings round-trip and logical 87 collides with LONG WAKE")
func agentWireFullControlMapping() {
    for logical in UInt8(80)...95 {
        let raw = AgentWireEncoder.fullWireByte(logical: logical, capsLockOn: false)
        #expect(AgentWireEncoder.logicalFromFullWireByte(raw) == logical)
        #expect(AgentWireEncoder.isWakeWireByte(raw) == (logical == 87))
    }
}

@Test("FULL packet after LONG WAKE starts with a transition heartbeat")
func agentWireFullWakeTransitionSpacer() throws {
    var encoder = AgentWireEncoder(capability: .full8Bit)
    let request = try encoder.encodeDiagnosticRequest(
        kind: .begin, option: 0, nonce: 49, capsLockOn: true
    )
    let packet = NuPhyHIDTransport.fullPacketEnsuringTransition(
        request, previousLogical: nil, afterLongWake: true, capsLockOn: true
    )
    #expect(packet.map(AgentWireEncoder.logicalFromFullWireByte) == [83, 87, 0, 49])
    #expect(!AgentWireEncoder.isWakeWireByte(packet[0]))
    #expect(AgentWireEncoder.isWakeWireByte(packet[1]))
}

@Test("metadata carries active prefix, features, and selected key")
func agentWireMetadataEncoding() throws {
    let metadata = try AgentWireMetadata(
        activeKeyCount: 6,
        slotLights: true,
        statusBar: true,
        taskSwitching: false,
        selectedKey: 3
    )
    var encoder = AgentWireEncoder(capability: .full8Bit)
    let logical = encoder.encodeMetadata(metadata, capsLockOn: true)
        .map(AgentWireEncoder.logicalFromFullWireByte)
    #expect(logical == [85, 0x15, 86, 0x13])
    #expect(throws: AgentWireEncodingError.invalidActiveKeyCount(0)) {
        try AgentWireMetadata(
            activeKeyCount: 0, slotLights: true, statusBar: true,
            taskSwitching: false, selectedKey: nil
        )
    }
    #expect(throws: AgentWireEncodingError.invalidSelectedKey(6)) {
        try AgentWireMetadata(
            activeKeyCount: 6, slotLights: true, statusBar: true,
            taskSwitching: false, selectedKey: 6
        )
    }
}

@Test("diagnostic requests use reserved logical 87 and bounded arguments")
func agentWireDiagnosticRequestEncoding() throws {
    var encoder = AgentWireEncoder(capability: .full8Bit)
    let logical = try encoder.encodeDiagnosticRequest(
        kind: .capture, option: 9, nonce: 127, capsLockOn: false
    ).map(AgentWireEncoder.logicalFromFullWireByte)
    #expect(logical == [87, 0x19, 127])
    let retainExpired = try encoder.encodeDiagnosticRequest(
        kind: .retainExpiredEvent, option: 4, nonce: 42, capsLockOn: false
    ).map(AgentWireEncoder.logicalFromFullWireByte)
    #expect(retainExpired == [87, 0x54, 42])
    let rendererWrongColor = try encoder.encodeDiagnosticRequest(
        kind: .rendererWrongColor, option: 9, nonce: 43, capsLockOn: false
    ).map(AgentWireEncoder.logicalFromFullWireByte)
    #expect(rendererWrongColor == [87, 0x69, 43])
    #expect(throws: AgentWireEncodingError.invalidDiagnosticOption(16)) {
        try encoder.encodeDiagnosticRequest(
            kind: .capture, option: 16, nonce: 1, capsLockOn: false
        )
    }
    #expect(throws: AgentWireEncodingError.invalidDiagnosticNonce(128)) {
        try encoder.encodeDiagnosticRequest(
            kind: .capture, option: 1, nonce: 128, capsLockOn: false
        )
    }
}

@Test("transport recovers logical codes from FULL and SAFE raw bytes")
func agentWireLogicalCodeRecovery() throws {
    var full = AgentWireEncoder(capability: .full8Bit)
    let fullRaw = try full.encodeDiagnosticRequest(
        kind: .capture, option: 4, nonce: 9, capsLockOn: true
    )
    #expect(NuPhyHIDTransport.agentWireLogicalCodes(
        fullRaw, capability: .full8Bit
    ) == [87, 0x14, 9])

    var safe = AgentWireEncoder(capability: .safe5Bit)
    let safeRaw = try safe.encodeDiagnosticRequest(
        kind: .capture, option: 4, nonce: 9, capsLockOn: true
    )
    #expect(NuPhyHIDTransport.agentWireLogicalCodes(
        safeRaw, capability: .safe5Bit
    ) == [87, 0x14, 9])
}

@Test("bounded Agent Wire fault packets corrupt only the requested invariant")
func agentWireFaultPackets() throws {
    let states = Array(repeating: AgentWireState.off, count: AgentWireEncoder.keyCount)
    var full = AgentWireEncoder(capability: .full8Bit)
    let fullSnapshot = try full.encodeSnapshot(states, capsLockOn: false)
    let badFullCRC = try NuPhyHIDTransport.agentWireFaultPacket(
        .snapshotCRC, packet: fullSnapshot, capability: .full8Bit
    )
    #expect(badFullCRC.dropFirst() == fullSnapshot.dropFirst())
    #expect(AgentWireEncoder.logicalFromFullWireByte(badFullCRC[0]) ==
        (AgentWireEncoder.logicalFromFullWireByte(fullSnapshot[0]) ^ 1))

    let badFullOrder = try NuPhyHIDTransport.agentWireFaultPacket(
        .snapshotOrder, packet: fullSnapshot, capability: .full8Bit
    )
    #expect(badFullOrder[0] == fullSnapshot[0])
    #expect(badFullOrder[1] == fullSnapshot[2])
    #expect(badFullOrder[2] == fullSnapshot[1])
    #expect(Array(badFullOrder.dropFirst(3)) == Array(fullSnapshot.dropFirst(3)))

    var safe = AgentWireEncoder(capability: .safe5Bit)
    let safeSnapshot = try safe.encodeSnapshot(states, capsLockOn: true)
    let badSafeCRC = try NuPhyHIDTransport.agentWireFaultPacket(
        .snapshotCRC, packet: safeSnapshot, capability: .safe5Bit
    )
    #expect(badSafeCRC[4] == (safeSnapshot[4] ^ 1))
    #expect(Array(badSafeCRC[..<4]) == Array(safeSnapshot[..<4]))
    #expect(Array(badSafeCRC.dropFirst(5)) == Array(safeSnapshot.dropFirst(5)))

    let badSafeOrder = try NuPhyHIDTransport.agentWireFaultPacket(
        .snapshotOrder, packet: safeSnapshot, capability: .safe5Bit
    )
    #expect(Array(badSafeOrder[5..<10]) == Array(safeSnapshot[10..<15]))
    #expect(Array(badSafeOrder[10..<15]) == Array(safeSnapshot[5..<10]))

    let safeHeartbeat = safe.encodeControl(.heartbeat, capsLockOn: false)
    let badPhase = try NuPhyHIDTransport.agentWireFaultPacket(
        .safePhase, packet: safeHeartbeat, capability: .safe5Bit
    )
    let first = AgentWireEncoder.safeSymbolFromWireByte(badPhase[0])
    let second = AgentWireEncoder.safeSymbolFromWireByte(badPhase[1])
    #expect((first ^ second) & 8 == 0)
    #expect((first ^ second) & 7 != 0)
    #expect(throws: AgentWireEncodingError.faultRequiresSafeCapability) {
        try NuPhyHIDTransport.agentWireFaultPacket(
            .safePhase, packet: fullSnapshot, capability: .full8Bit
        )
    }
}

private extension Array {
    var only: Element? { count == 1 ? self[0] : nil }
}
