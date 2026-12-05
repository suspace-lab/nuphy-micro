import AgentLightCore

/// Kept on the HID callback queue, not the asynchronously observed App state.
/// Every symbol checks the token so a reconnect cannot receive the tail of a
/// frame authorized for the previous device/session.
struct AgentWireV3SessionGate {
    private var epoch: UInt64 = 0
    private var supported = false
    private(set) var responsive = false
    private var bootID: UInt16?
    private var buildID: UInt32?
    mutating func reset() {
        epoch &+= 1
        supported = false
        responsive = false
        bootID = nil
        buildID = nil
    }
    mutating func observe(_ hello: AgentDiagnosticHello) {
        if responsive != hello.supportsResponsiveV3 || supported != hello.supportsAgentWireV3 || bootID != hello.firmwareBootId ||
            buildID != hello.firmwareBuildId {
            epoch &+= 1
        }
        responsive = hello.supportsResponsiveV3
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
    public static let hello: [UInt8] = [126, 112]
    /// Earlier V3-capable firmware advertises the same capability through the
    /// original HELLO opcode. Discovery only: never enables V2 state/input.
    public static func discoveryHello(useOriginalOpcode: Bool) -> [UInt8] {
        useOriginalOpcode ? [126, 113] : hello
    }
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
    /// Incremental frames keep the binding generation and advance a separate
    /// state revision. Full refresh is independent of a possibly lost delta.
    public static func update(_ packet: LightingPacketV3, previous: LightingPacketV3?,
                              revision: UInt16, forceRefresh: Bool = false) -> [UInt8] {
        guard let previous, previous.generation == packet.generation,
              previous.managedMask == packet.managedMask,
              previous.features.contains(.taskSwitching) == packet.features.contains(.taskSwitching)
        else { return encode(packet) }
        let changed = packet.states.indices.filter { packet.states[$0] != previous.states[$0] }
        if !forceRefresh, changed.count == 1,
           packet.selectedKey == previous.selectedKey,
           packet.features == previous.features, packet.brightnessLevel == previous.brightnessLevel,
           packet.managedMask == previous.managedMask {
            let key = changed[0]
            let base = digest(previous)
            let value = UInt8(key) | (packet.states[key].codexMicroSlotState.rawValue << 4)
            return envelope(header: 123, payload: [UInt8(truncatingIfNeeded: base), UInt8(base >> 8),
                UInt8(truncatingIfNeeded: revision), UInt8(revision >> 8), value])
        }
        let bytes = packet.encode()
        return envelope(header: 124, payload: Array(bytes[4...7]) +
            [UInt8(truncatingIfNeeded: revision), UInt8(revision >> 8)] +
            Array(bytes[10...13]) + [bytes[8], bytes[3]])
    }

    public static func envelope(header: UInt8, payload: [UInt8]) -> [UInt8] {
        let bytes = payload + [LightingPacketV2.checksum([header] + payload)]
        var codes: [UInt8] = [126, header]
        for start in stride(from: 0, to: bytes.count * 8, by: 6) {
            var value: UInt8 = 0
            for bit in 0..<6 where start + bit < bytes.count * 8 {
                value |= ((bytes[(start + bit) / 8] >> ((start + bit) % 8)) & 1) << bit
            }
            codes.append(value)
        }
        return codes + [120]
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
