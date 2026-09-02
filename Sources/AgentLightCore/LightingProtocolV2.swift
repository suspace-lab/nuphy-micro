import Foundation

public struct LightingFeatureFlags: OptionSet, Codable, Equatable, Sendable {
    public let rawValue: UInt8

    public init(rawValue: UInt8) {
        self.rawValue = rawValue
    }

    public static let enabled = Self(rawValue: 1 << 0)
    public static let slotLights = Self(rawValue: 1 << 1)
    public static let statusBar = Self(rawValue: 1 << 2)
    public static let taskSwitching = Self(rawValue: 1 << 3)

    public static let knownMask: UInt8 = 0x0f
}

public enum LightingPacketKind: UInt8, Codable, Sendable {
    case snapshot = 1
    case heartbeat = 2
    case disable = 3
    case acknowledgment = 4
}

public enum LightingProtocolV2Error: Error, Equatable, Sendable {
    case invalidLength(Int)
    case invalidMagic
    case incompatibleVersion(UInt8)
    case invalidChecksum
    case unknownKind(UInt8)
    case unknownFeatureFlags(UInt8)
    case invalidSlotState(UInt8)
    case invalidSelectedSlot(UInt8)
    case invalidAggregateState(UInt8)
    case inconsistentAggregate
    case invalidLease(UInt8)
    case invalidTriggerPosition(UInt8?)
    case invalidActiveKeyCount(Int)
    case invalidBrightnessLevel(UInt8)
}

/// A compact, fixed-size host/firmware packet. This is NuphyMicro's protocol, not
/// an assertion about the private ChatGPT Desktop/Codex Micro transport.
public struct LightingPacketV2: Equatable, Sendable {
    public static let byteCount = 16
    public static let version: UInt8 = 2
    public static let magic: UInt8 = 0xa5
    public static let defaultLeaseSeconds: UInt8 = 5

    public let kind: LightingPacketKind
    public let generation: UInt32
    public let features: LightingFeatureFlags
    public let slots: [CodexMicroSlotState]
    public let selectedSlot: Int?
    public let aggregateState: CodexMicroSlotState
    public let leaseSeconds: UInt8
    /// Quantized enhancement brightness, 0 (off) through 15 (full).
    public let brightnessLevel: UInt8
    public let activeKeyCount: Int
    /// Legacy Air60 V2 trigger position. New firmware uses a long press on a
    /// controlled number key, so task switching may be enabled while this is nil.
    public let triggerKeyPosition: UInt8?

    public init(
        kind: LightingPacketKind,
        generation: UInt32,
        features: LightingFeatureFlags = [],
        slots: [CodexMicroSlotState] = Array(repeating: .unassigned, count: 6),
        selectedSlot: Int? = nil,
        aggregateState: CodexMicroSlotState = .unassigned,
        leaseSeconds: UInt8 = defaultLeaseSeconds,
        brightnessLevel: UInt8 = 15,
        activeKeyCount: Int = CodexMicroSnapshot.slotCount,
        triggerKeyPosition: UInt8? = nil
    ) throws {
        guard slots.count == CodexMicroSnapshot.slotCount else {
            throw CodexMicroStateError.invalidSlotCount(slots.count)
        }
        guard (1...CodexMicroSnapshot.slotCount).contains(activeKeyCount) else {
            throw LightingProtocolV2Error.invalidActiveKeyCount(activeKeyCount)
        }
        if let selectedSlot, !slots.indices.contains(selectedSlot) {
            throw CodexMicroStateError.invalidSelectedSlot(selectedSlot)
        }
        if let selectedSlot, slots[selectedSlot] == .unassigned {
            throw CodexMicroStateError.invalidSelectedSlot(selectedSlot)
        }
        if let selectedSlot, selectedSlot >= activeKeyCount {
            throw CodexMicroStateError.invalidSelectedSlot(selectedSlot)
        }
        guard leaseSeconds > 0 else { throw LightingProtocolV2Error.invalidLease(leaseSeconds) }
        guard brightnessLevel <= 15 else {
            throw LightingProtocolV2Error.invalidBrightnessLevel(brightnessLevel)
        }
        let numberKeyPositions = UInt8(19)...UInt8(24)
        if let triggerKeyPosition {
            guard features.contains(.taskSwitching),
                  triggerKeyPosition <= 107,
                  !numberKeyPositions.contains(triggerKeyPosition) else {
                throw LightingProtocolV2Error.invalidTriggerPosition(triggerKeyPosition)
            }
        }
        if kind == .snapshot {
            let snapshot = try CodexMicroSnapshot(
                generation: generation,
                slots: slots,
                selectedSlot: selectedSlot
            )
            guard aggregateState == snapshot.aggregateStatus else {
                throw LightingProtocolV2Error.inconsistentAggregate
            }
        }
        self.kind = kind
        self.generation = generation
        self.features = features
        self.slots = slots
        self.selectedSlot = selectedSlot
        self.aggregateState = aggregateState
        self.leaseSeconds = leaseSeconds
        self.brightnessLevel = brightnessLevel
        self.activeKeyCount = activeKeyCount
        self.triggerKeyPosition = triggerKeyPosition
    }

    public static func snapshot(
        _ snapshot: CodexMicroSnapshot,
        features: LightingFeatureFlags,
        leaseSeconds: UInt8 = defaultLeaseSeconds,
        brightnessLevel: UInt8 = 15,
        activeKeyCount: Int = CodexMicroSnapshot.slotCount,
        triggerKeyPosition: UInt8? = nil
    ) throws -> Self {
        try Self(
            kind: .snapshot,
            generation: snapshot.generation,
            features: features.union(.enabled),
            slots: snapshot.slots,
            selectedSlot: snapshot.selectedSlot,
            aggregateState: snapshot.aggregateStatus,
            leaseSeconds: leaseSeconds,
            brightnessLevel: brightnessLevel,
            activeKeyCount: activeKeyCount,
            triggerKeyPosition: triggerKeyPosition
        )
    }

    public static func heartbeat(generation: UInt32, leaseSeconds: UInt8 = defaultLeaseSeconds) throws -> Self {
        try Self(kind: .heartbeat, generation: generation, leaseSeconds: leaseSeconds)
    }

    public static func disable(generation: UInt32) throws -> Self {
        try Self(kind: .disable, generation: generation)
    }

    public func encode() -> [UInt8] {
        var bytes = Array(repeating: UInt8(0), count: Self.byteCount)
        bytes[0] = Self.magic
        bytes[1] = Self.version
        bytes[2] = kind.rawValue
        // A zero high nibble means full brightness for compatibility with the
        // first enhanced v2 firmware. Levels 1–14 request explicit dimming.
        let encodedBrightness = brightnessLevel == 15 ? 0 : brightnessLevel
        bytes[3] = features.rawValue | (encodedBrightness << 4)
        bytes[4] = UInt8(truncatingIfNeeded: generation)
        bytes[5] = UInt8(truncatingIfNeeded: generation >> 8)
        bytes[6] = UInt8(truncatingIfNeeded: generation >> 16)
        bytes[7] = UInt8(truncatingIfNeeded: generation >> 24)
        bytes[8] = selectedSlot.map(UInt8.init) ?? 0xff
        bytes[9] = aggregateState.rawValue

        var packed: UInt32 = 0
        for (index, state) in slots.enumerated() {
            packed |= UInt32(state.rawValue) << UInt32(index * 3)
        }
        bytes[10] = UInt8(truncatingIfNeeded: packed)
        bytes[11] = UInt8(truncatingIfNeeded: packed >> 8)
        bytes[12] = UInt8(truncatingIfNeeded: packed >> 16)
        bytes[13] = leaseSeconds
        if triggerKeyPosition == nil && kind == .snapshot {
            // 0x70...0x75 and 0xF0...0xF5 cannot be produced by the
            // legacy trigger encoding: ordinary trigger positions stop at
            // 107, and the zero-brightness form only sets bit 7 on those
            // same positions. Keeping the marker outside both ranges makes
            // new snapshots unambiguous to a backwards-compatible decoder.
            bytes[14] = (brightnessLevel == 0 ? 0xf0 : 0x70) |
                UInt8(activeKeyCount - 1)
        } else if brightnessLevel == 0 {
            bytes[14] = triggerKeyPosition.map { $0 | 0x80 } ?? 0xfe
        } else {
            bytes[14] = triggerKeyPosition ?? 0xff
        }
        bytes[15] = Self.checksum(bytes.dropLast())
        return bytes
    }

    public static func decode(_ bytes: [UInt8]) throws -> Self {
        guard bytes.count == byteCount else { throw LightingProtocolV2Error.invalidLength(bytes.count) }
        guard bytes[0] == magic else { throw LightingProtocolV2Error.invalidMagic }
        guard bytes[1] == version else { throw LightingProtocolV2Error.incompatibleVersion(bytes[1]) }
        guard bytes[15] == checksum(bytes.dropLast()) else { throw LightingProtocolV2Error.invalidChecksum }
        guard let kind = LightingPacketKind(rawValue: bytes[2]) else {
            throw LightingProtocolV2Error.unknownKind(bytes[2])
        }
        let featureByte = bytes[3] & 0x0f
        guard featureByte & ~LightingFeatureFlags.knownMask == 0 else {
            throw LightingProtocolV2Error.unknownFeatureFlags(featureByte)
        }
        let encodedBrightness = bytes[3] >> 4
        let activeCountMarker = bytes[2] == LightingPacketKind.snapshot.rawValue &&
            (bytes[14] & 0xf0 == 0x70 || bytes[14] & 0xf0 == 0xf0) &&
            bytes[14] & 0x0f < UInt8(CodexMicroSnapshot.slotCount)
        let activeKeyCount = activeCountMarker ? Int(bytes[14] & 0x0f) + 1
            : CodexMicroSnapshot.slotCount
        guard activeKeyCount <= CodexMicroSnapshot.slotCount else {
            throw LightingProtocolV2Error.invalidActiveKeyCount(activeKeyCount)
        }
        let brightnessOffMarker = (activeCountMarker && bytes[14] & 0xf0 == 0xf0) ||
            bytes[14] == 0xfe ||
            (!activeCountMarker && bytes[14] != 0xff && bytes[14] & 0x80 != 0)
        let brightnessLevel: UInt8 = brightnessOffMarker ? 0
            : (encodedBrightness == 0 ? 15 : encodedBrightness)
        let triggerByte: UInt8 = if activeCountMarker || bytes[14] == 0xfe || bytes[14] == 0xff {
            0xff
        } else if brightnessOffMarker {
            bytes[14] & 0x7f
        } else {
            bytes[14]
        }
        guard bytes[13] > 0 else { throw LightingProtocolV2Error.invalidLease(bytes[13]) }

        let packed = UInt32(bytes[10]) | UInt32(bytes[11]) << 8 | UInt32(bytes[12]) << 16
        let slots = try (0..<CodexMicroSnapshot.slotCount).map { index in
            let raw = UInt8((packed >> UInt32(index * 3)) & 0x07)
            guard let state = CodexMicroSlotState(rawValue: raw) else {
                throw LightingProtocolV2Error.invalidSlotState(raw)
            }
            return state
        }
        let selectedSlot: Int?
        if bytes[8] == 0xff {
            selectedSlot = nil
        } else if bytes[8] < UInt8(CodexMicroSnapshot.slotCount) {
            selectedSlot = Int(bytes[8])
        } else {
            throw LightingProtocolV2Error.invalidSelectedSlot(bytes[8])
        }
        guard let aggregate = CodexMicroSlotState(rawValue: bytes[9]) else {
            throw LightingProtocolV2Error.invalidAggregateState(bytes[9])
        }

        let generation = UInt32(bytes[4])
            | UInt32(bytes[5]) << 8
            | UInt32(bytes[6]) << 16
            | UInt32(bytes[7]) << 24
        let packet = try Self(
            kind: kind,
            generation: generation,
            features: Self.flags(featureByte),
            slots: slots,
            selectedSlot: selectedSlot,
            aggregateState: aggregate,
            leaseSeconds: bytes[13],
            brightnessLevel: brightnessLevel,
            activeKeyCount: activeKeyCount,
            triggerKeyPosition: triggerByte == 0xff ? nil : triggerByte
        )
        return packet
    }

    public static func checksum<S: Sequence>(_ bytes: S) -> UInt8 where S.Element == UInt8 {
        bytes.reduce(0) { crc, byte in
            var value = crc ^ byte
            for _ in 0..<8 {
                value = value & 0x80 == 0 ? value << 1 : (value << 1) ^ 0x07
            }
            return value
        }
    }

    private static func flags(_ rawValue: UInt8) -> LightingFeatureFlags {
        LightingFeatureFlags(rawValue: rawValue)
    }
}

public enum EnhancedLightingMode: Equatable, Sendable {
    case ordinary
    case syncing
    case active
}

/// Pure host-side mirror of the firmware fail-open state machine.
public struct EnhancedLightingStateMachine: Equatable, Sendable {
    public private(set) var mode: EnhancedLightingMode = .ordinary
    public private(set) var snapshot: CodexMicroSnapshot?
    public private(set) var features: LightingFeatureFlags = []
    public private(set) var generation: UInt32?
    public private(set) var leaseDeadlineMilliseconds: UInt64?

    public init() {}

    public mutating func beginSync() {
        clear(to: .syncing)
    }

    @discardableResult
    public mutating func receive(_ bytes: [UInt8], nowMilliseconds: UInt64) -> Bool {
        let packet: LightingPacketV2
        do {
            packet = try LightingPacketV2.decode(bytes)
        } catch {
            clear(to: .ordinary)
            return false
        }
        return receive(packet, nowMilliseconds: nowMilliseconds)
    }

    @discardableResult
    public mutating func receive(_ packet: LightingPacketV2, nowMilliseconds: UInt64) -> Bool {
        switch packet.kind {
        case .snapshot:
            guard packet.features.contains(.enabled),
                  generation.map({ packet.generation > $0 }) ?? true,
                  let newSnapshot = try? CodexMicroSnapshot(
                    generation: packet.generation,
                    slots: packet.slots,
                    selectedSlot: packet.selectedSlot
                  ) else { return false }
            snapshot = newSnapshot
            features = packet.features
            generation = packet.generation
            leaseDeadlineMilliseconds = deadline(nowMilliseconds, packet.leaseSeconds)
            mode = .active
            return true

        case .heartbeat:
            guard mode == .active, generation == packet.generation else { return false }
            leaseDeadlineMilliseconds = deadline(nowMilliseconds, packet.leaseSeconds)
            return true

        case .disable:
            guard generation.map({ packet.generation > $0 }) ?? true else { return false }
            generation = packet.generation
            clear(to: .ordinary, preservingGeneration: true)
            return true

        case .acknowledgment:
            return false
        }
    }

    public mutating func checkLease(nowMilliseconds: UInt64) {
        guard mode == .active, let deadline = leaseDeadlineMilliseconds,
              nowMilliseconds >= deadline else { return }
        clear(to: .ordinary)
    }

    public mutating func disconnect() {
        clear(to: .ordinary)
    }

    public mutating func sleep() {
        clear(to: .ordinary)
    }

    private func deadline(_ now: UInt64, _ leaseSeconds: UInt8) -> UInt64 {
        let duration = UInt64(leaseSeconds) * 1_000
        return now > UInt64.max - duration ? UInt64.max : now + duration
    }

    private mutating func clear(
        to newMode: EnhancedLightingMode,
        preservingGeneration: Bool = false
    ) {
        mode = newMode
        snapshot = nil
        features = []
        leaseDeadlineMilliseconds = nil
        if !preservingGeneration { generation = nil }
    }
}
