import Testing
@testable import AgentLightCore

private let allStates: [CodexMicroSlotState] = [
    .unassigned, .idle, .thinking, .complete, .requiresInput, .error,
]

private func testSnapshot(
    generation: UInt32 = 42,
    selectedSlot: Int? = 4
) throws -> CodexMicroSnapshot {
    try CodexMicroSnapshot(generation: generation, slots: allStates, selectedSlot: selectedSlot)
}

@Test("Lighting v2 snapshot has a stable 16-byte round trip")
func lightingV2RoundTrip() throws {
    let packet = try LightingPacketV2.snapshot(
        testSnapshot(),
        features: [.slotLights, .statusBar, .taskSwitching],
        brightnessLevel: 9,
        triggerKeyPosition: 90
    )
    let encoded = packet.encode()
    #expect(encoded.count == 16)
    #expect(encoded[0] == 0xa5)
    #expect(encoded[1] == 2)
    let decoded = try LightingPacketV2.decode(encoded)
    #expect(decoded == packet)
    #expect(decoded.triggerKeyPosition == 90)
    #expect(decoded.brightnessLevel == 9)
}

@Test("Lighting v2 carries the controlled number-key prefix without a trigger")
func lightingV2ActiveKeyCount() throws {
    let packet = try LightingPacketV2.snapshot(
        testSnapshot(selectedSlot: 2),
        features: [.slotLights, .taskSwitching],
        activeKeyCount: 3
    )
    let decoded = try LightingPacketV2.decode(packet.encode())
    #expect(decoded.activeKeyCount == 3)
    #expect(decoded.triggerKeyPosition == nil)
    #expect(decoded.features.contains(.taskSwitching))
}

@Test("Lighting v2 active-key markers do not collide with legacy dimmed triggers")
func lightingV2ActiveKeyMarkersRemainBackwardCompatible() throws {
    let legacy = try LightingPacketV2.snapshot(
        testSnapshot(),
        features: [.slotLights, .taskSwitching],
        brightnessLevel: 0,
        triggerKeyPosition: 64
    )
    let legacyDecoded = try LightingPacketV2.decode(legacy.encode())
    #expect(legacyDecoded.activeKeyCount == CodexMicroSnapshot.slotCount)
    #expect(legacyDecoded.triggerKeyPosition == 64)
    #expect(legacyDecoded.brightnessLevel == 0)

    let current = try LightingPacketV2.snapshot(
        testSnapshot(selectedSlot: 2),
        features: [.slotLights, .taskSwitching],
        brightnessLevel: 0,
        activeKeyCount: 3
    )
    #expect(current.encode()[14] == 0xF2)
    let currentDecoded = try LightingPacketV2.decode(current.encode())
    #expect(currentDecoded.activeKeyCount == 3)
    #expect(currentDecoded.triggerKeyPosition == nil)
    #expect(currentDecoded.brightnessLevel == 0)
}

@Test("Lighting v2 rejects corruption, truncation, and unknown fields")
func lightingV2RejectsInvalidPackets() throws {
    let valid = try LightingPacketV2.snapshot(testSnapshot(), features: [.slotLights]).encode()

    #expect(throws: LightingProtocolV2Error.invalidLength(15)) {
        try LightingPacketV2.decode(Array(valid.dropLast()))
    }

    var corrupt = valid
    corrupt[10] ^= 0x01
    #expect(throws: LightingProtocolV2Error.invalidChecksum) {
        try LightingPacketV2.decode(corrupt)
    }

    #expect(throws: LightingProtocolV2Error.invalidBrightnessLevel(16)) {
        try LightingPacketV2.snapshot(
            testSnapshot(),
            features: [.slotLights],
            brightnessLevel: 16
        )
    }

    #expect(throws: CodexMicroStateError.invalidSelectedSlot(4)) {
        try LightingPacketV2.snapshot(
            testSnapshot(),
            features: [.slotLights],
            activeKeyCount: 3
        )
    }

    let off = try LightingPacketV2.snapshot(
        testSnapshot(),
        features: [.slotLights, .taskSwitching],
        brightnessLevel: 0,
        triggerKeyPosition: 90
    )
    #expect(try LightingPacketV2.decode(off.encode()) == off)
    #expect(off.encode()[14] == (90 | 0x80))

    var inconsistent = valid
    inconsistent[9] = CodexMicroSlotState.idle.rawValue
    inconsistent[15] = LightingPacketV2.checksum(inconsistent.dropLast())
    #expect(throws: LightingProtocolV2Error.inconsistentAggregate) {
        try LightingPacketV2.decode(inconsistent)
    }

    #expect(try LightingPacketV2.snapshot(
        testSnapshot(), features: [.taskSwitching]
    ).triggerKeyPosition == nil)
    #expect(throws: LightingProtocolV2Error.invalidTriggerPosition(19)) {
        try LightingPacketV2.snapshot(
            testSnapshot(),
            features: [.taskSwitching],
            triggerKeyPosition: 19
        )
    }
}

@Test("Only a valid full snapshot activates enhanced lighting")
func lightingStateMachineActivation() throws {
    var machine = EnhancedLightingStateMachine()
    machine.beginSync()
    #expect(machine.mode == .syncing)
    #expect(machine.snapshot == nil)

    let heartbeat = try LightingPacketV2.heartbeat(generation: 1)
    let acceptedHeartbeatBeforeSnapshot = machine.receive(heartbeat, nowMilliseconds: 100)
    #expect(!acceptedHeartbeatBeforeSnapshot)
    #expect(machine.mode == .syncing)

    let packet = try LightingPacketV2.snapshot(testSnapshot(generation: 2), features: [.slotLights])
    let acceptedSnapshot = machine.receive(packet, nowMilliseconds: 1_000)
    #expect(acceptedSnapshot)
    #expect(machine.mode == .active)
    let expectedSnapshot = try testSnapshot(generation: 2)
    #expect(machine.snapshot == expectedSnapshot)
    #expect(machine.features == [.enabled, .slotLights])
}

@Test("Old and duplicate generations cannot change active state")
func lightingStateMachineGenerationOrdering() throws {
    var machine = EnhancedLightingStateMachine()
    let current = try LightingPacketV2.snapshot(testSnapshot(generation: 10), features: [.statusBar])
    let acceptedCurrent = machine.receive(current, nowMilliseconds: 0)
    #expect(acceptedCurrent)

    let duplicate = try LightingPacketV2.snapshot(testSnapshot(generation: 10), features: [.slotLights])
    let stale = try LightingPacketV2.snapshot(
        testSnapshot(generation: 9),
        features: [.taskSwitching],
        triggerKeyPosition: 90
    )
    let acceptedDuplicate = machine.receive(duplicate, nowMilliseconds: 1)
    let acceptedStale = machine.receive(stale, nowMilliseconds: 2)
    #expect(!acceptedDuplicate)
    #expect(!acceptedStale)
    #expect(machine.features == [.enabled, .statusBar])
}

@Test("Heartbeat only renews the matching active generation")
func heartbeatRenewsLeaseOnly() throws {
    var machine = EnhancedLightingStateMachine()
    let packet = try LightingPacketV2.snapshot(testSnapshot(generation: 7), features: [.slotLights])
    let acceptedSnapshot = machine.receive(packet, nowMilliseconds: 1_000)
    #expect(acceptedSnapshot)
    let original = machine.snapshot

    let staleHeartbeat = try LightingPacketV2.heartbeat(generation: 6)
    let acceptedStaleHeartbeat = machine.receive(staleHeartbeat, nowMilliseconds: 2_000)
    #expect(!acceptedStaleHeartbeat)
    #expect(machine.leaseDeadlineMilliseconds == 6_000)
    let currentHeartbeat = try LightingPacketV2.heartbeat(generation: 7)
    let acceptedCurrentHeartbeat = machine.receive(currentHeartbeat, nowMilliseconds: 2_000)
    #expect(acceptedCurrentHeartbeat)
    #expect(machine.leaseDeadlineMilliseconds == 7_000)
    #expect(machine.snapshot == original)
}

@Test("Disable, corruption, disconnect, sleep, and lease expiry fail open")
func lightingStateMachineFailsOpen() throws {
    let active = try LightingPacketV2.snapshot(testSnapshot(generation: 5), features: [.slotLights, .statusBar])

    var disabled = EnhancedLightingStateMachine()
    let disabledActivated = disabled.receive(active, nowMilliseconds: 0)
    let disablePacket = try LightingPacketV2.disable(generation: 6)
    let acceptedDisable = disabled.receive(disablePacket, nowMilliseconds: 1)
    #expect(disabledActivated)
    #expect(acceptedDisable)
    assertOrdinary(disabled)

    var corrupted = EnhancedLightingStateMachine()
    let corruptedActivated = corrupted.receive(active, nowMilliseconds: 0)
    #expect(corruptedActivated)
    var bytes = active.encode()
    bytes[4] ^= 1
    let acceptedCorruption = corrupted.receive(bytes, nowMilliseconds: 1)
    #expect(!acceptedCorruption)
    assertOrdinary(corrupted)

    var disconnected = EnhancedLightingStateMachine()
    let disconnectedActivated = disconnected.receive(active, nowMilliseconds: 0)
    #expect(disconnectedActivated)
    disconnected.disconnect()
    assertOrdinary(disconnected)

    var sleeping = EnhancedLightingStateMachine()
    let sleepingActivated = sleeping.receive(active, nowMilliseconds: 0)
    #expect(sleepingActivated)
    sleeping.sleep()
    assertOrdinary(sleeping)

    var expired = EnhancedLightingStateMachine()
    let expiredActivated = expired.receive(active, nowMilliseconds: 1_000)
    #expect(expiredActivated)
    expired.checkLease(nowMilliseconds: 5_999)
    #expect(expired.mode == .active)
    expired.checkLease(nowMilliseconds: 6_000)
    assertOrdinary(expired)
}

private func assertOrdinary(_ machine: EnhancedLightingStateMachine) {
    #expect(machine.mode == .ordinary)
    #expect(machine.snapshot == nil)
    #expect(machine.features.isEmpty)
    #expect(machine.leaseDeadlineMilliseconds == nil)
}
