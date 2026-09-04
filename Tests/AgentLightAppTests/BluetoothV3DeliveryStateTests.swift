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
