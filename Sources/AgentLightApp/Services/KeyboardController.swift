import AgentLightCore
import AgentLightHID

actor KeyboardController {
    private let transport = NuPhyHIDTransport()

    func connectionStates() -> AsyncStream<NuPhyHIDConnectionState> {
        transport.connectionStates
    }

    func agentKeys() -> AsyncStream<Int> {
        transport.agentKeys
    }

    func enhancedAcknowledgments() -> AsyncStream<Bool> {
        transport.enhancedAcknowledgments
    }

    func batteryStates() -> AsyncStream<NuPhyBatteryState> {
        transport.batteryStates
    }

    func diagnosticEvents() -> AsyncStream<AgentDiagnosticDecodeEvent> {
        transport.diagnosticEvents
    }

    func diagnosticSymbols() -> AsyncStream<UInt8> {
        transport.diagnosticSymbols
    }

    func agentWireTransmissions() -> AsyncStream<AgentWireTransmission> {
        transport.agentWireTransmissions
    }

    func refresh() {
        transport.refresh()
    }

    func rebuildSession() {
        transport.rebuildSession()
    }

    func setAgentWireCapability(_ capability: AgentWireCapability) throws {
        try transport.setAgentWireCapability(capability)
    }

    func send(_ command: AgentLightCommand) throws {
        try transport.send(command)
    }

    func sendAgentWireV3(_ packet: LightingPacketV3, txSequence: UInt32? = nil) throws {
        try transport.sendAgentWireV3(packet, txSequence: txSequence)
    }

    func sendBluetoothLighting(_ frame: BluetoothLightingFrame?) throws {
        try transport.sendBluetoothLighting(frame)
    }

    func sendAgentSnapshot(_ states: [AgentWireState], txSequence: UInt32? = nil) throws {
        try transport.sendAgentSnapshot(states, txSequence: txSequence)
    }

    func sendAgentRecoverySnapshot(_ states: [AgentWireState], txSequence: UInt32? = nil) throws {
        try transport.sendAgentRecoverySnapshot(states, txSequence: txSequence)
    }

    func sendAgentDelta(
        keyIndex: Int,
        state: AgentWireState,
        txSequence: UInt32? = nil
    ) throws {
        try transport.sendAgentDelta(keyIndex: keyIndex, state: state, txSequence: txSequence)
    }

    func sendAgentEvent(
        keyIndex: Int,
        event: AgentWireEvent,
        txSequence: UInt32? = nil
    ) throws {
        try transport.sendAgentEvent(keyIndex: keyIndex, event: event, txSequence: txSequence)
    }

    func sendAgentRecoveryEvent(
        keyIndex: Int,
        event: AgentWireEvent,
        txSequence: UInt32? = nil
    ) throws {
        try transport.sendAgentRecoveryEvent(
            keyIndex: keyIndex, event: event, txSequence: txSequence
        )
    }

    func sendAgentControl(_ control: AgentWireControl, txSequence: UInt32? = nil) throws {
        try transport.sendAgentControl(control, txSequence: txSequence)
    }

    func sendAgentMetadata(_ metadata: AgentWireMetadata, txSequence: UInt32? = nil) throws {
        try transport.sendAgentMetadata(metadata, txSequence: txSequence)
    }

    func sendAgentWireV2Hello(txSequence: UInt32? = nil) throws {
        try transport.sendAgentWireV2Hello(txSequence: txSequence)
    }

    func sendAgentWireV2Snapshot(
        _ snapshot: CodexMicroSnapshot,
        txSequence: UInt32? = nil
    ) throws {
        try transport.sendAgentWireV2Snapshot(snapshot, txSequence: txSequence)
    }

    func sendAgentWireV2RecoverySnapshot(
        _ snapshot: CodexMicroSnapshot,
        txSequence: UInt32? = nil
    ) throws {
        try transport.sendAgentWireV2RecoverySnapshot(snapshot, txSequence: txSequence)
    }

    func sendAgentWireV2Delta(
        slot: Int,
        state: CodexMicroSlotState,
        txSequence: UInt32? = nil
    ) throws {
        try transport.sendAgentWireV2Delta(slot: slot, state: state, txSequence: txSequence)
    }

    func sendAgentWireV2Configuration(
        activeKeyCount: Int,
        features: LightingFeatureFlags,
        brightnessLevel: UInt8,
        txSequence: UInt32? = nil
    ) throws {
        try transport.sendAgentWireV2Configuration(
            activeKeyCount: activeKeyCount,
            features: features,
            brightnessLevel: brightnessLevel,
            txSequence: txSequence
        )
    }

    func sendAgentWireV2Control(
        _ control: AgentWireV2FrameKind,
        txSequence: UInt32? = nil
    ) throws {
        try transport.sendAgentWireV2Control(control, txSequence: txSequence)
    }

    func sendAgentDiagnosticRequest(
        kind: AgentDiagnosticRequestKind,
        option: Int,
        nonce: Int,
        txSequence: UInt32? = nil
    ) throws {
        try transport.sendAgentDiagnosticRequest(
            kind: kind, option: option, nonce: nonce, txSequence: txSequence
        )
    }

    func injectAgentWireFault(_ fault: AgentWireFaultInjection) throws {
        try transport.injectAgentWireFault(fault)
    }
}
