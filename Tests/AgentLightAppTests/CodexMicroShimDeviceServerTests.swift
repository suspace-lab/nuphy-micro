import Darwin
import Foundation
import Testing
@testable import AgentLightApp

@Test("Native Shim Unix socket answers the device status handshake")
func shimDeviceServerHandshake() throws {
    let socketPath = "/tmp/nuphybar-shim-test-\(UUID().uuidString.prefix(8))/device.sock"
    let server = CodexMicroShimDeviceServer(socketPath: socketPath)
    server.updateDeviceStatus(.init(batteryPercent: 73, isCharging: true))
    try server.start()
    defer { server.stop() }

    let client = try connectUnixSocket(path: socketPath)
    defer { Darwin.close(client) }
    let request = try reportFrames(["id": 9, "method": "device.status"])
    try sendAll(request, descriptor: client)

    var payload = Data()
    let deadline = Date().addingTimeInterval(2)
    while payload.last != 0x0a, Date() < deadline {
        var pollState = pollfd(fd: client, events: Int16(POLLIN), revents: 0)
        guard Darwin.poll(&pollState, 1, 250) > 0 else { continue }
        var frame = [UInt8](repeating: 0, count: 64)
        let count = Darwin.recv(client, &frame, frame.count, MSG_WAITALL)
        guard count == 64 else { break }
        #expect(frame[0] == 6)
        #expect(frame[1] == 2)
        let length = Int(frame[2])
        payload.append(contentsOf: frame[3..<(3 + length)])
    }
    let object = try #require(
        JSONSerialization.jsonObject(with: payload) as? [String: Any]
    )
    #expect((object["id"] as? NSNumber)?.intValue == 9)
    let result = try #require(object["result"] as? [String: Any])
    #expect((result["battery"] as? NSNumber)?.intValue == 73)
    #expect((result["is_charging"] as? NSNumber)?.boolValue == true)
}

private func reportFrames(_ object: Any) throws -> Data {
    var payload = try JSONSerialization.data(withJSONObject: object)
    payload.append(contentsOf: [0x0d, 0x0a])
    var output = Data()
    var offset = 0
    while offset < payload.count {
        let length = min(61, payload.count - offset)
        var frame = Data(repeating: 0, count: 64)
        frame[0] = 6
        frame[1] = 2
        frame[2] = UInt8(length)
        frame.replaceSubrange(3..<(3 + length), with: payload[offset..<(offset + length)])
        output.append(frame)
        offset += length
    }
    return output
}

private func connectUnixSocket(path: String) throws -> Int32 {
    let descriptor = Darwin.socket(AF_UNIX, SOCK_STREAM, 0)
    guard descriptor >= 0 else { throw CodexMicroShimServerError.systemCall("socket", "test") }
    var address = sockaddr_un()
    address.sun_family = sa_family_t(AF_UNIX)
    let bytes = Array(path.utf8CString)
    let capacity = MemoryLayout.size(ofValue: address.sun_path)
    withUnsafeMutablePointer(to: &address.sun_path) { pointer in
        pointer.withMemoryRebound(to: CChar.self, capacity: capacity) { destination in
            for (index, byte) in bytes.enumerated() { destination[index] = byte }
        }
    }
    let offset = MemoryLayout<sockaddr_un>.offset(of: \sockaddr_un.sun_path) ?? 0
    let result = withUnsafePointer(to: &address) { pointer in
        pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
            Darwin.connect(descriptor, $0, socklen_t(offset + bytes.count))
        }
    }
    guard result == 0 else {
        Darwin.close(descriptor)
        throw CodexMicroShimServerError.systemCall("connect", String(cString: strerror(errno)))
    }
    return descriptor
}

private func sendAll(_ data: Data, descriptor: Int32) throws {
    try data.withUnsafeBytes { buffer in
        guard let base = buffer.baseAddress else { return }
        var offset = 0
        while offset < buffer.count {
            let count = Darwin.send(descriptor, base.advanced(by: offset), buffer.count - offset, 0)
            guard count > 0 else {
                throw CodexMicroShimServerError.systemCall("send", String(cString: strerror(errno)))
            }
            offset += count
        }
    }
}
