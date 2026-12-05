import AgentLightCore
import Testing
@testable import AgentLightHID

@Test("responsive v3 reduces event reports without dropping identity bits", arguments: 0..<10)
func responsiveEventRoundTrip(key: Int) throws {
    let event = try BluetoothAgentKeyEventV3(key: key, generation: 0x12345678,
        eventSequence: 0xFFFE, firmwareBootID: 0xABCD)
    let reports = try BluetoothFastAgentKeyCodec.reports(event)
    #expect(reports.count == 6)
    if key == 9 {
        #expect(reports.map { $0.reduce(UInt32(0)) { $0 | (1 << ($1 - 0x87)) } } ==
            [884998144, 285999128, 17469472, 555892737, 100671753, 189])
    }
    var decoder = BluetoothAgentKeyChordDecoder()
    var received: [BluetoothAgentKeyEventV3] = []
    for (index, keys) in reports.enumerated() {
        let time = Double(index) * 0.055
        let report = [UInt8(1), 0, 0] + keys.reversed() + Array(repeating: UInt8(0), count: 6 - keys.count)
        let result = decoder.ingest(report: report, at: time, supportsFast: true)
        #expect(result.consumed)
        if let event = result.event { received.append(event) }
        #expect(decoder.ingest(report: report, at: time + 0.01, supportsFast: true).event == nil)
        _ = decoder.ingest(report: [], at: time + 0.04, supportsFast: true)
    }
    #expect(received == [event])
}

@Test("fast event decoder rejects interrupted, missing, reordered and unnegotiated reports")
func responsiveEventFailures() throws {
    let event = try BluetoothAgentKeyEventV3(key: 9, generation: 0x12345678,
        eventSequence: 0xFFFE, firmwareBootID: 0xABCD)
    let reports = try BluetoothFastAgentKeyCodec.reports(event)
    var reordered = reports
    reordered.swapAt(2, 3)
    for stream in [Array(reports.dropFirst()), Array(reports.dropLast()), reordered,
                   Array(reports.prefix(2)) + [[4]] + Array(reports.dropFirst(2))] {
        var decoder = BluetoothAgentKeyChordDecoder()
        for (index, report) in stream.enumerated() {
            #expect(decoder.ingest(report: report, at: Double(index) * 0.055, supportsFast: true).event == nil)
            _ = decoder.ingest(report: [], at: Double(index) * 0.055 + 0.04, supportsFast: true)
        }
    }
    var unnegotiated = BluetoothAgentKeyChordDecoder()
    for (index, report) in reports.enumerated() {
        #expect(unnegotiated.ingest(report: report, at: Double(index) * 0.055).event == nil)
    }
    var timeout = BluetoothAgentKeyChordDecoder()
    _ = timeout.ingest(report: reports[0], at: 0, supportsFast: true)
    for (index, report) in reports.dropFirst().enumerated() {
        #expect(timeout.ingest(report: report, at: 1 + Double(index) * 0.055, supportsFast: true).event == nil)
    }
}

@Test("responsive delta has a checked baseline; refresh carries all state fields")
func responsiveStateFrames() throws {
    let first = try LightingPacketV3.snapshot(PhysicalAgentKeySnapshot(generation: 7, managedMask: 0x205,
        states: [.thinking] + Array(repeating: .unassigned, count: 8) + [.requiresInput], selectedKey: 9),
        features: [.slotLights, .statusBar, .taskSwitching], brightnessLevel: 11, leaseSeconds: 20)
    let next = try LightingPacketV3.snapshot(PhysicalAgentKeySnapshot(generation: 7, managedMask: 0x205,
        states: [.complete] + Array(repeating: .unassigned, count: 8) + [.requiresInput], selectedKey: 9),
        features: [.slotLights, .statusBar, .taskSwitching], brightnessLevel: 11, leaseSeconds: 20)
    let delta = AgentWireV3Encoder.update(next, previous: first, revision: 1)
    #expect(delta[1] == 123 && delta.count == 11)
    var bytes = Array(repeating: UInt8(0), count: 6)
    for bit in 0..<48 { bytes[bit/8] |= ((delta[2+bit/6] >> (bit%6)) & 1) << (bit%8) }
    #expect(Array(bytes.prefix(5)) == [0xE0, 0xB6, 1, 0, 0x30])
    #expect(bytes[5] == LightingPacketV2.checksum([123] + bytes.prefix(5)))
    let refresh = AgentWireV3Encoder.update(next, previous: first, revision: 2, forceRefresh: true)
    #expect(refresh[1] == 124 && refresh.count == 21)
    // A refresh cannot carry binding changes. The caller must assign a new
    // generation; even a mistaken same-generation call must retain all fields.
    let rebound = try LightingPacketV3.snapshot(PhysicalAgentKeySnapshot(generation: 7, managedMask: 0x201,
        states: next.states, selectedKey: 9), features: [.slotLights, .statusBar],
        brightnessLevel: 11, leaseSeconds: 20)
    #expect(AgentWireV3Encoder.update(rebound, previous: first, revision: 3) == AgentWireV3Encoder.encode(rebound))
    for capability in AgentWireCapability.allCases {
        for caps in [true, false] {
            var encoder = AgentWireEncoder(capability: capability)
            let wire = try encoder.encodeLogicalCodes(delta, capsLockOn: caps, insertFullTransitionSpacers: true)
            #expect(wire.allSatisfy { ($0 & 2 != 0) == caps })
            if capability == .full8Bit { #expect(wire.count <= 15) }
            else { #expect(wire.count == 55) }
        }
    }
}

@Test("responsive capability revocation invalidates a symbol token")
func responsiveCapabilityRevocation() throws {
    func hello(_ bits: UInt8) throws -> AgentDiagnosticHello {
        try AgentDiagnosticHello(frame: AgentDiagnosticFrame(type: .hello, nonce: 0,
            payload: [1, 1, 0, 2, 1, 0, 0, 0, bits]))
    }
    var gate = AgentWireV3SessionGate()
    gate.observe(try hello(13))
    let token = try #require(gate.token)
    #expect(gate.responsive)
    gate.observe(try hello(5))
    #expect(!gate.responsive && !gate.allows(token))
}

@Test("physical proof preserves all ten keys and distinguishes unknown factory RGB")
func responsivePhysicalProof() throws {
    let snapshot = try PhysicalAgentKeySnapshot(generation: 7, managedMask: 0x205,
        states: [.thinking] + Array(repeating: .unassigned, count: 8) + [.requiresInput], selectedKey: 9)
    let packet = try LightingPacketV3.snapshot(snapshot, features: [.slotLights, .taskSwitching], leaseSeconds: 20)
    let frame = try AgentDiagnosticFrame(type: .physicalProof, nonce: 17,
        payload: packet.encode() + [3, 0, 1, 9, 255, 109, 0, 1])
    let proof = try PhysicalDiagnosticProof(frame: frame)
    #expect(proof.packet.managedMask == 0x205 && proof.packet.selectedKey == 9)
    #expect(proof.revision == 3 && proof.active && proof.key == 9 && proof.rgb == [255, 109, 0])
    let factory = try PhysicalDiagnosticProof(frame: AgentDiagnosticFrame(type: .physicalProof, nonce: 18,
        payload: packet.encode() + [3, 0, 1, 8, 0, 0, 0, 0]))
    #expect(factory.rgb == nil)
    var corrupted = frame.bytes
    corrupted[27] ^= 1
    #expect(throws: AgentDiagnosticWireError.invalidCRC) { try AgentDiagnosticFrame.decode(bytes: corrupted) }
}

@Test("preparing a long press never routes before the final confirmation report")
func responsivePreparedLongPress() throws {
    let event = try BluetoothAgentKeyEventV3(key: 9, generation: 7, eventSequence: 1, firmwareBootID: 2)
    let reports = try BluetoothFastAgentKeyCodec.reports(event)
    var decoder = BluetoothAgentKeyChordDecoder()
    for (index, report) in reports.dropLast().enumerated() {
        let time = 0.225 + Double(index) * 0.055
        #expect(decoder.ingest(report: report, at: time, supportsFast: true).event == nil)
        _ = decoder.ingest(report: [], at: time + 0.04, supportsFast: true)
    }
    var releasedEarly = decoder
    _ = releasedEarly.ingest(report: [0x1E], at: 0.49, supportsFast: true) // One ordinary digit tap.
    #expect(releasedEarly.ingest(report: reports.last!, at: 0.50, supportsFast: true).event == nil)
    #expect(decoder.ingest(report: reports.last!, at: 0.50, supportsFast: true).event == event)
}
