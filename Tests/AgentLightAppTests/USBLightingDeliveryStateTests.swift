import Testing
@testable import AgentLightApp

@Test("USB sync requires a matching version and generation ACK")
func usbLightingProofMatchesSnapshot() {
    var delivery = USBLightingDeliveryState()
    delivery.sentSnapshot(generation: 7, protocolVersion: 3)
    let stale = delivery.acknowledge(generation: 6, protocolVersion: 3, at: 10)
    let wrongVersion = delivery.acknowledge(generation: 7, protocolVersion: 2, at: 10)
    #expect(!stale)
    #expect(!wrongVersion)
    #expect(delivery.needsSnapshot(at: 10))
    let matching = delivery.acknowledge(generation: 7, protocolVersion: 3, at: 10)
    #expect(matching)
    #expect(!delivery.needsSnapshot(at: 12))
    #expect(delivery.needsSnapshot(at: 15))
}

@Test("USB lost snapshot and sleep resume recover by snapshot, not heartbeat")
func usbLightingSnapshotRecovery() {
    var delivery = USBLightingDeliveryState()
    delivery.sentSnapshot(generation: 9, protocolVersion: 3)
    #expect(delivery.needsSnapshot(at: 2))
    let matching = delivery.acknowledge(generation: 9, protocolVersion: 3, at: 3)
    #expect(matching)
    #expect(!delivery.needsSnapshot(at: 5))
    #expect(delivery.needsSnapshot(at: 100))
    delivery.sentSnapshot(generation: 10, protocolVersion: 3)
    let stale = delivery.acknowledge(generation: 9, protocolVersion: 3, at: 101)
    #expect(!stale)
    #expect(delivery.needsSnapshot(at: 102))
    let recovered = delivery.acknowledge(generation: 10, protocolVersion: 3, at: 103)
    #expect(recovered)
    #expect(!delivery.needsSnapshot(at: 104))
}
