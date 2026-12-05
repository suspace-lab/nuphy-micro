import AgentLightCore

/// Unordered chords of 2...6 descriptor-reserved usages carry seven bits per
/// report. They never contain an ordinary, battery, ACK or legacy Agent Key.
public enum BluetoothAgentKeyChordCodec {
    public static let masks: [UInt8] = (1...255).compactMap {
        let mask = UInt8($0)
        return (2...6).contains(mask.nonzeroBitCount) ? mask : nil
    }
    public static func reports(_ event: BluetoothAgentKeyEventV3) throws -> [[UInt8]] {
        var bytes = try event.frame().payload
        bytes.append(LightingPacketV2.checksum(bytes))
        var ranks = [128]
        for start in stride(from: 0, to: 80, by: 7) {
            var value = 0
            for bit in 0..<7 where start + bit < 80 {
                value |= Int((bytes[(start + bit) / 8] >> ((start + bit) % 8)) & 1) << bit
            }
            ranks.append(value)
        }
        return ranks.map { rank in
            (0..<8).compactMap { masks[rank] & (1 << $0) != 0 ? UInt8(0x9D + $0) : nil }
        }
    }
}

public struct BluetoothAgentKeyChordDecoder: Sendable {
    private var fast = BluetoothFastAgentKeyDecoder()
    private var chunks: [UInt8] = []
    private var active = false
    private var lastMask: UInt8 = 0
    private var deadline: Double = 0
    public init() {}

    /// `consumed` keeps chord bytes out of the legacy framed-symbol decoder.
    public mutating func ingest(report: [UInt8], at now: Double, supportsFast: Bool = false) -> (consumed: Bool, event: BluetoothAgentKeyEventV3?) {
        if now >= deadline { active = false; chunks.removeAll(keepingCapacity: true) }
        let keys = report.count == 9 ? Array(report.dropFirst(3)) :
            (report.count == 8 ? Array(report.dropFirst(2)) : report)
        if supportsFast {
            let result = fast.ingest(keys: keys, at: now)
            if result.consumed {
                active = false; chunks.removeAll(); lastMask = 0
                return result
            }
        }
        let nonzero = keys.filter { $0 != 0 }
        if nonzero.isEmpty { lastMask = 0; return (false, nil) }
        guard nonzero.allSatisfy({ (0x9D...0xA4).contains($0) }),
              Set(nonzero).count == nonzero.count, (2...6).contains(nonzero.count) else {
            active = false; chunks.removeAll(keepingCapacity: true); lastMask = 0
            return (false, nil)
        }
        let mask = nonzero.reduce(UInt8(0)) { $0 | (1 << ($1 - 0x9D)) }
        guard let rank = BluetoothAgentKeyChordCodec.masks.firstIndex(of: mask), rank <= 128 else {
            active = false; chunks.removeAll(keepingCapacity: true)
            return (true, nil)
        }
        guard mask != lastMask else { return (true, nil) }
        lastMask = mask
        if rank == 128 {
            active = true; chunks.removeAll(keepingCapacity: true); deadline = now + 0.25
            return (true, nil)
        }
        guard active else { return (true, nil) }
        deadline = now + 0.25
        chunks.append(UInt8(rank))
        guard chunks.count == 12 else { return (true, nil) }
        active = false
        guard chunks[11] < 8 else { return (true, nil) }
        var bytes = Array(repeating: UInt8(0), count: 10)
        for bit in 0..<80 { bytes[bit / 8] |= ((chunks[bit / 7] >> (bit % 7)) & 1) << (bit % 8) }
        guard bytes[9] == LightingPacketV2.checksum(bytes.prefix(9)),
              let frame = try? AgentDiagnosticFrame(type: .agentKeyV3, nonce: 0, payload: Array(bytes.prefix(9))),
              let event = try? BluetoothAgentKeyEventV3(frame: frame) else { return (true, nil) }
        return (true, event)
    }
}
