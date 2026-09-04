import Foundation

/// Tracks receiver proof, not merely successful SetReport calls. An expired
/// lease cannot be revived by heartbeat alone; resend a complete snapshot.
struct USBLightingDeliveryState {
    private(set) var generation: UInt32?
    private(set) var protocolVersion: UInt8?
    private(set) var lastAcknowledgedAt: TimeInterval?

    mutating func sentSnapshot(generation: UInt32, protocolVersion: UInt8) {
        self.generation = generation
        self.protocolVersion = protocolVersion
        lastAcknowledgedAt = nil
    }

    mutating func acknowledge(
        generation: UInt32,
        protocolVersion: UInt8,
        at now: TimeInterval
    ) -> Bool {
        guard generation == self.generation,
              protocolVersion == self.protocolVersion else { return false }
        lastAcknowledgedAt = now
        return true
    }

    func needsSnapshot(at now: TimeInterval, leaseSeconds: TimeInterval = 5) -> Bool {
        guard generation != nil, let lastAcknowledgedAt else { return true }
        return now - lastAcknowledgedAt >= leaseSeconds
    }
}
