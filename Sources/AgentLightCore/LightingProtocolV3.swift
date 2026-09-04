import Foundation

public enum LightingProtocolV3Error: Error, Equatable, Sendable {
    case invalidLength(Int)
    case invalidMagic
    case incompatibleVersion(UInt8)
    case invalidChecksum
    case unknownKind(UInt8)
    case unknownFeatureFlags(UInt8)
    case invalidKeyCount(UInt8)
    case invalidState(UInt8)
    case invalidSelectedKey(UInt8)
    case invalidAggregate(UInt8)
    case inconsistentAggregate
    case invalidManagedMask(UInt16)
    case invalidLease(UInt8)
    case invalidBrightnessLevel(UInt8)
    case nonzeroReserved(UInt8)
    case snapshotNotEnabled
    case invalidControlPayload
}

/// Ten-key successor to `LightingPacketV2`. The upstream Codex source remains
/// six-slot; this packet describes the physical keyboard number row and keeps
/// ownership independent from task state so sparse layouts are representable.
public struct LightingPacketV3: Equatable, Sendable {
    public static let byteCount = 20
    public static let version: UInt8 = 3
    public static let magic: UInt8 = 0xA5
    public static let defaultLeaseSeconds: UInt8 = 5

    public let kind: LightingPacketKind
    public let generation: UInt32
    public let features: LightingFeatureFlags
    public let brightnessLevel: UInt8
    public let states: [UnifiedAgentState]
    public let managedMask: UInt16
    public let selectedKey: Int?
    public let aggregateState: UnifiedAgentState
    public let leaseSeconds: UInt8

    public init(
        kind: LightingPacketKind,
        generation: UInt32,
        features: LightingFeatureFlags = [],
        brightnessLevel: UInt8 = 15,
        states: [UnifiedAgentState] = Array(
            repeating: .unassigned,
            count: PhysicalAgentKeySnapshot.keyCount
        ),
        managedMask: UInt16 = 0,
        selectedKey: Int? = nil,
        aggregateState: UnifiedAgentState = .unassigned,
        leaseSeconds: UInt8 = defaultLeaseSeconds
    ) throws {
        guard features.rawValue & ~LightingFeatureFlags.knownMask == 0 else {
            throw LightingProtocolV3Error.unknownFeatureFlags(features.rawValue)
        }
        guard brightnessLevel <= 15 else {
            throw LightingProtocolV3Error.invalidBrightnessLevel(brightnessLevel)
        }
        guard leaseSeconds > 0 else { throw LightingProtocolV3Error.invalidLease(leaseSeconds) }
        if kind == .snapshot, !features.contains(.enabled) {
            throw LightingProtocolV3Error.snapshotNotEnabled
        }
        if kind != .snapshot,
           !features.isEmpty || managedMask != 0 || selectedKey != nil ||
           aggregateState != .unassigned || states.contains(where: { $0 != .unassigned }) {
            throw LightingProtocolV3Error.invalidControlPayload
        }
        let snapshot = try PhysicalAgentKeySnapshot(
            generation: generation,
            managedMask: managedMask,
            states: states,
            selectedKey: selectedKey
        )
        if kind == .snapshot, aggregateState != snapshot.aggregateState {
            throw LightingProtocolV3Error.inconsistentAggregate
        }
        self.kind = kind
        self.generation = generation
        self.features = features
        self.brightnessLevel = brightnessLevel
        self.states = states
        self.managedMask = managedMask
        self.selectedKey = selectedKey
        self.aggregateState = aggregateState
        self.leaseSeconds = leaseSeconds
    }

    public static func snapshot(
        _ snapshot: PhysicalAgentKeySnapshot,
        features: LightingFeatureFlags,
        brightnessLevel: UInt8 = 15,
        leaseSeconds: UInt8 = defaultLeaseSeconds
    ) throws -> Self {
        try Self(
            kind: .snapshot,
            generation: snapshot.generation,
            features: features.union(.enabled),
            brightnessLevel: brightnessLevel,
            states: snapshot.states,
            managedMask: snapshot.managedMask,
            selectedKey: snapshot.selectedKey,
            aggregateState: snapshot.aggregateState,
            leaseSeconds: leaseSeconds
        )
    }

    public static func heartbeat(
        generation: UInt32,
        leaseSeconds: UInt8 = defaultLeaseSeconds
    ) throws -> Self {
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
        bytes[3] = features.rawValue | (brightnessLevel << 4)
        bytes[4] = UInt8(truncatingIfNeeded: generation)
        bytes[5] = UInt8(truncatingIfNeeded: generation >> 8)
        bytes[6] = UInt8(truncatingIfNeeded: generation >> 16)
        bytes[7] = UInt8(truncatingIfNeeded: generation >> 24)
        bytes[8] = selectedKey.map(UInt8.init) ?? 0xFF
        bytes[9] = aggregateState.codexMicroSlotState.rawValue

        var packedStates: UInt32 = 0
        for (index, state) in states.enumerated() {
            packedStates |= UInt32(state.codexMicroSlotState.rawValue) << UInt32(index * 3)
        }
        bytes[10] = UInt8(truncatingIfNeeded: packedStates)
        bytes[11] = UInt8(truncatingIfNeeded: packedStates >> 8)
        bytes[12] = UInt8(truncatingIfNeeded: packedStates >> 16)
        bytes[13] = UInt8(truncatingIfNeeded: packedStates >> 24)
        bytes[14] = UInt8(truncatingIfNeeded: managedMask)
        bytes[15] = UInt8(truncatingIfNeeded: managedMask >> 8)
        bytes[16] = leaseSeconds
        bytes[17] = UInt8(PhysicalAgentKeySnapshot.keyCount)
        bytes[18] = 0
        bytes[19] = LightingPacketV2.checksum(bytes.dropLast())
        return bytes
    }

    public static func decode(_ bytes: [UInt8]) throws -> Self {
        guard bytes.count == byteCount else { throw LightingProtocolV3Error.invalidLength(bytes.count) }
        guard bytes[0] == magic else { throw LightingProtocolV3Error.invalidMagic }
        guard bytes[1] == version else { throw LightingProtocolV3Error.incompatibleVersion(bytes[1]) }
        guard bytes[19] == LightingPacketV2.checksum(bytes.dropLast()) else {
            throw LightingProtocolV3Error.invalidChecksum
        }
        guard let kind = LightingPacketKind(rawValue: bytes[2]) else {
            throw LightingProtocolV3Error.unknownKind(bytes[2])
        }
        let featureRaw = bytes[3] & 0x0F
        guard featureRaw & ~LightingFeatureFlags.knownMask == 0 else {
            throw LightingProtocolV3Error.unknownFeatureFlags(featureRaw)
        }
        guard bytes[17] == UInt8(PhysicalAgentKeySnapshot.keyCount) else {
            throw LightingProtocolV3Error.invalidKeyCount(bytes[17])
        }
        guard bytes[18] == 0 else { throw LightingProtocolV3Error.nonzeroReserved(bytes[18]) }
        guard bytes[13] & 0xC0 == 0 else {
            throw LightingProtocolV3Error.nonzeroReserved(bytes[13] & 0xC0)
        }
        guard bytes[16] > 0 else { throw LightingProtocolV3Error.invalidLease(bytes[16]) }

        let packedStates = UInt32(bytes[10])
            | UInt32(bytes[11]) << 8
            | UInt32(bytes[12]) << 16
            | UInt32(bytes[13]) << 24
        let states = try (0..<PhysicalAgentKeySnapshot.keyCount).map { key in
            let raw = UInt8((packedStates >> UInt32(key * 3)) & 0x07)
            guard let state = CodexMicroSlotState(rawValue: raw) else {
                throw LightingProtocolV3Error.invalidState(raw)
            }
            return state.unifiedState
        }
        let managedMask = UInt16(bytes[14]) | UInt16(bytes[15]) << 8
        let selectedKey: Int?
        if bytes[8] == 0xFF {
            selectedKey = nil
        } else if bytes[8] < UInt8(PhysicalAgentKeySnapshot.keyCount) {
            selectedKey = Int(bytes[8])
        } else {
            throw LightingProtocolV3Error.invalidSelectedKey(bytes[8])
        }
        guard let aggregate = CodexMicroSlotState(rawValue: bytes[9]) else {
            throw LightingProtocolV3Error.invalidAggregate(bytes[9])
        }
        let generation = UInt32(bytes[4])
            | UInt32(bytes[5]) << 8
            | UInt32(bytes[6]) << 16
            | UInt32(bytes[7]) << 24
        do {
            return try Self(
                kind: kind,
                generation: generation,
                features: LightingFeatureFlags(rawValue: featureRaw),
                brightnessLevel: bytes[3] >> 4,
                states: states,
                managedMask: managedMask,
                selectedKey: selectedKey,
                aggregateState: aggregate.unifiedState,
                leaseSeconds: bytes[16]
            )
        } catch let error as PhysicalAgentKeySnapshotError {
            switch error {
            case .invalidKeyCount(let count): throw LightingProtocolV3Error.invalidKeyCount(UInt8(count))
            case .invalidManagedMask(let mask): throw LightingProtocolV3Error.invalidManagedMask(mask)
            case .invalidSelectedKey: throw LightingProtocolV3Error.invalidSelectedKey(bytes[8])
            }
        }
    }
}
