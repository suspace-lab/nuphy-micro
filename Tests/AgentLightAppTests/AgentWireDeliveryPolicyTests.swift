import AgentLightHID
import AgentLightCore
import Testing
@testable import AgentLightApp

@Test("a transient heartbeat failure forces recovery on the next send")
func heartbeatFailureForcesNextRecovery() {
    var policy = AgentHeartbeatRecoveryPolicy()
    let initial = policy.nextSendRequiresRecovery(periodicInterval: 3)
    #expect(!initial)

    policy.recordFailure()

    #expect(policy.recoveryRequired)
    let afterFailure = policy.nextSendRequiresRecovery(periodicInterval: 3)
    #expect(afterFailure)
    #expect(!policy.recoveryRequired)
    #expect(policy.successfulHeartbeats == 0)
}

@Test("v2 commit receipts require a strictly newer wrap-safe sequence")
func v2CommitReceiptSequenceIsStrictlyNewer() {
    #expect(agentWireCommitSequenceIsNewer(11, than: 10))
    #expect(!agentWireCommitSequenceIsNewer(10, than: 10))
    #expect(!agentWireCommitSequenceIsNewer(9, than: 10))
    #expect(agentWireCommitSequenceIsNewer(1, than: UInt32.max))
    #expect(!agentWireCommitSequenceIsNewer(UInt32.max, than: 1))
    #expect(agentWireCommitSequenceIsNewer(1, than: nil))
    #expect(!agentWireCommitSequenceIsNewer(0, than: nil))
}

@Test("healthy heartbeats still schedule periodic authoritative recovery")
func healthyHeartbeatsRecoverPeriodically() {
    var policy = AgentHeartbeatRecoveryPolicy()
    let first = policy.nextSendRequiresRecovery(periodicInterval: 3)
    let second = policy.nextSendRequiresRecovery(periodicInterval: 3)
    let third = policy.nextSendRequiresRecovery(periodicInterval: 3)
    let fourth = policy.nextSendRequiresRecovery(periodicInterval: 3)
    #expect(!first)
    #expect(!second)
    #expect(third)
    #expect(!fourth)
}

@Test("a proofless Bluetooth handshake rebuilds HID instead of keeping a false heartbeat alive")
func prooflessBluetoothHandshakeRebuildsHID() {
    #expect(BluetoothHandshakeTimeoutAction.resolve(
        enhancedEnabled: true,
        bluetoothTransportActive: true,
        status: .syncing
    ) == .rebuildHIDSession)
    #expect(BluetoothHandshakeTimeoutAction.resolve(
        enhancedEnabled: true,
        bluetoothTransportActive: true,
        status: .active
    ) == .ignore)
    #expect(BluetoothHandshakeTimeoutAction.resolve(
        enhancedEnabled: false,
        bluetoothTransportActive: true,
        status: .syncing
    ) == .ignore)
    #expect(BluetoothHandshakeTimeoutAction.resolve(
        enhancedEnabled: true,
        bluetoothTransportActive: false,
        status: .syncing
    ) == .ignore)
}
