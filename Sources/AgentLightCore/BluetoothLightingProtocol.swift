import Foundation

public enum BluetoothLightingKind: UInt8, Sendable {
    case snapshot = 0
    case configuration = 1
    case disable = 2
    case brightnessConfiguration = 3
}

public enum BluetoothLightingProtocolError: Error, Equatable, Sendable {
    case invalidLength(Int)
    case incompatibleVersion(UInt8)
    case unknownKind(UInt8)
    case invalidSequence(UInt8)
    case invalidChecksum
    case invalidTriggerPosition(UInt8?)
}

/// A compact companion to Lighting Protocol v2 for NuPhy's low-bandwidth BLE
/// keyboard-LED channel. Snapshot frames are five bytes, configuration frames
/// are three bytes, and disable frames are two bytes.
public struct BluetoothLightingFrame: Equatable, Sendable {
    public static let version: UInt8 = 2

    public let kind: BluetoothLightingKind
    public let sequence: UInt8
    public let slots: [CodexMicroSlotState]
    public let selectedSlot: Int?
    public let features: LightingFeatureFlags
    public let triggerKeyPosition: UInt8?
    public let brightnessLevel: UInt8

    private init(
        kind: BluetoothLightingKind,
        sequence: UInt8,
        slots: [CodexMicroSlotState] = Array(repeating: .unassigned, count: 6),
        selectedSlot: Int? = nil,
        features: LightingFeatureFlags = [],
        triggerKeyPosition: UInt8? = nil,
        brightnessLevel: UInt8 = 15
    ) throws {
        guard sequence < 16 else {
            throw BluetoothLightingProtocolError.invalidSequence(sequence)
        }
        guard slots.count == CodexMicroSnapshot.slotCount else {
            throw CodexMicroStateError.invalidSlotCount(slots.count)
        }
        if let selectedSlot, !slots.indices.contains(selectedSlot) {
            throw CodexMicroStateError.invalidSelectedSlot(selectedSlot)
        }
        if let selectedSlot, slots[selectedSlot] == .unassigned {
            throw CodexMicroStateError.invalidSelectedSlot(selectedSlot)
        }
        if kind == .configuration {
            guard let triggerKeyPosition,
                  triggerKeyPosition <= 107,
                  !(UInt8(19)...UInt8(24)).contains(triggerKeyPosition) else {
                throw BluetoothLightingProtocolError.invalidTriggerPosition(triggerKeyPosition)
            }
        } else if kind == .brightnessConfiguration {
            if let triggerKeyPosition,
               triggerKeyPosition > 107 || (UInt8(19)...UInt8(24)).contains(triggerKeyPosition) {
                throw BluetoothLightingProtocolError.invalidTriggerPosition(triggerKeyPosition)
            }
        } else if triggerKeyPosition != nil {
            throw BluetoothLightingProtocolError.invalidTriggerPosition(triggerKeyPosition)
        }
        guard brightnessLevel <= 15 else {
            throw LightingProtocolV2Error.invalidBrightnessLevel(brightnessLevel)
        }
        self.kind = kind
        self.sequence = sequence
        self.slots = slots
        self.selectedSlot = selectedSlot
        let supportedFeatures: LightingFeatureFlags = [.slotLights, .statusBar, .taskSwitching]
        self.features = features.intersection(supportedFeatures)
        self.triggerKeyPosition = triggerKeyPosition
        self.brightnessLevel = brightnessLevel
    }

    public static func snapshot(
        _ snapshot: CodexMicroSnapshot,
        features: LightingFeatureFlags,
        sequence: UInt8
    ) throws -> Self {
        try Self(
            kind: .snapshot,
            sequence: sequence,
            slots: snapshot.slots,
            selectedSlot: snapshot.selectedSlot,
            features: features
        )
    }

    public static func configuration(
        triggerKeyPosition: UInt8?,
        brightnessLevel: UInt8 = 15,
        sequence: UInt8
    ) throws -> Self {
        // Always carry brightness explicitly. The legacy three-byte
        // configuration frame only encoded the trigger key, so a keyboard that
        // had previously received brightness 0 could never recover to full
        // brightness without reconnecting or receiving this longer form.
        return try Self(
            kind: .brightnessConfiguration,
            sequence: sequence,
            triggerKeyPosition: triggerKeyPosition,
            brightnessLevel: brightnessLevel
        )
    }

    public static func disable(sequence: UInt8) throws -> Self {
        try Self(kind: .disable, sequence: sequence)
    }

    public func encode() -> [UInt8] {
        let header = (sequence << 4) | (Self.version << 2) | kind.rawValue
        var bytes: [UInt8]
        switch kind {
        case .snapshot:
            var payload: UInt32 = 0
            for (index, state) in slots.enumerated() {
                payload |= UInt32(state.rawValue) << UInt32(index * 3)
            }
            payload |= UInt32(selectedSlot.map(UInt8.init) ?? 7) << 18
            if features.contains(.slotLights) { payload |= 1 << 21 }
            if features.contains(.statusBar) { payload |= 1 << 22 }
            if features.contains(.taskSwitching) { payload |= 1 << 23 }
            bytes = [
                header,
                UInt8(truncatingIfNeeded: payload),
                UInt8(truncatingIfNeeded: payload >> 8),
                UInt8(truncatingIfNeeded: payload >> 16),
            ]
        case .configuration:
            bytes = [header, triggerKeyPosition!]
        case .brightnessConfiguration:
            bytes = [header, triggerKeyPosition ?? 0xff, brightnessLevel]
        case .disable:
            bytes = [header]
        }
        bytes.append(LightingPacketV2.checksum(bytes))
        return bytes
    }

    public static func decode(_ bytes: [UInt8]) throws -> Self {
        guard let header = bytes.first else {
            throw BluetoothLightingProtocolError.invalidLength(0)
        }
        let version = (header >> 2) & 0x03
        guard version == Self.version else {
            throw BluetoothLightingProtocolError.incompatibleVersion(version)
        }
        guard let kind = BluetoothLightingKind(rawValue: header & 0x03) else {
            throw BluetoothLightingProtocolError.unknownKind(header & 0x03)
        }
        let expectedLength = switch kind {
        case .snapshot: 5
        case .configuration: 3
        case .brightnessConfiguration: 4
        case .disable: 2
        }
        guard bytes.count == expectedLength else {
            throw BluetoothLightingProtocolError.invalidLength(bytes.count)
        }
        guard bytes.last == LightingPacketV2.checksum(bytes.dropLast()) else {
            throw BluetoothLightingProtocolError.invalidChecksum
        }
        let sequence = header >> 4
        switch kind {
        case .snapshot:
            let payload = UInt32(bytes[1]) | UInt32(bytes[2]) << 8 | UInt32(bytes[3]) << 16
            let slots = try (0..<CodexMicroSnapshot.slotCount).map { index in
                let raw = UInt8((payload >> UInt32(index * 3)) & 0x07)
                guard let state = CodexMicroSlotState(rawValue: raw) else {
                    throw LightingProtocolV2Error.invalidSlotState(raw)
                }
                return state
            }
            let selectedRaw = UInt8((payload >> 18) & 0x07)
            guard selectedRaw < 6 || selectedRaw == 7 else {
                throw LightingProtocolV2Error.invalidSelectedSlot(selectedRaw)
            }
            var features: LightingFeatureFlags = []
            if payload & (1 << 21) != 0 { features.insert(.slotLights) }
            if payload & (1 << 22) != 0 { features.insert(.statusBar) }
            if payload & (1 << 23) != 0 { features.insert(.taskSwitching) }
            return try Self(
                kind: kind,
                sequence: sequence,
                slots: slots,
                selectedSlot: selectedRaw == 7 ? nil : Int(selectedRaw),
                features: features
            )
        case .configuration:
            return try Self(
                kind: kind,
                sequence: sequence,
                triggerKeyPosition: bytes[1]
            )
        case .brightnessConfiguration:
            return try Self(
                kind: kind,
                sequence: sequence,
                triggerKeyPosition: bytes[1] == 0xff ? nil : bytes[1],
                brightnessLevel: bytes[2]
            )
        case .disable:
            return try Self(kind: kind, sequence: sequence)
        }
    }
}
