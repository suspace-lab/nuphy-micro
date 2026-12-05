import AgentLightCore
import AgentLightHID

actor KeyboardController {
    private let transport = NuPhyHIDTransport()

    func connectionStates() -> AsyncStream<NuPhyHIDConnectionState> {
        transport.connectionStates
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

    func sendAgentWireV3Update(_ packet: LightingPacketV3, previous: LightingPacketV3?,
                              revision: UInt16, forceRefresh: Bool, txSequence: UInt32?) throws {
        try transport.sendAgentWireV3Update(packet, previous: previous, revision: revision,
                                           forceRefresh: forceRefresh, txSequence: txSequence)
    }
    func queryPhysicalV3(nonce: UInt8, key: UInt8) throws {
        try transport.queryPhysicalV3(nonce: nonce, key: key)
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

    func sendAgentWireV3Hello(useOriginalOpcode: Bool = false, txSequence: UInt32? = nil) throws {
        try transport.sendAgentWireV3Hello(useOriginalOpcode: useOriginalOpcode, txSequence: txSequence)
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
