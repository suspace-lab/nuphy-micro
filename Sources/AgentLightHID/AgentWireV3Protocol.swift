import AgentLightCore

/// Kept on the HID callback queue, not the asynchronously observed App state.
/// Every symbol checks the token so a reconnect cannot receive the tail of a
/// frame authorized for the previous device/session.
struct AgentWireV3SessionGate {
    private var epoch: UInt64 = 0
    private var supported = false
    private var bootID: UInt16?
    private var buildID: UInt32?
    mutating func reset() {
        epoch &+= 1
        supported = false
        bootID = nil
        buildID = nil
    }
    mutating func observe(_ hello: AgentDiagnosticHello) {
        if supported != hello.supportsAgentWireV3 || bootID != hello.firmwareBootId ||
            buildID != hello.firmwareBuildId {
            epoch &+= 1
        }
        supported = hello.supportsAgentWireV3
        bootID = hello.firmwareBootId
        buildID = hello.firmwareBuildId
    }
    var token: UInt64? { supported ? epoch : nil }
    func allows(_ token: UInt64) -> Bool { supported && token == epoch }
}

/// BLE envelope for the canonical 20-byte physical-key packet. Payloads use
/// six bits so neither the version marker nor FULL spacer can occur in data.
public enum AgentWireV3Encoder {
    public static let leaseSeconds: UInt8 = 20
    public static let commitKind: UInt8 = 9
    public static func encode(_ packet: LightingPacketV3) -> [UInt8] {
        var bytes = packet.encode()
        let header: UInt8 = packet.kind == .heartbeat ? 121 : (packet.kind == .disable ? 122 : 119)
        if header != 119 {
            bytes = Array(bytes[4...7])
            bytes.append(LightingPacketV2.checksum([header] + bytes))
        }
        var result: [UInt8] = [126, header]
        for start in stride(from: 0, to: bytes.count * 8, by: 6) {
            var chunk: UInt8 = 0
            for bit in 0..<6 where start + bit < bytes.count * 8 {
                chunk |= ((bytes[(start + bit) / 8] >> ((start + bit) % 8)) & 1) << bit
            }
            result.append(chunk)
        }
        return result + [120]
    }
    public static func digest(_ packet: LightingPacketV3) -> UInt16 {
        var crc: UInt16 = 0xFFFF
        for byte in packet.encode() {
            crc ^= UInt16(byte) << 8
            for _ in 0..<8 { crc = crc & 0x8000 != 0 ? (crc << 1) ^ 0x1021 : crc << 1 }
        }
        return crc
    }
}
