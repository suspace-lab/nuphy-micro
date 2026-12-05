import AgentLightCore
import Testing
@testable import AgentLightHID

@Test("BLE v3 packets have bounded FULL/SAFE lengths and preserve Caps Lock")
func bleV3Envelope() throws {
    let snapshot = try PhysicalAgentKeySnapshot(generation: 7, managedMask: 0x205,
        states: [.thinking, .unassigned, .unassigned, .unassigned, .unassigned,
                 .unassigned, .unassigned, .unassigned, .unassigned, .requiresInput], selectedKey: 9)
    let packet = try LightingPacketV3.snapshot(snapshot, features: [.slotLights, .statusBar, .taskSwitching],
                                               brightnessLevel: 11, leaseSeconds: 20)
    let codes = AgentWireV3Encoder.encode(packet)
    #expect(AgentWireV3Encoder.digest(packet) == 46816)
    #expect(codes.count == 30)
    #expect(Array(codes.prefix(2)) == [126, 119])
    #expect(codes.last == 120)
    #expect(codes[2..<29].allSatisfy { $0 < 64 })
    var decoded = Array(repeating: UInt8(0), count: 20)
    for bit in 0..<160 { decoded[bit / 8] |= ((codes[2 + bit / 6] >> (bit % 6)) & 1) << (bit % 8) }
    #expect(decoded == packet.encode())
    for capability in AgentWireCapability.allCases {
        for caps in [false, true] {
            var encoder = AgentWireEncoder(capability: capability)
            let raw = try encoder.encodeLogicalCodes(codes, capsLockOn: caps, insertFullTransitionSpacers: true)
            #expect(raw.allSatisfy { ($0 & 2 != 0) == caps })
            if capability == .safe5Bit { #expect(raw.count == 150) }
            else { #expect(raw.count <= 59) }
        }
    }
    for control in [try LightingPacketV3.heartbeat(generation: 7, leaseSeconds: 20), try .disable(generation: 8)] {
        let compact = AgentWireV3Encoder.encode(control)
        #expect(compact.count == 10)
        #expect(compact[1] == (control.kind == .heartbeat ? 121 : 122))
    }
}

@Test("BLE v3 capability is opt-in and independent of diagnostics")
func bleV3Capability() throws {
    for bits in 0..<8 {
        let hello = try AgentDiagnosticHello(frame: AgentDiagnosticFrame(type: .hello, nonce: 0,
            payload: [1, 2, 0, 2, 0, 0, 0, 0, UInt8(bits)]))
        #expect(hello.supportsAgentWireV3 == (bits & 4 != 0))
    }
    let old = try AgentDiagnosticHello(frame: AgentDiagnosticFrame(type: .hello, nonce: 0,
        payload: [1, 2, 0, 2, 0, 0, 0, 0]))
    #expect(!old.supportsAgentWireV3)
    var gate = AgentWireV3SessionGate()
    #expect(gate.token == nil)
    let v2Only = try AgentDiagnosticHello(frame: AgentDiagnosticFrame(type: .hello, nonce: 0,
        payload: [1, 2, 0, 2, 0, 0, 0, 0, 1]))
    gate.observe(v2Only)
    #expect(gate.token == nil && !gate.responsive)
    let new = try AgentDiagnosticHello(frame: AgentDiagnosticFrame(type: .hello, nonce: 0,
        payload: [1, 2, 0, 2, 0, 0, 0, 0, 5]))
    gate.observe(new)
    let token = try #require(gate.token)
    #expect(gate.allows(token))
    gate.reset()
    #expect(!gate.allows(token) && gate.token == nil)
    gate.observe(new)
    #expect(!gate.allows(token))
    gate.observe(v2Only)
    #expect(gate.token == nil)
    gate.observe(new)
    let current = try #require(gate.token)
    gate.observe(new)
    #expect(gate.allows(current)) // Coalesced HELLO is not a new session.
    gate.observe(old)
    gate.observe(new)
    #expect(!gate.allows(current)) // Revoked tokens must never revive.
    let beforeReboot = try #require(gate.token)
    let rebooted = try AgentDiagnosticHello(frame: AgentDiagnosticFrame(type: .hello, nonce: 0,
        payload: [1, 3, 0, 2, 0, 0, 0, 0, 5]))
    gate.observe(rebooted)
    #expect(!gate.allows(beforeReboot))
    let beforeBuild = try #require(gate.token)
    let rebuilt = try AgentDiagnosticHello(frame: AgentDiagnosticFrame(type: .hello, nonce: 0,
        payload: [1, 3, 0, 2, 1, 0, 0, 0, 5]))
    gate.observe(rebuilt)
    #expect(!gate.allows(beforeBuild))
}

@Test("BLE event chords use unordered reserved usages and complete in 13 reports", arguments: 0..<10)
func bleV3ChordRoundTrip(key: Int) throws {
    let event = try BluetoothAgentKeyEventV3(key: key, generation: 0x12345678, eventSequence: 0xFFFE, firmwareBootID: 0xABCD)
    let chords = try BluetoothAgentKeyChordCodec.reports(event)
    if key == 9 {
        let masks = chords.map { $0.reduce(UInt8(0)) { $0 | (1 << ($1 - 0x9D)) } }
        #expect(masks == [138, 14, 120, 97, 41, 42, 74, 137, 137, 85, 95, 106, 10])
    }
    #expect(chords.count == 13)
    var decoder = BluetoothAgentKeyChordDecoder()
    var output: [BluetoothAgentKeyEventV3] = []
    for (index, chord) in chords.enumerated() {
        #expect((2...6).contains(chord.count))
        #expect(Set(chord).count == chord.count)
        #expect(chord.allSatisfy { (0x9D...0xA4).contains($0) })
        let keys = Array(chord.reversed()) + Array(repeating: UInt8(0), count: 6 - chord.count)
        let report = [UInt8(1), 0, 0] + keys
        let result = decoder.ingest(report: report, at: Double(index) * 0.055)
        #expect(result.consumed)
        if let event = result.event { output.append(event) }
        let duplicate = decoder.ingest(report: report, at: Double(index) * 0.055 + 0.01)
        #expect(duplicate.event == nil)
        _ = decoder.ingest(report: Array(repeating: 0, count: 8), at: Double(index) * 0.055 + 0.04)
    }
    #expect(output == [event])
}

@Test("BLE event chords fail closed on missing chunks, reorder, timeout and ordinary input")
func bleV3ChordFailures() throws {
    let event = try BluetoothAgentKeyEventV3(key: 9, generation: 12345, eventSequence: 65, firmwareBootID: 12)
    let chords = try BluetoothAgentKeyChordCodec.reports(event)
    for missing in 0..<chords.count {
        var decoder = BluetoothAgentKeyChordDecoder()
        for (index, chord) in chords.enumerated() where index != missing {
            let result = decoder.ingest(report: chord, at: Double(index) * 0.055)
            #expect(result.event == nil)
            _ = decoder.ingest(report: [], at: Double(index) * 0.055 + 0.04)
        }
    }
    for interrupted in [true, false] {
        var decoder = BluetoothAgentKeyChordDecoder()
        for (index, chord) in chords.enumerated() {
            if index == 5 && interrupted { _ = decoder.ingest(report: [4], at: 0.26) }
            let now = Double(index) * 0.055 + (!interrupted && index >= 5 ? 1 : 0)
            let result = decoder.ingest(report: chord, at: now)
            #expect(result.event == nil)
            _ = decoder.ingest(report: [], at: now + 0.04)
        }
    }
    var swapped = chords
    swapped.swapAt(2, 3)
    var decoder = BluetoothAgentKeyChordDecoder()
    for (index, chord) in swapped.enumerated() {
        let result = decoder.ingest(report: chord, at: Double(index) * 0.055)
        #expect(result.event == nil)
        _ = decoder.ingest(report: [], at: Double(index) * 0.055 + 0.04)
    }
}

@Test("V3 discovery reaches earlier V3 firmware without accepting V2-only capabilities")
func originalV3Discovery() throws {
    #expect(AgentWireV3Encoder.discoveryHello(useOriginalOpcode: false) == [126, 112])
    #expect(AgentWireV3Encoder.discoveryHello(useOriginalOpcode: true) == AgentWireV2Encoder.encodeHello())
    // The older discovery response must still advertise V3; no six-key state
    // can be sent merely because its HELLO opcode was understood.
    var gate = AgentWireV3SessionGate()
    let v2Only = try AgentDiagnosticHello(frame: AgentDiagnosticFrame(type: .hello, nonce: 0,
        payload: [1, 2, 0, 2, 0, 0, 0, 0, 2]))
    gate.observe(v2Only)
    #expect(gate.token == nil)
}
