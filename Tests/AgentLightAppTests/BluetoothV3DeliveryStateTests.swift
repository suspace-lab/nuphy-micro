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
    #expect(delivery.provenSnapshot(at: 24) == nil)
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
