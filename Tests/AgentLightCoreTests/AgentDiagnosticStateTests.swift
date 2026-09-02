import Testing
@testable import AgentLightCore

@Test("canonical diagnostic state v1 has stable bytes and CRC16")
func diagnosticStateGoldenVector() throws {
    let state = try AgentDiagnosticState(
        states: [.off, .working, .waiting, .attention, .off, .attention, .waiting, .working, .off, .working],
        activeKeyCount: 6,
        features: [.slotLights, .statusBar, .taskSwitching],
        selectedKey: 4,
        events: [.complete, nil, .cancelled, nil, nil, .notification, nil, nil, nil, nil],
        synced: true,
        wireCapability: .safe5Bit
    )

    #expect(state.canonicalBytes == [
        1, 0xE4, 0x6C, 0x04, 6, 0x07, 4,
        0x25, 0x00, 0x20, 0x0C, 0x00, 1, 2,
    ])
    #expect(state.stateDigest == 0x6FB8)
    #expect(state.stateDigestHex == "6FB8")
    #expect(try AgentDiagnosticState.decodeCanonicalBytes(state.canonicalBytes) == state)
}

@Test("canonical diagnostic state rejects ambiguous values")
func diagnosticStateValidation() {
    #expect(throws: AgentDiagnosticStateError.invalidStateCount(1)) {
        try AgentDiagnosticState(
            states: [.off], activeKeyCount: 1, features: [], selectedKey: nil,
            synced: false, wireCapability: .auto
        )
    }
    #expect(throws: AgentDiagnosticStateError.selectedKeyOutsideActiveRange(4)) {
        try AgentDiagnosticState(
            states: Array(repeating: .off, count: 10), activeKeyCount: 4,
            features: [], selectedKey: 4, synced: false, wireCapability: .auto
        )
    }
    #expect(throws: AgentDiagnosticStateError.unknownFeatureFlags(8)) {
        try AgentDiagnosticState(
            states: Array(repeating: .off, count: 10), activeKeyCount: 0,
            features: .init(rawValue: 8), selectedKey: nil, synced: false, wireCapability: .auto
        )
    }
}

@Test("canonical decoder rejects reserved bits and incompatible schema")
func diagnosticStateDecodeValidation() throws {
    let state = try AgentDiagnosticState(
        states: Array(repeating: .off, count: 10), activeKeyCount: 0,
        features: [], selectedKey: nil, synced: false, wireCapability: .auto
    )
    var reserved = state.canonicalBytes
    reserved[3] = 0x80
    #expect(throws: AgentDiagnosticStateError.nonzeroReservedBits) {
        try AgentDiagnosticState.decodeCanonicalBytes(reserved)
    }
    var future = state.canonicalBytes
    future[0] = 2
    #expect(throws: AgentDiagnosticStateError.incompatibleSchema(2)) {
        try AgentDiagnosticState.decodeCanonicalBytes(future)
    }
    var staleInactiveEvent = state.canonicalBytes
    staleInactiveEvent[9] = 0x04
    #expect(throws: AgentDiagnosticStateError.invalidCanonicalValue) {
        try AgentDiagnosticState.decodeCanonicalBytes(staleInactiveEvent)
    }
}
