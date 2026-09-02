import Foundation

public enum AgentDiagnosticWireCapability: UInt8, Codable, CaseIterable, Sendable {
    case auto = 0
    case full8Bit = 1
    case safe5Bit = 2
}

public enum AgentDiagnosticSlotState: UInt8, Codable, CaseIterable, Sendable {
    case off = 0
    case working = 1
    case waiting = 2
    case attention = 3
}

public enum AgentDiagnosticEventType: UInt8, Codable, CaseIterable, Sendable {
    case complete = 0
    case error = 1
    case cancelled = 2
    case notification = 3
}

public struct AgentDiagnosticFeatureFlags: OptionSet, Codable, Equatable, Sendable {
    public let rawValue: UInt8

    public init(rawValue: UInt8) {
        self.rawValue = rawValue
    }

    public static let slotLights = Self(rawValue: 1 << 0)
    public static let statusBar = Self(rawValue: 1 << 1)
    public static let taskSwitching = Self(rawValue: 1 << 2)
    public static let knownMask: UInt8 = 0x07
}

public enum AgentDiagnosticStateError: Error, Equatable, Sendable {
    case invalidStateCount(Int)
    case invalidActiveKeyCount(Int)
    case invalidSelectedKey(Int)
    case invalidEventCount(Int)
    case selectedKeyOutsideActiveRange(Int)
    case unknownFeatureFlags(UInt8)
    case invalidCanonicalLength(Int)
    case incompatibleSchema(UInt8)
    case invalidCanonicalValue
    case nonzeroReservedBits
}

/// The privacy-safe semantic state compared between the App and firmware.
/// Its 14-byte representation is part of diagnostic schema v1.
public struct AgentDiagnosticState: Equatable, Codable, Sendable {
    public static let schema: UInt8 = 1
    public static let keyCount = 10
    public static let byteCount = 14
    public let states: [AgentDiagnosticSlotState]
    public let activeKeyCount: Int
    public let features: AgentDiagnosticFeatureFlags
    public let selectedKey: Int?
    /// A nil entry means that the slot has no active event. Inactive event type
    /// bits are serialized as zero so stale firmware memory cannot alter a digest.
    public let events: [AgentDiagnosticEventType?]
    public let synced: Bool
    public let wireCapability: AgentDiagnosticWireCapability

    public init(
        states: [AgentDiagnosticSlotState],
        activeKeyCount: Int,
        features: AgentDiagnosticFeatureFlags,
        selectedKey: Int?,
        events: [AgentDiagnosticEventType?] = Array(repeating: nil, count: keyCount),
        synced: Bool,
        wireCapability: AgentDiagnosticWireCapability
    ) throws {
        guard states.count == Self.keyCount else {
            throw AgentDiagnosticStateError.invalidStateCount(states.count)
        }
        guard (0...Self.keyCount).contains(activeKeyCount) else {
            throw AgentDiagnosticStateError.invalidActiveKeyCount(activeKeyCount)
        }
        guard events.count == Self.keyCount else {
            throw AgentDiagnosticStateError.invalidEventCount(events.count)
        }
        guard features.rawValue & ~AgentDiagnosticFeatureFlags.knownMask == 0 else {
            throw AgentDiagnosticStateError.unknownFeatureFlags(features.rawValue)
        }
        if let selectedKey {
            guard (0..<Self.keyCount).contains(selectedKey) else {
                throw AgentDiagnosticStateError.invalidSelectedKey(selectedKey)
            }
            guard selectedKey < activeKeyCount else {
                throw AgentDiagnosticStateError.selectedKeyOutsideActiveRange(selectedKey)
            }
        }
        self.states = states
        self.activeKeyCount = activeKeyCount
        self.features = features
        self.selectedKey = selectedKey
        self.events = events
        self.synced = synced
        self.wireCapability = wireCapability
    }

    public var canonicalBytes: [UInt8] {
        var bytes = Array(repeating: UInt8(0), count: Self.byteCount)
        bytes[0] = Self.schema
        pack2Bit(states.map(\.rawValue), into: &bytes, startingAt: 1)
        bytes[4] = UInt8(activeKeyCount)
        bytes[5] = features.rawValue
        bytes[6] = selectedKey.map(UInt8.init) ?? 0xff

        var eventMask: UInt16 = 0
        for (index, event) in events.enumerated() where event != nil {
            eventMask |= UInt16(1) << UInt16(index)
        }
        bytes[7] = UInt8(truncatingIfNeeded: eventMask)
        bytes[8] = UInt8(truncatingIfNeeded: eventMask >> 8)
        pack2Bit(events.map { $0?.rawValue ?? 0 }, into: &bytes, startingAt: 9)
        bytes[12] = synced ? 1 : 0
        bytes[13] = wireCapability.rawValue
        return bytes
    }

    public var stateDigest: UInt16 {
        Self.crc16CCITT(canonicalBytes)
    }

    public static func decodeCanonicalBytes(_ bytes: [UInt8]) throws -> Self {
        guard bytes.count == byteCount else {
            throw AgentDiagnosticStateError.invalidCanonicalLength(bytes.count)
        }
        guard bytes[0] == schema else {
            throw AgentDiagnosticStateError.incompatibleSchema(bytes[0])
        }
        guard bytes[3] & 0xF0 == 0, bytes[8] & 0xFC == 0,
              bytes[11] & 0xF0 == 0, bytes[12] <= 1 else {
            throw AgentDiagnosticStateError.nonzeroReservedBits
        }
        let states = try (0..<keyCount).map { index in
            let value = (bytes[1 + (index * 2) / 8] >> UInt8((index * 2) % 8)) & 3
            guard let state = AgentDiagnosticSlotState(rawValue: value) else {
                throw AgentDiagnosticStateError.invalidCanonicalValue
            }
            return state
        }
        let mask = UInt16(bytes[7]) | UInt16(bytes[8]) << 8
        let events: [AgentDiagnosticEventType?] = try (0..<keyCount).map { index in
            let value = (bytes[9 + (index * 2) / 8] >> UInt8((index * 2) % 8)) & 3
            guard mask & (UInt16(1) << UInt16(index)) != 0 else {
                guard value == 0 else { throw AgentDiagnosticStateError.invalidCanonicalValue }
                return nil
            }
            guard let event = AgentDiagnosticEventType(rawValue: value) else {
                throw AgentDiagnosticStateError.invalidCanonicalValue
            }
            return event
        }
        guard let capability = AgentDiagnosticWireCapability(rawValue: bytes[13]) else {
            throw AgentDiagnosticStateError.invalidCanonicalValue
        }
        let selectedKey = bytes[6] == 0xFF ? nil : Int(bytes[6])
        return try Self(
            states: states,
            activeKeyCount: Int(bytes[4]),
            features: .init(rawValue: bytes[5]),
            selectedKey: selectedKey,
            events: events,
            synced: bytes[12] == 1,
            wireCapability: capability
        )
    }

    public var stateDigestHex: String {
        String(format: "%04X", stateDigest)
    }

    public static func crc16CCITT<S: Sequence>(_ bytes: S) -> UInt16 where S.Element == UInt8 {
        bytes.reduce(UInt16(0xffff)) { current, byte in
            var crc = current ^ (UInt16(byte) << 8)
            for _ in 0..<8 {
                crc = crc & 0x8000 == 0 ? crc << 1 : (crc << 1) ^ 0x1021
            }
            return crc
        }
    }

    private func pack2Bit(_ values: [UInt8], into bytes: inout [UInt8], startingAt offset: Int) {
        for (index, value) in values.enumerated() {
            let bitOffset = index * 2
            bytes[offset + bitOffset / 8] |= (value & 0x03) << UInt8(bitOffset % 8)
        }
    }
}
