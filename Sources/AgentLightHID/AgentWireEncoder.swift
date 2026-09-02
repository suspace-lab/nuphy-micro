import Foundation

public enum AgentWireCapability: String, CaseIterable, Sendable {
    case full8Bit
    case safe5Bit
}

public enum AgentWireState: UInt8, CaseIterable, Sendable {
    case off = 0
    case working = 1
    case waiting = 2
    case attention = 3
}

public enum AgentWireEvent: UInt8, CaseIterable, Sendable {
    case complete = 0
    case error = 1
    case cancelled = 2
    case notification = 3
}

public enum AgentWireControl: UInt8, Sendable {
    case heartbeat = 80
    case release = 81
    case requestResync = 82
}

public enum AgentWireEncodingError: Error, Equatable, Sendable {
    case invalidLogical(UInt8)
    case invalidKeyIndex(Int)
    case invalidSnapshotCount(Int)
    case invalidActiveKeyCount(Int)
    case invalidSelectedKey(Int)
    case invalidDiagnosticOption(Int)
    case invalidDiagnosticNonce(Int)
    case faultRequiresSafeCapability
}

public enum AgentWireFaultInjection: String, CaseIterable, Sendable {
    case snapshotCRC = "snapshot-crc"
    case snapshotOrder = "snapshot-order"
    case safePhase = "safe-phase"
    case metadataMissing = "metadata-missing"
}

public struct AgentWireMetadata: Equatable, Sendable {
    public let activeKeyCount: Int
    public let slotLights: Bool
    public let statusBar: Bool
    public let taskSwitching: Bool
    public let selectedKey: Int?

    public init(
        activeKeyCount: Int,
        slotLights: Bool,
        statusBar: Bool,
        taskSwitching: Bool,
        selectedKey: Int?
    ) throws {
        guard (1...AgentWireEncoder.keyCount).contains(activeKeyCount) else {
            throw AgentWireEncodingError.invalidActiveKeyCount(activeKeyCount)
        }
        if let selectedKey, !(0..<activeKeyCount).contains(selectedKey) {
            throw AgentWireEncodingError.invalidSelectedKey(selectedKey)
        }
        self.activeKeyCount = activeKeyCount
        self.slotLights = slotLights
        self.statusBar = statusBar
        self.taskSwitching = taskSwitching
        self.selectedKey = selectedKey
    }
}

/// Encodes the semantic Agent Light protocol into Keyboard LED Output Report 1.
/// Bit 1 is never protocol data: it is merged from the real macOS Caps Lock state.
public struct AgentWireEncoder: Sendable {
    public static let keyCount = 10
    /// Out-of-band reacquire byte. Bit 1 remains reserved for the real Caps
    /// Lock state, so firmware compares this value with that bit masked out.
    public static let wakeRawValue: UInt8 = 0xAD
    public static let wakeRawMask: UInt8 = 0xFD

    public let capability: AgentWireCapability
    private var safePhase: UInt8 = 0

    public init(capability: AgentWireCapability) {
        self.capability = capability
    }

    /// Encodes an already-framed logical sequence. Agent Wire v2 owns its
    /// logical framing and uses this entry point to share the exact FULL/SAFE
    /// transport encoding (including the global SAFE phase) with legacy Wire.
    public mutating func encodeLogicalCodes(
        _ logicalCodes: [UInt8],
        capsLockOn: Bool,
        insertFullTransitionSpacers: Bool = false
    ) throws -> [UInt8] {
        for logical in logicalCodes where logical >= 128 {
            throw AgentWireEncodingError.invalidLogical(logical)
        }
        var codes: [UInt8] = []
        codes.reserveCapacity(logicalCodes.count + 2)
        for logical in logicalCodes {
            /* A FULL HID report is level-triggered. If two adjacent logicals
             * have the same value, the second write is invisible to the
             * firmware. v2 reserves 127 as an out-of-band transition spacer;
             * the firmware ignores it only between v2 payload fragments. Keep
             * this opt-in so legacy Agent Wire retains its exact wire shape. */
            if insertFullTransitionSpacers,
               capability == .full8Bit,
               codes.last == logical {
                codes.append(0x7F)
            }
            codes.append(logical)
        }
        return codes.flatMap {
            encodeLogical($0, capsLockOn: capsLockOn)
        }
    }

    public mutating func encodeDelta(
        keyIndex: Int,
        state: AgentWireState,
        capsLockOn: Bool
    ) throws -> [UInt8] {
        guard (0..<Self.keyCount).contains(keyIndex) else {
            throw AgentWireEncodingError.invalidKeyIndex(keyIndex)
        }
        return encodeLogical(UInt8(keyIndex * 4) | state.rawValue, capsLockOn: capsLockOn)
    }

    public mutating func encodeEvent(
        keyIndex: Int,
        event: AgentWireEvent,
        capsLockOn: Bool
    ) throws -> [UInt8] {
        guard (0..<Self.keyCount).contains(keyIndex) else {
            throw AgentWireEncodingError.invalidKeyIndex(keyIndex)
        }
        return encodeLogical(40 + UInt8(keyIndex * 4) + event.rawValue, capsLockOn: capsLockOn)
    }

    /// The semantic snapshot is exactly 20 bits (three host bytes when packed).
    /// On wire it is a CRC-bearing start symbol plus four indexed 5-bit fragments.
    public mutating func encodeSnapshot(
        _ states: [AgentWireState],
        capsLockOn: Bool
    ) throws -> [UInt8] {
        guard states.count == Self.keyCount else {
            throw AgentWireEncodingError.invalidSnapshotCount(states.count)
        }
        let packed = states.enumerated().reduce(UInt32(0)) { value, item in
            value | (UInt32(item.element.rawValue) << UInt32(item.offset * 2))
        }
        var logical: [UInt8] = [96 | Self.snapshotCRC4(packed)]
        for index in 0..<4 {
            logical.append(UInt8(index << 5) | UInt8((packed >> UInt32(index * 5)) & 0x1f))
        }
        return logical.flatMap { encodeLogical($0, capsLockOn: capsLockOn) }
    }

    public mutating func encodeControl(
        _ control: AgentWireControl,
        capsLockOn: Bool
    ) -> [UInt8] {
        encodeLogical(control.rawValue, capsLockOn: capsLockOn)
    }

    public mutating func encodeMetadata(
        _ metadata: AgentWireMetadata,
        capsLockOn: Bool
    ) -> [UInt8] {
        let first = UInt8(metadata.activeKeyCount - 1) |
            (metadata.slotLights ? 0x10 : 0)
        let second = UInt8(metadata.selectedKey ?? 15) |
            (metadata.statusBar ? 0x10 : 0) |
            (metadata.taskSwitching ? 0x20 : 0)
        return [85, first, 86, second].flatMap {
            encodeLogical($0, capsLockOn: capsLockOn)
        }
    }

    /// Encodes logical 87,args,nonce. Callers must gate this on a validated
    /// diagnostic HELLO so an old firmware parser never sees the new control.
    public mutating func encodeDiagnosticRequest(
        kind: AgentDiagnosticRequestKind,
        option: Int,
        nonce: Int,
        capsLockOn: Bool
    ) throws -> [UInt8] {
        guard (0...15).contains(option) else {
            throw AgentWireEncodingError.invalidDiagnosticOption(option)
        }
        guard (0...127).contains(nonce) else {
            throw AgentWireEncodingError.invalidDiagnosticNonce(nonce)
        }
        let arguments = (kind.rawValue << 4) | UInt8(option)
        return [87, arguments, UInt8(nonce)].flatMap {
            encodeLogical($0, capsLockOn: capsLockOn)
        }
    }

    public static func snapshotCRC4(_ packed: UInt32) -> UInt8 {
        var crc: UInt8 = 0x0a
        for shift in stride(from: 0, through: 16, by: 4) {
            crc ^= UInt8((packed >> UInt32(shift)) & 0x0f)
        }
        return crc & 0x0f
    }

    private mutating func encodeLogical(_ logical: UInt8, capsLockOn: Bool) -> [UInt8] {
        precondition(logical < 128)
        switch capability {
        case .full8Bit:
            return [Self.fullWireByte(logical: logical, capsLockOn: capsLockOn)]
        case .safe5Bit:
            // Two sync symbols followed by 3+3+1 payload bits. A global phase
            // toggles on every write, including across packet boundaries.
            let chunks = [UInt8(7), 7, logical >> 4, (logical >> 1) & 7, logical & 1]
            return chunks.map { payload in
                safePhase ^= 1
                return Self.safeWireByte(
                    symbol: payload | (safePhase << 3),
                    capsLockOn: capsLockOn
                )
            }
        }
    }

    public static func fullWireByte(logical: UInt8, capsLockOn: Bool) -> UInt8 {
        (logical & 1) | ((logical & 0x7e) << 1) | (capsLockOn ? 0x02 : 0)
    }

    public static func logicalFromFullWireByte(_ wire: UInt8) -> UInt8 {
        (wire & 1) | ((wire >> 1) & 0x7e)
    }

    public static func safeWireByte(symbol: UInt8, capsLockOn: Bool) -> UInt8 {
        (symbol & 1) | ((symbol & 0x0e) << 1) | (capsLockOn ? 0x02 : 0)
    }

    public static func safeSymbolFromWireByte(_ wire: UInt8) -> UInt8 {
        (wire & 1) | ((wire >> 1) & 0x0e)
    }

    public static func wakeWireByte(capsLockOn: Bool) -> UInt8 {
        wakeRawValue | (capsLockOn ? 0x02 : 0)
    }

    public static func isWakeWireByte(_ wire: UInt8) -> Bool {
        wire & wakeRawMask == wakeRawValue
    }
}
