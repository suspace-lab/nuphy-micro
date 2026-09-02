import IOKit.hid
import Testing
@testable import VIAKit

@Test("Air60 V2 VIA definition matches the public USB matrix")
func air60Definition() {
    let definition = VIADeviceDefinition.air60V2
    #expect(definition.vendorID == 0x19F5)
    #expect(definition.productID == 0x3255)
    #expect(definition.matrixRows == 6)
    #expect(definition.matrixColumns == 17)
    #expect(definition.keys.count == 64)
    #expect(Set(definition.keys.map { [$0.row, $0.column] }).count == definition.keys.count)
    #expect(definition.keys.allSatisfy {
        (0..<definition.matrixRows).contains($0.row)
            && (0..<definition.matrixColumns).contains($0.column)
    })
}

@Test("USB matching is restricted to the Air60 V2 VIA interface")
func usbMatching() {
    let matching = VIAUSBTransport.matchingProperties(for: .air60V2)
    #expect(matching[kIOHIDVendorIDKey as String] as? Int == 0x19F5)
    #expect(matching[kIOHIDProductIDKey as String] as? Int == 0x3255)
    #expect(matching[kIOHIDDeviceUsagePageKey as String] as? Int == 0xFF60)
    #expect(matching[kIOHIDDeviceUsageKey as String] as? Int == 0x61)
    #expect(matching[kIOHIDTransportKey as String] as? String == "USB")
}

@Test("VIA response matching distinguishes RGB from the custom Nuphy channel")
func responseMatching() {
    let request = VIAFrame.make([VIACommand.customSet, 3, 1, 80])
    let matching = request
    let nuphyCustom = VIAFrame.make([VIACommand.customSet, 0, 0x4E, 80])
    #expect(VIAFrame.responseMatches(matching, request: request))
    #expect(!VIAFrame.responseMatches(nuphyCustom, request: request))
}

@Test("client discovers protocol capabilities")
func capabilities() async throws {
    let client = VIAClient(transport: MockTransport { request in
        var response = request
        switch request[0] {
        case VIACommand.getProtocolVersion: response[1...2] = [0, 12]
        case VIACommand.getLayerCount: response[1] = 8
        case VIACommand.macroGetCount: response[1] = 16
        case VIACommand.macroGetBufferSize: response[1...2] = [2, 0]
        default: break
        }
        return response
    })
    let result = try await client.capabilities()
    #expect(result == VIACapabilities(
        protocolVersion: 12, layerCount: 8, macroCount: 16, macroBufferSize: 512
    ))
}

@Test("client reads the complete layer-major keymap buffer")
func readKeymap() async throws {
    let definition = VIADeviceDefinition(
        name: "Fixture", vendorID: 1, productID: 2,
        matrixRows: 2, matrixColumns: 2, keys: []
    )
    let encoded: [UInt8] = [0, 4, 0, 5, 0, 6, 0, 7]
    let transport = MockTransport { request in
        var response = request
        let offset = Int(request[1]) << 8 | Int(request[2])
        let count = Int(request[3])
        response.replaceSubrange(4..<(4 + count), with: encoded[offset..<(offset + count)])
        return response
    }
    let client = VIAClient(transport: transport, definition: definition)
    let keymap = try await client.readKeymap(layerCount: 1)
    #expect(keymap.keycodes == [4, 5, 6, 7])
    #expect(keymap[0, 1, 1] == 7)
}

@Test("macro writes use VIA's in-progress marker and finish with a valid buffer")
func writeMacros() async throws {
    let transport = MacroRecordingTransport(bufferSize: 32)
    let client = VIAClient(transport: transport)
    try await client.writeMacroBuffer([UInt8(ascii: "a"), 0])

    let reports = await transport.recordedReports
    #expect(reports.count == 4)
    #expect(reports[0][0] == VIACommand.macroGetBufferSize)
    #expect(Array(reports[1][0...4]) == [VIACommand.macroSetBuffer, 0, 31, 1, 0xFF])
    #expect(Array(reports[2][0...3]) == [VIACommand.macroSetBuffer, 0, 0, 28])
    #expect(Array(reports[3][0...3]) == [VIACommand.macroSetBuffer, 0, 28, 4])
    #expect(reports[3][7] == 0)
}

private final class MockTransport: VIAReportTransport, @unchecked Sendable {
    private let handler: @Sendable ([UInt8]) throws -> [UInt8]

    init(handler: @escaping @Sendable ([UInt8]) throws -> [UInt8]) {
        self.handler = handler
    }

    func request(_ report: [UInt8], timeout: Duration) async throws -> [UInt8] {
        try handler(report)
    }
}

private actor MacroRecordingTransport: VIAReportTransport {
    let bufferSize: Int
    private(set) var recordedReports: [[UInt8]] = []

    init(bufferSize: Int) {
        self.bufferSize = bufferSize
    }

    func request(_ report: [UInt8], timeout: Duration) async throws -> [UInt8] {
        recordedReports.append(report)
        var response = report
        if report[0] == VIACommand.macroGetBufferSize {
            response[1] = UInt8((bufferSize >> 8) & 0xFF)
            response[2] = UInt8(bufferSize & 0xFF)
        }
        return response
    }
}
