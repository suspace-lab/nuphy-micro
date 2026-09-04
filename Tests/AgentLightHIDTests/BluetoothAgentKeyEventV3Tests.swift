import AgentLightCore
import Testing
@testable import AgentLightHID

@Test("BLE ten-key events round-trip without using battery usages", arguments: 0..<10)
func bluetoothAgentKeyV3RoundTrip(key: Int) throws {
    let event = try BluetoothAgentKeyEventV3(
        key: key, generation: 0x12345678, eventSequence: 0xFFFE, firmwareBootID: 0xABCD
    )
    let frame = try event.frame()
    if key == 9 {
        // Shared byte-for-byte with firmware/tests/test_control.c.
        #expect(frame.bytes == [0x01, 0x07, 0x09, 0x00, 0x09, 0x78, 0x56,
                                0x34, 0x12, 0xFE, 0xFF, 0xCD, 0xAB, 0x5F])
    }
    #expect(frame.symbols.count == 46)
    #expect(frame.usages.allSatisfy { (0x9D...0xA4).contains($0) })
    var decoder = AgentDiagnosticFrameDecoder()
    var result: [AgentDiagnosticDecodeEvent] = []
    for (index, usage) in frame.usages.enumerated() {
        result += decoder.ingest(report: [1, 0, 0, usage, 0, 0, 0, 0, 0], at: Double(index) * 0.06)
        result += decoder.ingest(report: [1, 0, 0, 0, 0, 0, 0, 0, 0], at: Double(index) * 0.06 + 0.03)
    }
    #expect(result == [.frame(frame)])
    #expect(try BluetoothAgentKeyEventV3(frame: AgentDiagnosticFrame.decode(bytes: frame.bytes)) == event)
}

@Test("BLE ten-key event payload fails closed")
func bluetoothAgentKeyV3Malformed() throws {
    let event = try BluetoothAgentKeyEventV3(key: 9, generation: 1, eventSequence: 2, firmwareBootID: 3)
    let frame = try event.frame()
    for length in 0..<9 {
        let short = try AgentDiagnosticFrame(type: .agentKeyV3, nonce: 0, payload: Array(frame.payload.prefix(length)))
        #expect(throws: BluetoothAgentKeyEventV3Error.self) { try BluetoothAgentKeyEventV3(frame: short) }
    }
    for badFrame in [
        try AgentDiagnosticFrame(type: .hello, nonce: 0, payload: frame.payload),
        try AgentDiagnosticFrame(type: .agentKeyV3, nonce: 1, payload: frame.payload),
        try AgentDiagnosticFrame(type: .agentKeyV3, nonce: 0, payload: frame.payload + [0]),
        try AgentDiagnosticFrame(type: .agentKeyV3, nonce: 0, payload: [10] + frame.payload.dropFirst())
    ] {
        #expect(throws: BluetoothAgentKeyEventV3Error.self) { try BluetoothAgentKeyEventV3(frame: badFrame) }
    }
    var corrupt = frame.bytes
    corrupt[5] ^= 1
    #expect(throws: AgentDiagnosticWireError.invalidCRC) { try AgentDiagnosticFrame.decode(bytes: corrupt) }
    #expect(throws: BluetoothAgentKeyEventV3Error.invalidKey(-1)) {
        try BluetoothAgentKeyEventV3(key: -1, generation: 0, eventSequence: 0, firmwareBootID: 0)
    }
}

@Test("BLE ten-key input requires proven ownership and fresh sequence")
func bluetoothAgentKeyV3Acceptance() throws {
    let snapshot = try PhysicalAgentKeySnapshot(
        generation: 7, managedMask: 0x201,
        states: [.unassigned, .thinking, .unassigned, .unassigned, .unassigned,
                 .unassigned, .unassigned, .unassigned, .unassigned, .requiresInput]
    )
    var filter = BluetoothAgentKeyEventV3Filter()
    func event(_ sequence: UInt16, key: Int = 9, generation: UInt32 = 7, boot: UInt16 = 12) throws -> BluetoothAgentKeyEventV3 {
        try BluetoothAgentKeyEventV3(key: key, generation: generation, eventSequence: sequence, firmwareBootID: boot)
    }
    let valid = try event(0xFFFE)
    let noCapability = filter.accept(valid, negotiated: false, firmwareBootID: 12, provenSnapshot: snapshot, taskSwitching: true)
    let noProof = filter.accept(valid, negotiated: true, firmwareBootID: 12, provenSnapshot: nil, taskSwitching: true)
    let disabled = filter.accept(valid, negotiated: true, firmwareBootID: 12, provenSnapshot: snapshot, taskSwitching: false)
    #expect(!noCapability && !noProof && !disabled)
    for invalid in [try event(100, key: 0), try event(100, key: 1), try event(100, generation: 6), try event(100, boot: 13)] {
        let accepted = filter.accept(invalid, negotiated: true, firmwareBootID: 12, provenSnapshot: snapshot, taskSwitching: true)
        #expect(!accepted)
    }
    for (sequence, expected) in [(UInt16(0xFFFE), true), (0xFFFE, false), (0xFFFF, true), (0, true), (0xFFFF, false), (0x8000, false), (1, true)] {
        let accepted = filter.accept(try event(sequence), negotiated: true, firmwareBootID: 12, provenSnapshot: snapshot, taskSwitching: true)
        #expect(accepted == expected)
    }
}

@Test("BLE event watermark survives remapping and resets only with the connection")
func bluetoothAgentKeyV3Remapping() throws {
    func snapshot(_ generation: UInt32) throws -> PhysicalAgentKeySnapshot {
        try PhysicalAgentKeySnapshot(generation: generation, managedMask: 0x3FF,
                                     states: Array(repeating: .idle, count: 10))
    }
    func event(_ sequence: UInt16, generation: UInt32, boot: UInt16 = 12) throws -> BluetoothAgentKeyEventV3 {
        try BluetoothAgentKeyEventV3(key: 9, generation: generation, eventSequence: sequence, firmwareBootID: boot)
    }
    var filter = BluetoothAgentKeyEventV3Filter()
    let first = filter.accept(try event(10, generation: 7), negotiated: true, firmwareBootID: 12,
                              provenSnapshot: try snapshot(7), taskSwitching: true)
    let replay = filter.accept(try event(10, generation: 8), negotiated: true, firmwareBootID: 12,
                               provenSnapshot: try snapshot(8), taskSwitching: true)
    let stale = filter.accept(try event(12, generation: 7), negotiated: true, firmwareBootID: 12,
                              provenSnapshot: try snapshot(8), taskSwitching: true)
    let next = filter.accept(try event(11, generation: 8), negotiated: true, firmwareBootID: 12,
                             provenSnapshot: try snapshot(8), taskSwitching: true)
    #expect(first && !replay && !stale && next)
    filter = BluetoothAgentKeyEventV3Filter()
    let restarted = filter.accept(try event(0, generation: 1, boot: 13), negotiated: true, firmwareBootID: 13,
                                  provenSnapshot: try snapshot(1), taskSwitching: true)
    #expect(restarted)
}
