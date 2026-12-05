import AgentLightCore
import AgentLightHID
import Foundation

struct BluetoothV3DeliveryState {
    enum RecoveryAction { case snapshot, renegotiate }
    private(set) var packet: LightingPacketV3?
    private(set) var proofAt: TimeInterval?
    private(set) var sentAt: TimeInterval = 0
    private var unprovenStateSince: TimeInterval?
    private var mappingProofAt: TimeInterval?
    private(set) var revision: UInt16 = 0
    private var sequence: UInt32?
    // Unlike packet proof, link health survives ordinary desired-state changes.
    // Otherwise a stream of updates can postpone recovery forever.
    private var healthAt: TimeInterval?
    private var recoveryAttempts = 0
    private struct RecentSend {
        let digest: UInt16
        let generation: UInt32
        let at: TimeInterval
    }
    private var recentSends: [RecentSend] = []
    mutating func sending(_ packet: LightingPacketV3, at now: TimeInterval) {
        if self.packet?.generation != packet.generation {
            mappingProofAt = nil
            unprovenStateSince = nil
            revision = 0
        } else {
            revision &+= 1
            if mappingProofAt != nil, unprovenStateSince == nil { unprovenStateSince = now }
        }
        self.packet = packet
        sentAt = now
        proofAt = nil
        if healthAt == nil { healthAt = now }
        recentSends.append(RecentSend(digest: AgentWireV3Encoder.digest(packet), generation: packet.generation, at: now))
        if recentSends.count > 8 { recentSends.removeFirst(recentSends.count - 8) }
    }
    mutating func acknowledge(_ receipt: AgentDiagnosticCommitReceipt, at now: TimeInterval) -> Bool {
        guard let packet, receipt.kind == AgentWireV3Encoder.commitKind else { return false }
        let matchesCurrent = receipt.stateDigest == AgentWireV3Encoder.digest(packet)
        // A receipt can finish after the next frame starts. It proves link
        // progress, never the newer mapping or its event-routing authority.
        guard matchesCurrent || recentSends.contains(where: {
            $0.digest == receipt.stateDigest && now >= $0.at &&
                now - $0.at < TimeInterval(AgentWireV3Encoder.leaseSeconds)
        }) else { return false }
        if let sequence {
            let distance = receipt.commitSequence &- sequence
            guard distance > 0 && distance < 0x80000000 else { return false }
        }
        sequence = receipt.commitSequence
        healthAt = now
        recoveryAttempts = 0
        if matchesCurrent || recentSends.contains(where: {
            $0.digest == receipt.stateDigest && $0.generation == packet.generation
        }) {
            mappingProofAt = now
            if !matchesCurrent, unprovenStateSince == nil { unprovenStateSince = sentAt }
        }
        guard matchesCurrent else { return false }
        proofAt = now
        unprovenStateSince = nil
        return true
    }
    func needsRecovery(at now: TimeInterval) -> Bool {
        packet == nil || now - (healthAt ?? sentAt) >= TimeInterval(AgentWireV3Encoder.leaseSeconds) ||
            unprovenStateSince.map { now - $0 >= TimeInterval(AgentWireV3Encoder.leaseSeconds) } == true
    }
    mutating func requireRecovery() {
        proofAt = nil
        mappingProofAt = nil
        healthAt = -.infinity
    }
    /// Called only at a frame boundary, so recovery never interleaves a frame.
    /// First retry keeps ownership; repeated silence must rediscover boot ID.
    mutating func takeRecovery(at now: TimeInterval) -> RecoveryAction? {
        guard packet != nil, needsRecovery(at: now) else { return nil }
        proofAt = nil
        if let healthAt, now - healthAt < TimeInterval(AgentWireV3Encoder.leaseSeconds) {
            // Heartbeats can prove an old state indefinitely after a lost delta.
            // Correct state without discarding a healthy binding/session.
            unprovenStateSince = now
            return .snapshot
        }
        unprovenStateSince = nil
        healthAt = now
        recoveryAttempts += 1
        return recoveryAttempts == 1 ? .snapshot : .renegotiate
    }
    func provenSnapshot(at now: TimeInterval) -> PhysicalAgentKeySnapshot? {
        guard let packet, let mappingProofAt,
              now - mappingProofAt < TimeInterval(AgentWireV3Encoder.leaseSeconds) else { return nil }
        return try? PhysicalAgentKeySnapshot(generation: packet.generation, managedMask: packet.managedMask,
                                            states: packet.states, selectedKey: packet.selectedKey)
    }
}
