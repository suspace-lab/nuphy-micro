import Foundation
import Testing
@testable import AgentLightApp

private func shimFrames(_ object: Any) throws -> [[UInt8]] {
    let payload = try JSONSerialization.data(withJSONObject: object) + Data([0x0d, 0x0a])
    return stride(from: 0, to: payload.count, by: 61).map { offset in
        let chunk = payload[offset..<min(payload.count, offset + 61)]
        var frame = [UInt8](repeating: 0, count: 64)
        frame[0] = 6
        frame[1] = 2
        frame[2] = UInt8(chunk.count)
        frame.replaceSubrange(3..<(3 + chunk.count), with: chunk)
        return frame
    }
}

@Test("Native Shim request decoder reassembles reports and ignores braces in strings")
func shimRequestDecoder() throws {
    var decoder = CodexMicroShimRequestDecoder()
    let frames = try shimFrames([
        "id": 42,
        "method": "device.status",
        "params": ["text": "literal { brace } and \\\" quote"],
    ])
    let requests = try frames.flatMap { try decoder.feed($0) }
    #expect(requests == [.init(id: 42, method: "device.status")])
}

@Test("Native Shim extracts only Codex Micro key brightness")
func shimBrightnessRequest() throws {
    var decoder = CodexMicroShimRequestDecoder()
    let frames = try shimFrames([
        "id": 8,
        "method": "v.oai.rgbcfg",
        "params": [
            "keys": ["b": 0.73, "e": 4],
            "ambient": ["b": 0.22],
        ],
    ])
    let requests = try frames.flatMap { try decoder.feed($0) }
    #expect(requests == [.init(
        id: 8,
        method: "v.oai.rgbcfg",
        keyBrightnessPercent: 73
    )])
}

@Test("Native Shim responses and Agent Keys are fixed 64-byte reports")
func shimResponseFrames() throws {
    let response = try #require(try CodexMicroShimFrameEncoder.response(
        to: .init(id: 7, method: "device.status")
    ))
    #expect(response.count.isMultiple(of: 64))
    #expect(response[0] == 6)
    #expect(response[1] == 2)

    let key = try CodexMicroShimFrameEncoder.agentKey(slot: 5)
    #expect(key.count.isMultiple(of: 64))
    #expect(key.count >= 128)
}
