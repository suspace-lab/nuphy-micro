import AgentLightCore
import Testing
@testable import AgentLightHID

@Test("diagnostic frames round-trip through released HID usages")
func diagnosticFrameRoundTrip() throws {
    let frame = try AgentDiagnosticFrame(type: .renderProof, nonce: 73, payload: [0, 7, 0xA5, 0xFF])
    var decoder = AgentDiagnosticFrameDecoder()
    var output: [AgentDiagnosticDecodeEvent] = []
    for (index, usage) in frame.usages.enumerated() {
        output += decoder.ingest(report: [0, usage], at: Double(index) * 0.01)
        output += decoder.ingest(report: [0], at: Double(index) * 0.01 + 0.005)
    }
    #expect(output == [.frame(frame)])
}

@Test("diagnostic decoder ignores shared-endpoint report ID on releases")
func diagnosticFrameRoundTripWithKeyboardReportID() throws {
    let frame = try AgentDiagnosticFrame(type: .hello, nonce: 0, payload: [1, 12, 0, 2])
    var decoder = AgentDiagnosticFrameDecoder()
    var output: [AgentDiagnosticDecodeEvent] = []
    for (index, usage) in frame.usages.enumerated() {
        var pressed = Array(repeating: UInt8(0), count: 9)
        pressed[0] = 1
        pressed[3] = usage
        output += decoder.ingest(report: pressed, at: Double(index) * 0.06)
        output += decoder.ingest(
            report: [1, 0, 0, 0, 0, 0, 0, 0, 0],
            at: Double(index) * 0.06 + 0.045
        )
    }
    #expect(output == [.frame(frame)])
}

@Test("diagnostic decoder permits ACK battery and Agent Key reports between symbols")
func diagnosticFrameAllowsProtocolInterleaving() throws {
    let frame = try AgentDiagnosticFrame(
        type: .stateProof,
        nonce: 7,
        payload: Array(0..<28)
    )
    let interleaved: [UInt8] = [
        BluetoothAgentKeyUsage.revision5ActiveAcknowledgment,
        BluetoothBatteryTelemetryDecoder.digitBase,
        BluetoothAgentKeyUsage.base,
        BluetoothAgentKeyUsage.keyPathProbe,
    ]
    var decoder = AgentDiagnosticFrameDecoder()
    var output: [AgentDiagnosticDecodeEvent] = []
    for (index, usage) in frame.usages.enumerated() {
        output += decoder.ingest(
            report: [1, 0, 0, usage, 0, 0, 0, 0, 0],
            at: Double(index) * 0.02
        )
        if index < interleaved.count {
            output += decoder.ingest(
                report: [1, 0, 0, interleaved[index], 0, 0, 0, 0, 0],
                at: Double(index) * 0.02 + 0.005
            )
        }
        output += decoder.ingest(
            report: [1, 0, 0, 0, 0, 0, 0, 0, 0],
            at: Double(index) * 0.02 + 0.01
        )
    }
    #expect(output == [.frame(frame)])
}

@Test("diagnostic decoder preserves legacy codes outside a valid sync header")
func diagnosticLegacyCompatibility() {
    var decoder = AgentDiagnosticFrameDecoder(timeout: 0.1)
    let base = BluetoothAgentKeyUsage.diagnosticBase
    #expect(decoder.ingest(report: [base + 5], at: 0) == [.legacy(5)])
    #expect(decoder.ingest(report: [base + 7], at: 0.01).isEmpty)
    #expect(decoder.ingest(report: [base + 0], at: 0.02).isEmpty)
    #expect(decoder.expire(at: 0.2) == [.legacy(7), .legacy(0)])
}

@Test("diagnostic decoder fails closed on CRC, interruption, timeout and oversize")
func diagnosticFrameFailures() throws {
    let base = BluetoothAgentKeyUsage.diagnosticBase
    var corrupt = try AgentDiagnosticFrame(type: .hello, nonce: 1, payload: [1]).symbols
    corrupt[corrupt.count - 1] ^= 1
    var crcDecoder = AgentDiagnosticFrameDecoder()
    let crcOutput = corrupt.enumerated().flatMap {
        crcDecoder.ingest(report: [base + $0.element], at: Double($0.offset) * 0.01)
    }
    #expect(crcOutput == [.rejected(.invalidCRC)])

    var interrupted = AgentDiagnosticFrameDecoder()
    for (index, symbol) in AgentDiagnosticWireCodec.syncSymbols.enumerated() {
        _ = interrupted.ingest(report: [base + symbol], at: Double(index) * 0.01)
    }
    #expect(interrupted.ingest(report: [0x04], at: 0.05) == [.rejected(.interrupted)])

    var sharedEndpointInterrupted = AgentDiagnosticFrameDecoder()
    for (index, symbol) in AgentDiagnosticWireCodec.syncSymbols.enumerated() {
        _ = sharedEndpointInterrupted.ingest(
            report: [1, 0, 0, base + symbol, 0, 0, 0, 0, 0],
            at: Double(index) * 0.01
        )
    }
    #expect(sharedEndpointInterrupted.ingest(
        report: [1, 0, 0, 0x04, 0, 0, 0, 0, 0], at: 0.05
    ) == [.rejected(.interrupted)])

    var timedOut = AgentDiagnosticFrameDecoder(timeout: 0.1)
    for (index, symbol) in AgentDiagnosticWireCodec.syncSymbols.enumerated() {
        _ = timedOut.ingest(report: [base + symbol], at: Double(index) * 0.01)
    }
    _ = timedOut.ingest(report: [base], at: 0.04)
    #expect(timedOut.expire(at: 0.2) == [.rejected(.timedOut)])

    var oversize = AgentDiagnosticWireCodec.syncSymbols
    for byte in [UInt8(1), AgentDiagnosticFrameType.hello.rawValue, 33] {
        oversize += [(byte >> 6) & 3, (byte >> 3) & 7, byte & 7]
    }
    var oversizeDecoder = AgentDiagnosticFrameDecoder()
    let oversizeOutput = oversize.enumerated().flatMap {
        oversizeDecoder.ingest(report: [base + $0.element], at: Double($0.offset) * 0.01)
    }
    #expect(oversizeOutput == [.rejected(.payloadTooLarge(33))])
}

@Test("typed diagnostic HELLO, receipt and state proof payloads decode")
func diagnosticTypedPayloads() throws {
    let hello = try AgentDiagnosticHello(frame: AgentDiagnosticFrame(
        type: .hello, nonce: 0, payload: [1, 12, 0, 2, 0x29, 0x08, 0x26, 0x20]
    ))
    #expect(hello.firmwareBootId == 12)
    #expect(hello.capability == .safe5Bit)
    #expect(hello.firmwareBuildId == 0x20260829)
    #expect(!hello.supportsAgentWireV2)
    #expect(!hello.supportsDiagnostics)

    let v2Hello = try AgentDiagnosticHello(frame: AgentDiagnosticFrame(
        type: .hello, nonce: 0,
        payload: [1, 12, 0, 2, 0x29, 0x08, 0x26, 0x20, 0x01]
    ))
    #expect(v2Hello.supportsAgentWireV2)
    #expect(!v2Hello.supportsDiagnostics)

    let diagnosticHello = try AgentDiagnosticHello(frame: AgentDiagnosticFrame(
        type: .hello, nonce: 0,
        payload: [1, 12, 0, 2, 0x29, 0x08, 0x26, 0x20, 0x03]
    ))
    #expect(diagnosticHello.supportsAgentWireV2)
    #expect(diagnosticHello.supportsDiagnostics)

    let receipt = try AgentDiagnosticCommitReceipt(frame: AgentDiagnosticFrame(
        type: .commitReceipt, nonce: 9,
        payload: [81, 0, 0, 0, 2, 0xB8, 0x6F, 0xFF]
    ))
    #expect(receipt.commitSequence == 81)
    #expect(receipt.stateDigest == 0x6FB8)
    #expect(receipt.lastRejectReason == nil)

    let state = try AgentDiagnosticState(
        states: [.off, .working, .waiting, .attention, .off, .attention, .waiting, .working, .off, .working],
        activeKeyCount: 6, features: [.slotLights, .statusBar, .taskSwitching],
        selectedKey: 4,
        events: [.complete, nil, .cancelled, nil, nil, .notification, nil, nil, nil, nil],
        synced: true, wireCapability: .safe5Bit
    )
    let proof = try AgentDiagnosticStateProof(frame: AgentDiagnosticFrame(
        type: .stateProof, nonce: 9,
        payload: state.canonicalBytes + [81, 0, 0, 0] + Array(repeating: 5, count: 10)
    ))
    #expect(proof.state == state)
    #expect(proof.commitSequence == 81)
    #expect(proof.eventRemainingMs == Array(repeating: 500, count: 10))

    let v2Snapshot = try CodexMicroSnapshot(
        generation: 1,
        slots: [.idle, .complete, .thinking, .unassigned, .unassigned, .unassigned],
        selectedSlot: 1
    )
    let v2Configuration = try AgentWireV2Configuration(
        activeKeyCount: 3,
        features: [.slotLights, .statusBar, .taskSwitching],
        brightnessLevel: 12
    )
    let v2State = try AgentDiagnosticState(
        states: [.off, .off, .working, .off, .off, .off, .off, .off, .off, .off],
        activeKeyCount: 3,
        features: [.slotLights, .statusBar, .taskSwitching],
        selectedKey: 1,
        events: [.complete, nil, nil, nil, nil, nil, nil, nil, nil, nil],
        synced: true,
        wireCapability: .full8Bit
    )
    let v2Digest = AgentWireV2Encoder.stateDigest(
        snapshot: v2Snapshot, configuration: v2Configuration
    )
    let v2Flags: UInt8 = 0x07 // authoritative, synced, selected slot 1
    let v2Brightness: UInt8 = 3 | (12 << 3)
    let v2Proof = try AgentDiagnosticStateProof(frame: AgentDiagnosticFrame(
        type: .stateProof, nonce: 10,
        payload: v2State.canonicalBytes + [81, 0, 0, 0] +
            Array(repeating: 0, count: 10) +
            [UInt8(truncatingIfNeeded: v2Digest), UInt8(truncatingIfNeeded: v2Digest >> 8),
             v2Flags, v2Brightness]
    ))
    #expect(v2Proof.v2StateDigest == v2Digest)
    #expect(v2Proof.v2Authoritative == true)
    #expect(v2Proof.v2Synced == true)
    #expect(v2Proof.v2SelectedSlot == 1)
    #expect(v2Proof.v2ActiveKeyCount == 3)
    #expect(v2Proof.v2BrightnessLevel == 12)

    let render = try AgentDiagnosticRenderProof(frame: AgentDiagnosticFrame(
        type: .renderProof, nonce: 9,
        payload: [
            4, 1, 3, 0, 0, 0, 1, 1,
            48, 48, 48, 112, 21, 21, 21,
            7, 0, 0, 0, 0x39, 0x30, 0, 0,
        ]
    ))
    #expect(render.slot == 4)
    #expect(render.owner == .agent)
    #expect(render.layer == .selectedOverlay)
    #expect(render.rgbAfterScale == .init(red: 21, green: 21, blue: 21))
    #expect(render.renderSequence == 7)
    #expect(render.lastPWMFlushTick == 12_345)

    let releaseFade = try AgentDiagnosticRenderProof(frame: AgentDiagnosticFrame(
        type: .renderProof, nonce: 10,
        payload: [
            2, 1, 1, 0, 0, 0, 0, 5,
            0, 255, 76, 143, 0, 143, 42,
            8, 0, 0, 0, 0x3A, 0x30, 0, 0,
        ]
    ))
    #expect(releaseFade.effect == .releaseFade)

    var pages: [UInt8: AgentDiagnosticCounterPage] = [:]
    for page in UInt8(0)...3 {
        let values = (0..<7).map { UInt32(Int(page) * 10 + $0) }
        let payload = [page] + values.flatMap { value in
            [
                UInt8(truncatingIfNeeded: value),
                UInt8(truncatingIfNeeded: value >> 8),
                UInt8(truncatingIfNeeded: value >> 16),
                UInt8(truncatingIfNeeded: value >> 24),
            ]
        }
        pages[page] = try AgentDiagnosticCounterPage(frame: AgentDiagnosticFrame(
            type: .counters, nonce: 9, payload: payload
        ))
    }
    let v2CounterValues: [UInt32] = [1, 2, 3, 4, 5, 6, 7]
    let v2CounterPayload = [UInt8(4)] + v2CounterValues.flatMap { value in
        [
            UInt8(truncatingIfNeeded: value),
            UInt8(truncatingIfNeeded: value >> 8),
            UInt8(truncatingIfNeeded: value >> 16),
            UInt8(truncatingIfNeeded: value >> 24),
        ]
    }
    pages[4] = try AgentDiagnosticCounterPage(frame: AgentDiagnosticFrame(
        type: .counters, nonce: 9, payload: v2CounterPayload
    ))
    let counters = try AgentDiagnosticCounters(pages: pages)
    #expect(counters.observedRawChanges == 0)
    #expect(counters.committedMetadata == 10)
    #expect(counters.rejectedPacketsByReason == [20, 21, 22, 23, 24, 25, 26, 30, 31, 32])
    #expect(counters.lastLogical == 33)
    #expect(counters.lastRejectReason == 34)
    #expect(counters.diagnosticMode)
    #expect(counters.v2HelloCount == 1)
    #expect(counters.v2CommittedSnapshots == 2)
    #expect(counters.v2CommittedDeltas == 3)
    #expect(counters.v2CommittedConfigurations == 4)
    #expect(counters.v2StateExpirations == 5)
    #expect(counters.v2ReleaseCount == 6)
    #expect(counters.v2LastUpdateTick == 7)
}
