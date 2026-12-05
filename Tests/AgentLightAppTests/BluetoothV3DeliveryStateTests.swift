import AgentLightCore
import AgentLightHID
import Testing
@testable import AgentLightApp

@Test("BLE v3 delivery requires matching digest and newer receipt, then expires")
func bluetoothV3DeliveryProof() throws {
    let snapshot = try PhysicalAgentKeySnapshot(generation: 7, managedMask: 0x3FF,
        states: Array(repeating: .thinking, count: 10))
    let packet = try LightingPacketV3.snapshot(snapshot, features: [.taskSwitching], leaseSeconds: 20)
    func receipt(_ sequence: UInt32, digest: UInt16, kind: UInt8 = 9) throws -> AgentDiagnosticCommitReceipt {
        try AgentDiagnosticCommitReceipt(frame: AgentDiagnosticFrame(type: .commitReceipt, nonce: 0,
            payload: [UInt8(truncatingIfNeeded: sequence), UInt8(truncatingIfNeeded: sequence >> 8),
                      UInt8(truncatingIfNeeded: sequence >> 16), UInt8(truncatingIfNeeded: sequence >> 24),
                      kind, UInt8(truncatingIfNeeded: digest), UInt8(digest >> 8), 0xFF]))
    }
    var delivery = BluetoothV3DeliveryState()
    delivery.sending(packet, at: 0)
    #expect(delivery.provenSnapshot(at: 1) == nil)
    let wrong = delivery.acknowledge(try receipt(1, digest: 0), at: 1)
    let wrongKind = delivery.acknowledge(try receipt(1, digest: AgentWireV3Encoder.digest(packet), kind: 6), at: 1)
    #expect(!wrong && !wrongKind)
    let proof = try receipt(UInt32.max, digest: AgentWireV3Encoder.digest(packet))
    let accepted = delivery.acknowledge(proof, at: 2)
    #expect(accepted)
    #expect(delivery.provenSnapshot(at: 3)?.generation == 7)
    let duplicate = delivery.acknowledge(proof, at: 10)
    #expect(!duplicate)
    #expect(delivery.needsRecovery(at: 22))
    #expect(delivery.provenSnapshot(at: 22) == nil)
    let wrap = delivery.acknowledge(try receipt(0, digest: AgentWireV3Encoder.digest(packet)), at: 23)
    #expect(wrap)
    delivery.sending(packet, at: 24)
    #expect(delivery.provenSnapshot(at: 24)?.generation == 7) // Same binding keeps its proof.
    #expect(delivery.proofAt == nil) // State sync still requires a fresh receipt.
    let stale = delivery.acknowledge(proof, at: 25)
    #expect(!stale)
}

@Test("BLE v3 changing desired state cannot starve proof recovery")
func bluetoothV3RecoveryUnderContinuousUpdates() throws {
    var delivery = BluetoothV3DeliveryState()
    for generation in UInt32(1)...10 {
        let snapshot = try PhysicalAgentKeySnapshot(generation: generation, managedMask: 1,
            states: [.thinking] + Array(repeating: .unassigned, count: 9))
        delivery.sending(try LightingPacketV3.snapshot(snapshot, features: [.taskSwitching], leaseSeconds: 20),
                         at: Double(generation - 1) * 2)
    }
    #expect(!delivery.needsRecovery(at: 19.99))
    #expect(delivery.needsRecovery(at: 20))
    let first = delivery.takeRecovery(at: 20)
    #expect(first == .snapshot)
    let repeated = delivery.takeRecovery(at: 20)
    #expect(repeated == nil)
    delivery.sending(try #require(delivery.packet), at: 25)
    #expect(!delivery.needsRecovery(at: 39.99))
    let second = delivery.takeRecovery(at: 40)
    #expect(second == .renegotiate)
}

@Test("BLE v3 valid proof resets escalation; write failure invalidates proof")
func bluetoothV3RecoveryProofAndFailure() throws {
    var delivery = BluetoothV3DeliveryState()
    let snapshot = try PhysicalAgentKeySnapshot(generation: 1, managedMask: 1,
        states: [.thinking] + Array(repeating: .unassigned, count: 9))
    let packet = try LightingPacketV3.snapshot(snapshot, features: [.taskSwitching], leaseSeconds: 20)
    delivery.sending(packet, at: 0)
    let first = delivery.takeRecovery(at: 20)
    #expect(first == .snapshot)
    let digest = AgentWireV3Encoder.digest(packet)
    let receipt = try AgentDiagnosticCommitReceipt(frame: AgentDiagnosticFrame(type: .commitReceipt,
        nonce: 0, payload: [1, 0, 0, 0, 9, UInt8(truncatingIfNeeded: digest), UInt8(digest >> 8), 0xFF]))
    let accepted = delivery.acknowledge(receipt, at: 25)
    #expect(accepted)
    #expect(!delivery.needsRecovery(at: 44.99))
    let recoveredFirst = delivery.takeRecovery(at: 45)
    #expect(recoveredFirst == .snapshot)
    delivery.requireRecovery()
    #expect(delivery.provenSnapshot(at: 46) == nil)
    let failedRetry = delivery.takeRecovery(at: 46)
    #expect(failedRetry == .renegotiate)
}

@Test("BLE v3 late prior receipt proves link progress but not the current mapping")
func bluetoothV3PriorReceiptIsNotCurrentProof() throws {
    var delivery = BluetoothV3DeliveryState()
    func packet(_ generation: UInt32) throws -> LightingPacketV3 {
        try LightingPacketV3.snapshot(PhysicalAgentKeySnapshot(generation: generation, managedMask: 1,
            states: [.thinking] + Array(repeating: .unassigned, count: 9)), features: [.taskSwitching], leaseSeconds: 20)
    }
    let prior = try packet(1)
    let current = try packet(2)
    delivery.sending(prior, at: 0)
    delivery.sending(current, at: 9)
    let digest = AgentWireV3Encoder.digest(prior)
    let receipt = try AgentDiagnosticCommitReceipt(frame: AgentDiagnosticFrame(type: .commitReceipt,
        nonce: 0, payload: [1, 0, 0, 0, 9, UInt8(truncatingIfNeeded: digest), UInt8(digest >> 8), 0xFF]))
    let acknowledgedCurrent = delivery.acknowledge(receipt, at: 12)
    #expect(!acknowledgedCurrent)
    #expect(delivery.provenSnapshot(at: 12) == nil)
    #expect(!delivery.needsRecovery(at: 31))
    let duplicate = delivery.acknowledge(receipt, at: 19)
    #expect(!duplicate)
    #expect(delivery.needsRecovery(at: 32))
    let expired = try AgentDiagnosticCommitReceipt(frame: AgentDiagnosticFrame(type: .commitReceipt,
        nonce: 0, payload: [2, 0, 0, 0, 9, UInt8(truncatingIfNeeded: digest), UInt8(digest >> 8), 0xFF]))
    let expiredAccepted = delivery.acknowledge(expired, at: 33)
    #expect(!expiredAccepted)
    #expect(delivery.needsRecovery(at: 33))
}

@Test("state updates retain mapping proof while rebinding immediately revokes it")
func responsiveV3MappingAuthority() throws {
    func packet(_ generation: UInt32, _ state: UnifiedAgentState) throws -> LightingPacketV3 {
        try LightingPacketV3.snapshot(PhysicalAgentKeySnapshot(generation: generation, managedMask: 3,
            states: [.thinking, state] + Array(repeating: .unassigned, count: 8)),
            features: [.taskSwitching], leaseSeconds: 20)
    }
    func receipt(_ packet: LightingPacketV3, _ sequence: UInt8) throws -> AgentDiagnosticCommitReceipt {
        let digest = AgentWireV3Encoder.digest(packet)
        return try AgentDiagnosticCommitReceipt(frame: AgentDiagnosticFrame(type: .commitReceipt,
            nonce: 0, payload: [sequence, 0, 0, 0, 9, UInt8(truncatingIfNeeded: digest), UInt8(digest >> 8), 255]))
    }
    var delivery = BluetoothV3DeliveryState()
    let initial = try packet(1, .thinking)
    delivery.sending(initial, at: 0)
    #expect(delivery.acknowledge(try receipt(initial, 1), at: 3))
    let updated = try packet(1, .complete)
    delivery.sending(updated, at: 4)
    #expect(delivery.revision == 1)
    #expect(delivery.proofAt == nil)
    var events = BluetoothAgentKeyEventV3Filter()
    let event = try BluetoothAgentKeyEventV3(key: 0, generation: 1, eventSequence: 1, firmwareBootID: 2)
    let acceptedEvent = events.accept(event, negotiated: true, firmwareBootID: 2,
        provenSnapshot: delivery.provenSnapshot(at: 4.7), taskSwitching: true)
    #expect(acceptedEvent)
    #expect(!delivery.acknowledge(try receipt(initial, 2), at: 5))
    #expect(delivery.provenSnapshot(at: 5) != nil)
    delivery.sending(try packet(2, .complete), at: 6)
    #expect(delivery.revision == 0)
    #expect(delivery.provenSnapshot(at: 6) == nil)
    #expect(!delivery.acknowledge(try receipt(updated, 3), at: 7))
    #expect(delivery.provenSnapshot(at: 7) == nil)
}

@Test("heartbeats of an old state cannot hide a lost delta indefinitely")
func responsiveV3ConvergenceDeadline() throws {
    let initial = try LightingPacketV3.snapshot(PhysicalAgentKeySnapshot(generation: 1, managedMask: 1,
        states: [.thinking] + Array(repeating: .unassigned, count: 9)), features: [.taskSwitching], leaseSeconds: 20)
    let next = try LightingPacketV3.snapshot(PhysicalAgentKeySnapshot(generation: 1, managedMask: 1,
        states: [.complete] + Array(repeating: .unassigned, count: 9)), features: [.taskSwitching], leaseSeconds: 20)
    let digest = AgentWireV3Encoder.digest(initial)
    func receipt(_ sequence: UInt8) throws -> AgentDiagnosticCommitReceipt {
        try AgentDiagnosticCommitReceipt(frame: AgentDiagnosticFrame(type: .commitReceipt, nonce: 0,
            payload: [sequence, 0, 0, 0, 9, UInt8(truncatingIfNeeded: digest), UInt8(digest >> 8), 255]))
    }
    var delivery = BluetoothV3DeliveryState()
    delivery.sending(initial, at: 0)
    #expect(delivery.acknowledge(try receipt(1), at: 2))
    delivery.sending(next, at: 3) // Simulate a dropped delta, then healthy old-state heartbeat.
    #expect(!delivery.acknowledge(try receipt(2), at: 15))
    #expect(delivery.provenSnapshot(at: 23) != nil)
    #expect(delivery.needsRecovery(at: 23))
    let recovery = delivery.takeRecovery(at: 23)
    #expect(recovery == .snapshot)
    #expect(!delivery.needsRecovery(at: 24))
}
