import AgentLightHID
import AgentLightCore
import Testing
@testable import AgentLightApp

@Test("terminal state clear requires an authoritative snapshot")
func terminalStateClearRequiresSnapshot() {
    #expect(agentWireNeedsAuthoritativeClear(
        previous: [.working, .waiting, .attention, .off],
        current: [.off, .waiting, .attention, .off]
    ))
    #expect(agentWireNeedsAuthoritativeClear(
        previous: [.working],
        current: [.off]
    ))
}

@Test("active state changes continue to use deltas")
func activeStateChangesUseDeltas() {
    #expect(!agentWireNeedsAuthoritativeClear(
        previous: [.working, .off, .off],
        current: [.waiting, .working, .attention]
    ))
    #expect(!agentWireNeedsAuthoritativeClear(
        previous: [.off, .off],
        current: [.off, .off]
    ))
}

@Test("terminal Agent Wire changes force a snapshot even when the legacy base stays off")
func terminalStateMovesAndClearsUseSnapshots() throws {
    let completeAtOne = try CodexMicroSnapshot(
        generation: 1,
        slots: [.complete, .idle, .unassigned, .unassigned, .unassigned, .unassigned],
        selectedSlot: 0
    )
    let completeAtThree = try CodexMicroSnapshot(
        generation: 2,
        slots: [.idle, .unassigned, .complete, .unassigned, .unassigned, .unassigned],
        selectedSlot: 2
    )
    let cleared = try CodexMicroSnapshot(
        generation: 3,
        slots: [.idle, .idle, .unassigned, .unassigned, .unassigned, .unassigned],
        selectedSlot: nil
    )
    #expect(agentWireNeedsAuthoritativeSnapshot(
        previous: completeAtOne, current: completeAtThree
    ))
    #expect(agentWireNeedsAuthoritativeSnapshot(
        previous: completeAtThree, current: cleared
    ))
    #expect(!agentWireNeedsAuthoritativeSnapshot(
        previous: completeAtOne, current: completeAtOne
    ))
}

@Test("v2 prefix changes stay atomic while ordinary one-slot changes use deltas")
func v2SnapshotSelectionPolicy() throws {
    let previous = try CodexMicroSnapshot(
        generation: 1,
        slots: [.idle, .idle, .idle, .complete, .unassigned, .unassigned],
        selectedSlot: 3
    )
    let shrunk = try CodexMicroSnapshot(
        generation: 2,
        slots: [.idle, .idle, .idle, .unassigned, .unassigned, .unassigned],
        selectedSlot: nil
    )
    let samePrefixDelta = try CodexMicroSnapshot(
        generation: 3,
        slots: [.thinking, .idle, .idle, .complete, .unassigned, .unassigned],
        selectedSlot: 3
    )
    let oldConfiguration = try AgentWireV2Configuration(
        activeKeyCount: 4, features: [.slotLights], brightnessLevel: 15
    )
    let newConfiguration = try AgentWireV2Configuration(
        activeKeyCount: 3, features: [.slotLights], brightnessLevel: 15
    )
    #expect(agentWireV2NeedsSnapshot(
        previous: previous,
        current: shrunk,
        previousConfiguration: oldConfiguration,
        currentConfiguration: newConfiguration,
        snapshotSynced: true
    ))
    #expect(!agentWireV2NeedsSnapshot(
        previous: previous,
        current: samePrefixDelta,
        previousConfiguration: oldConfiguration,
        currentConfiguration: oldConfiguration,
        snapshotSynced: true
    ))
    #expect(agentWireV2NeedsSnapshot(
        previous: nil,
        current: samePrefixDelta,
        previousConfiguration: nil,
        currentConfiguration: oldConfiguration,
        snapshotSynced: false
    ))
}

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

@Test("v2 proof loss escalates without renegotiating on the first two failures")
func v2ProofLossUsesGraduatedRecovery() {
    #expect(bluetoothV2ProofRecoveryAction(failureCount: 0) == .snapshot)
    #expect(bluetoothV2ProofRecoveryAction(failureCount: 1) == .wakeAndSnapshot)
    #expect(bluetoothV2ProofRecoveryAction(failureCount: 2) == .renegotiate)
    #expect(bluetoothV2ProofRecoveryAction(failureCount: 9) == .renegotiate)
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

@Test("a preserved v2 diagnostic session keeps its firmware lease alive")
func preservedV2DiagnosticsKeepHeartbeat() {
    #expect(BluetoothDiagnosticHeartbeatPolicy.shouldSendV2Heartbeat(
        diagnosticCaptureActive: true,
        diagnosticV2SessionPreserved: true,
        v2Advertised: true,
        v2Armed: true,
        hasSnapshot: true
    ))
    #expect(!BluetoothDiagnosticHeartbeatPolicy.shouldSendV2Heartbeat(
        diagnosticCaptureActive: true,
        diagnosticV2SessionPreserved: false,
        v2Advertised: true,
        v2Armed: true,
        hasSnapshot: true
    ))
    #expect(!BluetoothDiagnosticHeartbeatPolicy.shouldSendV2Heartbeat(
        diagnosticCaptureActive: true,
        diagnosticV2SessionPreserved: true,
        v2Advertised: true,
        v2Armed: false,
        hasSnapshot: true
    ))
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

private let testFirmwareIdentity = BluetoothFirmwareIdentity(
    bootId: 7,
    buildId: 0x1234ABCD,
    capability: .safe5Bit,
    supportsAgentWireV2: true
)

@Test("recovering rebuilding ready is one soft HID epoch with one replay")
func softHIDRecoveryCoalescesTransitions() {
    var recovery = BluetoothV2RecoveryState()
    let recoveringStarted = recovery.beginSoftRecovery()
    let rebuildingStarted = recovery.beginSoftRecovery()
    let readyStarted = recovery.beginSoftRecovery()
    #expect(recoveringStarted)
    #expect(!rebuildingStarted)
    #expect(!readyStarted)
    #expect(recovery.hostHIDEpoch == 1)
    let firstReplay = recovery.claimSoftReplay()
    let duplicateReplay = recovery.claimSoftReplay()
    #expect(firstReplay)
    #expect(!duplicateReplay)
    #expect(recovery.softReplayCount == 1)
    #expect(recovery.phase == .softSnapshotSent(epoch: 1))
}

@Test("same firmware HELLO is capability evidence during soft recovery")
func sameFirmwareHelloPreservesSoftSession() {
    var recovery = BluetoothV2RecoveryState()
    let initialHello = recovery.receiveHello(
        identity: testFirmwareIdentity, sessionArmed: true
    )
    #expect(initialHello == .capabilityEvidence)
    recovery.beginSoftRecovery()
    let replay = recovery.claimSoftReplay()
    #expect(replay)

    let recoveryHello = recovery.receiveHello(
        identity: testFirmwareIdentity, sessionArmed: true
    )
    #expect(recoveryHello == .capabilityEvidence)
    #expect(recovery.phase == .softSnapshotSent(epoch: 1))
    #expect(recovery.helloCount == 2)
    #expect(recovery.coalescedHelloCount == 1)
}

@Test("duplicate HELLO in one epoch does not repeat hard negotiation")
func duplicateHelloIsCoalesced() {
    var recovery = BluetoothV2RecoveryState()
    _ = recovery.receiveHello(identity: testFirmwareIdentity, sessionArmed: true)
    let changed = BluetoothFirmwareIdentity(
        bootId: 8,
        buildId: testFirmwareIdentity.buildId,
        capability: testFirmwareIdentity.capability,
        supportsAgentWireV2: true
    )
    let changedHello = recovery.receiveHello(identity: changed, sessionArmed: true)
    let duplicateHello = recovery.receiveHello(identity: changed, sessionArmed: false)
    #expect(changedHello == .hardNegotiate)
    #expect(duplicateHello == .capabilityEvidence)
    #expect(recovery.phase == .hardNegotiating)
    #expect(recovery.coalescedHelloCount == 1)
}

@Test("only latest snapshot receipt completes a soft recovery")
func latestReceiptCompletesSoftRecovery() {
    var recovery = BluetoothV2RecoveryState()
    recovery.beginSoftRecovery()
    let replay = recovery.claimSoftReplay()
    #expect(replay)
    // Stale/unmatched receipts never call the state transition.
    #expect(recovery.phase == .softSnapshotSent(epoch: 1))
    recovery.acceptLatestSnapshotReceipt()
    #expect(recovery.phase == .none)
}

@Test("repeated HID rebuild stress never escalates an unchanged firmware")
func repeatedHIDRebuildStressStaysSoft() {
    var recovery = BluetoothV2RecoveryState()
    let initial = recovery.receiveHello(
        identity: testFirmwareIdentity, sessionArmed: true
    )
    #expect(initial == .capabilityEvidence)
    var hardNegotiations = 0
    for _ in 0..<1_000 {
        recovery.beginSoftRecovery()
        _ = recovery.beginSoftRecovery() // rebuilding in the same epoch
        let replay = recovery.claimSoftReplay()
        #expect(replay)
        let hello = recovery.receiveHello(
            identity: testFirmwareIdentity, sessionArmed: true
        )
        if hello == .hardNegotiate { hardNegotiations += 1 }
        recovery.acceptLatestSnapshotReceipt()
    }
    #expect(recovery.hostHIDEpoch == 1_000)
    #expect(recovery.softReplayCount == 1_000)
    #expect(hardNegotiations == 0)
    #expect(recovery.phase == .none)
}
