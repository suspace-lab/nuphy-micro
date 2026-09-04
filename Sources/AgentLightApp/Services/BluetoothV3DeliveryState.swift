import AgentLightCore
import AgentLightHID
import Foundation

struct BluetoothV3DeliveryState {
    private(set) var packet: LightingPacketV3?
    private(set) var proofAt: TimeInterval?
    private(set) var sentAt: TimeInterval = 0
    private var sequence: UInt32?
    mutating func sending(_ packet: LightingPacketV3, at now: TimeInterval) {
        self.packet = packet
        sentAt = now
        proofAt = nil
    }
    mutating func acknowledge(_ receipt: AgentDiagnosticCommitReceipt, at now: TimeInterval) -> Bool {
        guard let packet, receipt.kind == AgentWireV3Encoder.commitKind,
              receipt.stateDigest == AgentWireV3Encoder.digest(packet) else { return false }
        if let sequence {
            let distance = receipt.commitSequence &- sequence
            guard distance > 0 && distance < 0x80000000 else { return false }
        }
        sequence = receipt.commitSequence
        proofAt = now
        return true
    }
    func needsRecovery(at now: TimeInterval) -> Bool {
        packet == nil || now - (proofAt ?? sentAt) >= 20
    }
    func provenSnapshot(at now: TimeInterval) -> PhysicalAgentKeySnapshot? {
        guard let packet, let proofAt, now - proofAt < 20 else { return nil }
        return try? PhysicalAgentKeySnapshot(generation: packet.generation, managedMask: packet.managedMask,
                                            states: packet.states, selectedKey: packet.selectedKey)
    }
}
