import AgentLightCore
import IOKit.hid
import Testing
@testable import AgentLightHID

@Test("enhanced HID codec wraps a complete ten-key Lighting v3 packet")
func enhancedHIDWrapsLightingV3() throws {
    let snapshot = try PhysicalAgentKeySnapshot(
        generation: 91,
        managedMask: 0x03FF,
        states: [
            .thinking, .idle, .complete, .requiresInput, .error,
            .idle, .thinking, .complete, .requiresInput, .error,
        ],
        selectedKey: 6
    )
    let packet = try LightingPacketV3.snapshot(
        snapshot,
        features: [.slotLights, .statusBar, .taskSwitching]
    )
    let report = EnhancedHIDFrameCodec.lighting(packet)

    #expect(report.count == EnhancedHIDFrameCodec.reportSize)
    #expect(Array(report[3..<(3 + LightingPacketV3.byteCount)]) == packet.encode())
    #expect(try LightingPacketV3.decode(Array(report[3..<23])) == packet)
}

@Test("enhanced HID matching is limited to the Air60 V2 Raw HID interface")
func enhancedHIDMatching() {
    let matching = EnhancedNuPhyHIDTransport.deviceMatchingProperties
    #expect(matching[kIOHIDVendorIDKey as String] as? Int == 0x19f5)
    #expect(matching[kIOHIDProductIDKey as String] as? Int == 0x3255)
    #expect(matching[kIOHIDDeviceUsagePageKey as String] as? Int == 0xff60)
    #expect(matching[kIOHIDDeviceUsageKey as String] as? Int == 0x61)
    #expect(EnhancedNuPhyHIDTransport.isCompatible(
        vendorID: 0x19f5,
        productID: 0x3255,
        usagePage: 0xff60,
        usage: 0x61,
        maxInputReportSize: 32,
        maxOutputReportSize: 32
    ))
    #expect(!EnhancedNuPhyHIDTransport.isCompatible(
        vendorID: 0x19f5,
        productID: 0x3255,
        usagePage: 1,
        usage: 6,
        maxInputReportSize: 32,
        maxOutputReportSize: 32
    ))
}

@Test("enhanced HID codec wraps v2 packets and decodes acknowledgments")
func enhancedHIDCodecRoundTrip() throws {
    let snapshot = try CodexMicroSnapshot(
        generation: 9,
        slots: [.idle, .thinking, .complete, .requiresInput, .error, .unassigned],
        selectedSlot: 1
    )
    let packet = try LightingPacketV2.snapshot(
        snapshot,
        features: [.slotLights, .statusBar, .taskSwitching],
        triggerKeyPosition: 90
    )
    let frame = EnhancedHIDFrameCodec.lighting(packet)
    #expect(frame.count == 32)
    #expect(frame[0...2] == [0x07, 0x00, 0x4e])
    #expect(try LightingPacketV2.decode(Array(frame[3..<19])) == packet)

    let acknowledgment = try LightingPacketV2(
        kind: .acknowledgment,
        generation: 9
    )
    var response = EnhancedHIDFrameCodec.lighting(acknowledgment)
    #expect(EnhancedHIDFrameCodec.decode(response) == .acknowledgment(
        generation: acknowledgment.generation,
        protocolVersion: LightingPacketV2.version,
        battery: nil
    ))
    response[19] = 73
    response[20] = 1
    response[21] = 0x42
    #expect(EnhancedHIDFrameCodec.decode(response) == .acknowledgment(
        generation: acknowledgment.generation,
        protocolVersion: LightingPacketV2.version,
        battery: .init(percent: 73, isCharging: true)
    ))

    response = EnhancedHIDFrameCodec.capabilityRequest()
    response[3...6] = [UInt8(ascii: "N"), UInt8(ascii: "B"), 2, 16]
    #expect(EnhancedHIDFrameCodec.decode(response) == .capability(
        diagnostics: nil,
        previousBLESessionSummary: nil,
        lighting: .legacyV2
    ))
}

@Test("enhanced HID codec negotiates v3 without breaking the legacy v2 capability prefix")
func enhancedHIDV3CapabilityAndAcknowledgment() throws {
    var capability = EnhancedHIDFrameCodec.capabilityRequest()
    capability[3...6] = [UInt8(ascii: "N"), UInt8(ascii: "B"), 2, 16]
    capability[17...20] = [
        EnhancedHIDFrameCodec.v3CapabilityMarker,
        LightingPacketV3.version,
        UInt8(LightingPacketV3.byteCount),
        UInt8(PhysicalAgentKeySnapshot.keyCount),
    ]
    #expect(EnhancedHIDFrameCodec.decode(capability) == .capability(
        diagnostics: nil,
        previousBLESessionSummary: nil,
        lighting: .init(protocolVersion: 3, packetByteCount: 20, keyCount: 10)
    ))
    capability[20] = 11
    guard case .capability(_, _, let fallback) = EnhancedHIDFrameCodec.decode(capability) else {
        Issue.record("legacy prefix must remain valid")
        return
    }
    #expect(fallback == .legacyV2)

    let acknowledgment = try LightingPacketV3(
        kind: .acknowledgment,
        generation: 44
    )
    var response = EnhancedHIDFrameCodec.lighting(acknowledgment)
    response[23...25] = [64, 0, 0x42]
    #expect(EnhancedHIDFrameCodec.decode(response) == .acknowledgment(
        generation: 44,
        protocolVersion: 3,
        battery: .init(percent: 64, isCharging: false)
    ))
}

@Test("enhanced HID codec carries diagnostic capability and proof frames")
func enhancedHIDDiagnosticCodec() throws {
    var capability = EnhancedHIDFrameCodec.capabilityRequest()
    capability[3...6] = [UInt8(ascii: "N"), UInt8(ascii: "B"), 2, 16]
    capability[8] = 1
    capability[9...12] = [0x1d, 0x08, 0x35, 0x01]
    capability[13...14] = [0x34, 0x12]
    capability[15] = 0x44
    capability[16] = 0x2F
    guard case .capability(let hello, let summary, let lighting) =
        EnhancedHIDFrameCodec.decode(capability) else {
        Issue.record("diagnostic capability was not decoded")
        return
    }
    #expect(hello?.schema == 1)
    #expect(hello?.firmwareBootId == 0x1234)
    #expect(hello?.capability == .auto)
    #expect(hello?.firmwareBuildId == 0x0135081d)
    #expect(summary == 0x2F)
    #expect(lighting == .legacyV2)

    let capture = try EnhancedDiagnosticRequest(kind: .capture, option: 4, nonce: 27)
    let request = EnhancedHIDFrameCodec.diagnosticRequest(capture)
    #expect(request[0...5] == [0x07, 0x00, 0x50, 0x01, 0x04, 0x1b])
    #expect(request[31] == LightingPacketV2.checksum(request.prefix(31)))

    var response = Array(repeating: UInt8(0), count: 32)
    response[0...2] = [0x07, 0x00, 0x50]
    response[3..<31] = Array(repeating: 0, count: 28)[...]
    response[31] = LightingPacketV2.checksum(response.prefix(31))
    guard case .diagnostic(.frame(let stateFrame)) = EnhancedHIDFrameCodec.decode(
        response, diagnosticRequest: capture
    ) else {
        Issue.record("state proof was not reconstructed")
        return
    }
    #expect(stateFrame.type == .stateProof)
    #expect(stateFrame.nonce == 27)
    #expect(stateFrame.payload.count == 28)

    let counters = try EnhancedDiagnosticRequest(kind: .counters, option: 2, nonce: 28)
    guard case .diagnostic(.frame(let counterFrame)) = EnhancedHIDFrameCodec.decode(
        response, diagnosticRequest: counters
    ) else {
        Issue.record("counter proof was not reconstructed")
        return
    }
    #expect(counterFrame.type == .counters)
    #expect(counterFrame.payload.count == 29)
    #expect(counterFrame.payload[0] == 2)
}

@Test("enhanced HID codec validates Agent Key events")
func enhancedAgentKeyEvent() {
    var event = Array(repeating: UInt8(0), count: 32)
    event[0] = 0xb6
    event[1] = 2
    event[2] = 1
    event[3] = 4
    event[4] = 7
    event[31] = LightingPacketV2.checksum(event.prefix(31))
    #expect(EnhancedHIDFrameCodec.decode(event) == .agentKey(slot: 4, generation: 7))
    event[8] = 1
    #expect(EnhancedHIDFrameCodec.decode(event) == nil)
    event[8] = 0
    event[1] = 3
    event[3] = 9
    event[31] = LightingPacketV2.checksum(event.prefix(31))
    #expect(EnhancedHIDFrameCodec.decode(event) == .agentKey(slot: 9, generation: 7))
    event[1] = 2
    event[31] = LightingPacketV2.checksum(event.prefix(31))
    #expect(EnhancedHIDFrameCodec.decode(event) == nil)
    event[1] = 3
    event[3] = 10
    event[31] = LightingPacketV2.checksum(event.prefix(31))
    #expect(EnhancedHIDFrameCodec.decode(event) == nil)
}
