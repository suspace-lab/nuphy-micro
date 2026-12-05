import AgentLightCore

/// Six unordered reserved usages carry 19 bits: C(30, 6) = 593775.
/// The payload retains all generation, boot, sequence and CRC bits.
public enum BluetoothFastAgentKeyCodec {
    public static let start: [UInt8] = [0x9D, 0x9E, 0xA1, 0xA3, 0xA4]
    static func choose(_ n: Int, _ k: Int) -> Int {
        guard k > 0 else { return 1 }
        guard n >= k else { return 0 }
        return (1...k).reduce(1) { value, i in value * (n - i + 1) / i }
    }
    static func usages(rank: Int) -> [UInt8] {
        var remainder = rank
        var n = 29
        var keys: [UInt8] = []
        for k in stride(from: 6, through: 1, by: -1) {
            while choose(n, k) > remainder { n -= 1 }
            keys.append(UInt8(0x87 + n))
            remainder -= choose(n, k)
            n -= 1
        }
        return keys.sorted()
    }
    static func rank(_ keys: [UInt8]) -> Int? {
        guard keys.count == 6, Set(keys).count == 6,
              keys.allSatisfy({ (0x87...0xA4).contains($0) }) else { return nil }
        let value = keys.sorted().enumerated().reduce(0) {
            $0 + choose(Int($1.element - 0x87), $1.offset + 1)
        }
        return value < (1 << 19) ? value : nil
    }
    public static func reports(_ event: BluetoothAgentKeyEventV3) throws -> [[UInt8]] {
        let payload = try event.frame().payload
        let bytes = payload + [LightingPacketV2.checksum(payload)]
        return [start] + stride(from: 0, to: 80, by: 19).map { start in
            var rank = 0
            for bit in 0..<19 where start + bit < 80 {
                rank |= Int((bytes[(start + bit) / 8] >> ((start + bit) % 8)) & 1) << bit
            }
            return usages(rank: rank)
        }
    }
}

struct BluetoothFastAgentKeyDecoder: Sendable {
    private var ranks: [Int] = []
    private var active = false
    private var previous: [UInt8] = []
    private var deadline: Double = 0
    mutating func ingest(keys: [UInt8], at now: Double) -> (consumed: Bool, event: BluetoothAgentKeyEventV3?) {
        if now >= deadline { active = false; ranks.removeAll() }
        let keys = keys.filter { $0 != 0 }.sorted()
        if keys.isEmpty { previous = []; return (false, nil) }
        if keys == BluetoothFastAgentKeyCodec.start {
            if keys != previous {
                active = true; ranks.removeAll(); deadline = now + 0.25
            }
            previous = keys
            return (true, nil)
        }
        guard active else { return (false, nil) }
        guard let rank = BluetoothFastAgentKeyCodec.rank(keys) else {
            active = false; ranks.removeAll(); previous = []
            return (keys.allSatisfy { (0x87...0xA4).contains($0) }, nil)
        }
        guard keys != previous else { return (true, nil) }
        previous = keys
        ranks.append(rank); deadline = now + 0.25
        guard ranks.count == 5 else { return (true, nil) }
        active = false
        guard ranks[4] < 16 else { return (true, nil) }
        var bytes = Array(repeating: UInt8(0), count: 10)
        for bit in 0..<80 { bytes[bit / 8] |= UInt8((ranks[bit / 19] >> (bit % 19)) & 1) << (bit % 8) }
        guard bytes[9] == LightingPacketV2.checksum(bytes.prefix(9)),
              let frame = try? AgentDiagnosticFrame(type: .agentKeyV3, nonce: 0, payload: Array(bytes.prefix(9))),
              let event = try? BluetoothAgentKeyEventV3(frame: frame) else { return (true, nil) }
        return (true, event)
    }
}
