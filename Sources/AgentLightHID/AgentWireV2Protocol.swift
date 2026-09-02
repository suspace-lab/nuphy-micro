import AgentLightCore
import Foundation

/// The persistent six-state Agent Wire extension used by the enhanced BLE
/// path.  Legacy Agent Wire owns logical values 0...111; 112...127 are
/// intentionally reserved so an older parser rejects a v2 header without
/// changing an LED slot.  Payload logicals may use the full 7-bit range only
/// after the firmware has advertised this extension in its diagnostic HELLO.
public enum AgentWireV2FrameKind: UInt8, CaseIterable, Sendable {
    case hello = 1
    case snapshot = 2
    case delta = 3
    case configuration = 4
    case release = 5
    case heartbeat = 6
}

public struct AgentWireV2Configuration: Equatable, Sendable {
    public let activeKeyCount: Int
    public let features: LightingFeatureFlags
    public let brightnessLevel: UInt8

    public init(
        activeKeyCount: Int,
        features: LightingFeatureFlags,
        brightnessLevel: UInt8
    ) throws {
        guard (1...CodexMicroSnapshot.slotCount).contains(activeKeyCount) else {
            throw AgentWireV2EncodingError.invalidActiveKeyCount(activeKeyCount)
        }
        guard brightnessLevel <= 15 else {
            throw AgentWireV2EncodingError.invalidBrightnessLevel(brightnessLevel)
        }
        self.activeKeyCount = activeKeyCount
        self.features = features.intersection([.slotLights, .statusBar, .taskSwitching])
        self.brightnessLevel = brightnessLevel
    }
}

public enum AgentWireV2Command: Equatable, Sendable {
    case hello
    case snapshot(states: [CodexMicroSlotState], selectedSlot: Int?)
    case delta(slot: Int, state: CodexMicroSlotState)
    case configuration(AgentWireV2Configuration)
    case release
    case heartbeat
}

public enum AgentWireV2EncodingError: Error, Equatable, Sendable {
    case invalidLogical(UInt8)
    case invalidFrame
    case invalidSnapshotCount(Int)
    case invalidState(UInt8)
    case invalidSelectedSlot(Int)
    case invalidSlot(Int)
    case invalidActiveKeyCount(Int)
    case invalidBrightnessLevel(UInt8)
    case invalidConfiguration
    case invalidChecksum
    case unsupportedFrame(UInt8)
}

/// Agent Wire v2 logical framing.  A frame starts with the reserved version
/// marker and a reserved type code.  Snapshot and delta payloads are followed
/// by a reserved commit code whose low nibble is a CRC-4.  This keeps the
/// legacy parser fail-closed while allowing the new parser to commit an
/// entire reorder/selection snapshot atomically.
public enum AgentWireV2Encoder {
    public static let version: UInt8 = 2
    public static let reservedLogicalFirst: UInt8 = 112
    public static let reservedLogicalLast: UInt8 = 127
    public static let versionMarker: UInt8 = 0x7E
    public static let commitBase: UInt8 = 0x70
    /// FULL mode cannot observe two identical adjacent levels. This value is
    /// outside every valid v2 payload domain and is ignored between payload
    /// fragments by the firmware parser.
    public static let fullTransitionSpacer: UInt8 = 0x7F

    public static func isReservedLogical(_ logical: UInt8) -> Bool {
        (reservedLogicalFirst...reservedLogicalLast).contains(logical)
    }

    public static func encodeHello() -> [UInt8] {
        header(for: .hello)
    }

    public static func encodeSnapshot(
        states: [CodexMicroSlotState],
        selectedSlot: Int?
    ) throws -> [UInt8] {
        guard states.count == CodexMicroSnapshot.slotCount else {
            throw AgentWireV2EncodingError.invalidSnapshotCount(states.count)
        }
        if let selectedSlot {
            guard states.indices.contains(selectedSlot), states[selectedSlot] != .unassigned else {
                throw AgentWireV2EncodingError.invalidSelectedSlot(selectedSlot)
            }
        }
        var packed: UInt32 = 0
        for (index, state) in states.enumerated() {
            packed |= UInt32(state.rawValue) << UInt32(index * 3)
        }
        packed |= UInt32(selectedSlot.map(UInt8.init) ?? 7) << 18
        let payload = chunks(packed, bitCount: 21)
        return header(for: .snapshot) + payload + [commitCode(
            crc4(frame: .snapshot, payload: packed, bitCount: 21)
        )]
    }

    public static func encodeSnapshot(_ snapshot: CodexMicroSnapshot) throws -> [UInt8] {
        try encodeSnapshot(states: snapshot.slots, selectedSlot: snapshot.selectedSlot)
    }

    public static func encodeDelta(
        slot: Int,
        state: CodexMicroSlotState
    ) throws -> [UInt8] {
        guard (0..<CodexMicroSnapshot.slotCount).contains(slot) else {
            throw AgentWireV2EncodingError.invalidSlot(slot)
        }
        let packed = UInt32(slot) | (UInt32(state.rawValue) << 3)
        return header(for: .delta) + chunks(packed, bitCount: 6) + [commitCode(
            crc4(frame: .delta, payload: packed, bitCount: 6)
        )]
    }

    public static func encodeConfiguration(
        activeKeyCount: Int,
        features: LightingFeatureFlags,
        brightnessLevel: UInt8
    ) throws -> [UInt8] {
        let configuration = try AgentWireV2Configuration(
            activeKeyCount: activeKeyCount,
            features: features,
            brightnessLevel: brightnessLevel
        )
        let packed = UInt32(configuration.activeKeyCount) |
            (UInt32(wireFeatureBits(configuration.features)) << 3) |
            (UInt32(configuration.brightnessLevel) << 6)
        return header(for: .configuration) + chunks(packed, bitCount: 10) + [commitCode(
            crc4(frame: .configuration, payload: packed, bitCount: 10)
        )]
    }

    public static func encodeRelease() -> [UInt8] {
        header(for: .release)
    }

    public static func encodeHeartbeat() -> [UInt8] {
        header(for: .heartbeat)
    }

    /// Digest of the committed v2 configuration. This is deliberately a
    /// small, canonical value shared with the firmware's diagnostic commit
    /// receipt. It proves that the receiver accepted the configuration frame;
    /// an IOHID SetReport returning successfully only proves that the host
    /// handed bytes to the OS.
    public static func configurationDigest(
        activeKeyCount: Int,
        features: LightingFeatureFlags,
        brightnessLevel: UInt8
    ) throws -> UInt16 {
        let configuration = try AgentWireV2Configuration(
            activeKeyCount: activeKeyCount,
            features: features,
            brightnessLevel: brightnessLevel
        )
        return crc16([
            version,
            UInt8(configuration.activeKeyCount),
            wireFeatureBits(configuration.features),
            configuration.brightnessLevel
        ])
    }

    public static func configurationDigest(
        _ configuration: AgentWireV2Configuration
    ) -> UInt16 {
        // AgentWireV2Configuration has already validated and normalized these
        // fields, so this overload cannot fail and is used by the delivery
        // state machine when matching an ACK.
        crc16([
            version,
            UInt8(configuration.activeKeyCount),
            wireFeatureBits(configuration.features),
            configuration.brightnessLevel
        ])
    }

    /// Digest of the complete six-slot state plus the configuration currently
    /// installed on the receiver. Slots are kept as individual bytes instead
    /// of reusing the wire bit packing so the digest remains unambiguous and
    /// easy to reproduce in firmware diagnostics.
    public static func stateDigest(
        snapshot: CodexMicroSnapshot,
        configuration: AgentWireV2Configuration,
        synced: Bool = true
    ) -> UInt16 {
        var bytes: [UInt8] = [
            version,
            UInt8(configuration.activeKeyCount),
            wireFeatureBits(configuration.features),
            configuration.brightnessLevel,
            UInt8(snapshot.selectedSlot ?? 0xFF),
            synced ? 1 : 0
        ]
        bytes.append(contentsOf: snapshot.slots.map(\.rawValue))
        return crc16(bytes)
    }

    /// Decode a logical frame for host-side tests and protocol probes.  The
    /// firmware uses the same field layout and validates the same CRC before
    /// modifying its committed state.
    public static func decode(_ logicals: [UInt8]) throws -> AgentWireV2Command {
        guard logicals.count >= 2, logicals[0] == versionMarker else {
            throw AgentWireV2EncodingError.invalidFrame
        }
        guard let kind = frameKind(from: logicals[1]) else {
            throw AgentWireV2EncodingError.unsupportedFrame(logicals[1])
        }
        switch kind {
        case .hello:
            guard logicals.count == 2 else { throw AgentWireV2EncodingError.invalidFrame }
            return .hello
        case .release:
            guard logicals.count == 2 else { throw AgentWireV2EncodingError.invalidFrame }
            return .release
        case .heartbeat:
            guard logicals.count == 2 else { throw AgentWireV2EncodingError.invalidFrame }
            return .heartbeat
        case .snapshot:
            let packed = try decodePayload(logicals, payloadCount: 3, kind: kind, bitCount: 21)
            let states = try (0..<CodexMicroSnapshot.slotCount).map { index in
                let raw = UInt8((packed >> UInt32(index * 3)) & 0x07)
                guard let state = CodexMicroSlotState(rawValue: raw) else {
                    throw AgentWireV2EncodingError.invalidState(raw)
                }
                return state
            }
            let selectedRaw = UInt8((packed >> 18) & 0x07)
            let selectedSlot: Int? = selectedRaw == 7 ? nil : Int(selectedRaw)
            if let selectedSlot {
                guard states.indices.contains(selectedSlot),
                      states[selectedSlot] != .unassigned else {
                    throw AgentWireV2EncodingError.invalidSelectedSlot(selectedSlot)
                }
            }
            return .snapshot(states: states, selectedSlot: selectedSlot)
        case .delta:
            let packed = try decodePayload(logicals, payloadCount: 1, kind: kind, bitCount: 6)
            let slot = Int(packed & 0x07)
            let raw = UInt8((packed >> 3) & 0x07)
            guard let state = CodexMicroSlotState(rawValue: raw) else {
                throw AgentWireV2EncodingError.invalidState(raw)
            }
            guard slot < CodexMicroSnapshot.slotCount else {
                throw AgentWireV2EncodingError.invalidSlot(slot)
            }
            return .delta(slot: slot, state: state)
        case .configuration:
            let packed = try decodePayload(logicals, payloadCount: 2, kind: kind, bitCount: 10)
            let activeKeyCount = Int(packed & 0x07)
            guard (1...CodexMicroSnapshot.slotCount).contains(activeKeyCount) else {
                throw AgentWireV2EncodingError.invalidActiveKeyCount(activeKeyCount)
            }
            let features = coreFeatures(fromWireBits: UInt8((packed >> 3) & 0x07))
            let brightness = UInt8((packed >> 6) & 0x0F)
            return .configuration(try AgentWireV2Configuration(
                activeKeyCount: activeKeyCount,
                features: features,
                brightnessLevel: brightness
            ))
        }
    }

    public static func crc4(frame: AgentWireV2FrameKind, payload: UInt32, bitCount: Int) -> UInt8 {
        var crc: UInt8 = 0x0A ^ frame.rawValue
        for shift in stride(from: 0, to: bitCount, by: 4) {
            crc ^= UInt8((payload >> UInt32(shift)) & 0x0F)
        }
        return crc & 0x0F
    }

    private static func crc16(_ bytes: [UInt8]) -> UInt16 {
        var crc: UInt16 = 0xFFFF
        for byte in bytes {
            crc ^= UInt16(byte) << 8
            for _ in 0..<8 {
                crc = crc & 0x8000 != 0
                    ? (crc << 1) ^ 0x1021
                    : crc << 1
            }
        }
        return crc
    }

    /// v2 allocates three consecutive wire bits for these flags. The Core
    /// OptionSet deliberately keeps the public protocol bits aligned with
    /// LightingPacketV2, where slot/status/task are bits 1/2/3; do not pack
    /// those raw values directly into the compact three-bit field.
    private static func wireFeatureBits(_ features: LightingFeatureFlags) -> UInt8 {
        var bits: UInt8 = 0
        if features.contains(.slotLights) { bits |= 1 << 0 }
        if features.contains(.statusBar) { bits |= 1 << 1 }
        if features.contains(.taskSwitching) { bits |= 1 << 2 }
        return bits
    }

    private static func coreFeatures(fromWireBits bits: UInt8) -> LightingFeatureFlags {
        var features: LightingFeatureFlags = []
        if bits & (1 << 0) != 0 { features.insert(.slotLights) }
        if bits & (1 << 1) != 0 { features.insert(.statusBar) }
        if bits & (1 << 2) != 0 { features.insert(.taskSwitching) }
        return features
    }

    private static func header(for kind: AgentWireV2FrameKind) -> [UInt8] {
        [versionMarker, reservedLogicalFirst + kind.rawValue]
    }

    private static func commitCode(_ crc: UInt8) -> UInt8 {
        commitBase | (crc & 0x0F)
    }

    private static func frameKind(from logical: UInt8) -> AgentWireV2FrameKind? {
        guard logical >= reservedLogicalFirst + 1,
              logical <= reservedLogicalFirst + AgentWireV2FrameKind.heartbeat.rawValue else {
            return nil
        }
        return AgentWireV2FrameKind(rawValue: logical - reservedLogicalFirst)
    }

    private static func chunks(_ payload: UInt32, bitCount: Int) -> [UInt8] {
        let count = (bitCount + 6) / 7
        return (0..<count).map { index in
            UInt8((payload >> UInt32(index * 7)) & 0x7F)
        }
    }

    private static func decodePayload(
        _ logicals: [UInt8],
        payloadCount: Int,
        kind: AgentWireV2FrameKind,
        bitCount: Int
    ) throws -> UInt32 {
        guard logicals.count == payloadCount + 3 else {
            throw AgentWireV2EncodingError.invalidFrame
        }
        var payload: UInt32 = 0
        for index in 0..<payloadCount {
            payload |= UInt32(logicals[index + 2] & 0x7F) << UInt32(index * 7)
        }
        let expected = commitCode(crc4(frame: kind, payload: payload, bitCount: bitCount))
        guard logicals.last == expected else {
            throw AgentWireV2EncodingError.invalidChecksum
        }
        return payload
    }
}
