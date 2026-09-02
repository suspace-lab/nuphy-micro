import AgentLightCore
import Testing
@testable import AgentLightHID

@Test("Agent Wire v2 round-trips all six persistent slot states")
func agentWireV2SnapshotRoundTrip() throws {
    let states: [CodexMicroSlotState] = [
        .unassigned, .idle, .thinking, .complete, .requiresInput, .error
    ]
    let logicals = try AgentWireV2Encoder.encodeSnapshot(
        states: states, selectedSlot: 3
    )

    #expect(logicals.count == 6)
    #expect(logicals[0] == AgentWireV2Encoder.versionMarker)
    #expect(logicals[1] == AgentWireV2Encoder.reservedLogicalFirst + 2)
    #expect(AgentWireV2Encoder.isReservedLogical(logicals[0]))
    #expect(AgentWireV2Encoder.isReservedLogical(logicals[1]))
    #expect(AgentWireV2Encoder.isReservedLogical(logicals.last!))
    #expect(try AgentWireV2Encoder.decode(logicals) == .snapshot(
        states: states, selectedSlot: 3
    ))
}

@Test("Agent Wire v2 maps Core feature flags into the compact wire bits")
func agentWireV2ConfigurationRoundTrip() throws {
    let features: LightingFeatureFlags = [.slotLights, .statusBar, .taskSwitching]
    let logicals = try AgentWireV2Encoder.encodeConfiguration(
        activeKeyCount: 4, features: features, brightnessLevel: 9
    )
    #expect(logicals.count == 5)
    #expect(try AgentWireV2Encoder.decode(logicals) == .configuration(
        try AgentWireV2Configuration(
            activeKeyCount: 4, features: features, brightnessLevel: 9
        )
    ))
}

@Test("Agent Wire v2 preserves an effective zero brightness level")
func agentWireV2ZeroBrightnessRoundTrip() throws {
    let logicals = try AgentWireV2Encoder.encodeConfiguration(
        activeKeyCount: 6,
        features: [.slotLights, .statusBar],
        brightnessLevel: 0
    )
    let decoded = try AgentWireV2Encoder.decode(logicals)
    #expect(decoded == .configuration(try AgentWireV2Configuration(
        activeKeyCount: 6,
        features: [.slotLights, .statusBar],
        brightnessLevel: 0
    )))
}

@Test("Agent Wire v2 deltas carry persistent Complete/Error and unassigned clears")
func agentWireV2DeltaRoundTrip() throws {
    for state: CodexMicroSlotState in [.complete, .error, .unassigned] {
        let logicals = try AgentWireV2Encoder.encodeDelta(slot: 2, state: state)
        #expect(logicals.count == 4)
        #expect(try AgentWireV2Encoder.decode(logicals) == .delta(
            slot: 2, state: state
        ))
    }
}

@Test("Agent Wire v2 rejects a corrupted payload before decoding state")
func agentWireV2CRC() throws {
    var logicals = try AgentWireV2Encoder.encodeDelta(slot: 1, state: .complete)
    logicals[2] ^= 1
    #expect(throws: AgentWireV2EncodingError.invalidChecksum) {
        try AgentWireV2Encoder.decode(logicals)
    }
}

@Test("FULL v2 framing inserts a reserved spacer for identical adjacent levels")
func agentWireV2FullTransitionSpacer() throws {
    var encoder = AgentWireEncoder(capability: .full8Bit)
    let raw = try encoder.encodeLogicalCodes(
        [AgentWireV2Encoder.versionMarker, 114, 114],
        capsLockOn: false,
        insertFullTransitionSpacers: true
    )
    #expect(raw.map(AgentWireEncoder.logicalFromFullWireByte) == [
        AgentWireV2Encoder.versionMarker, 114,
        AgentWireV2Encoder.fullTransitionSpacer, 114
    ])
}

@Test("SAFE v2 framing retains one envelope per logical without a FULL spacer")
func agentWireV2SafeEnvelope() throws {
    var encoder = AgentWireEncoder(capability: .safe5Bit)
    let raw = try encoder.encodeLogicalCodes(
        [AgentWireV2Encoder.versionMarker, 114, 114],
        capsLockOn: false,
        insertFullTransitionSpacers: true
    )
    #expect(raw.count == 15)
    #expect(raw.allSatisfy { $0 & 0xe0 == 0 })
}
