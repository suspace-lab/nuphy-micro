import AgentLightCore

public enum BluetoothAgentKeyEventV3Error: Error, Equatable, Sendable {
    case invalidFrame
    case invalidKey(Int)
}

/// Codec foundation only. A caller must negotiate BLE v3 and prove the current
/// snapshot before arming input. Existing BLE v2 must keep its six raw usages.
public struct BluetoothAgentKeyEventV3: Equatable, Sendable {
    public let key: Int
    public let generation: UInt32
    public let eventSequence: UInt16
    public let firmwareBootID: UInt16

    public init(key: Int, generation: UInt32, eventSequence: UInt16, firmwareBootID: UInt16) throws {
        guard (0..<PhysicalAgentKeySnapshot.keyCount).contains(key) else {
            throw BluetoothAgentKeyEventV3Error.invalidKey(key)
        }
        self.key = key
        self.generation = generation
        self.eventSequence = eventSequence
        self.firmwareBootID = firmwareBootID
    }

    public init(frame: AgentDiagnosticFrame) throws {
        guard frame.type == .agentKeyV3, frame.nonce == 0, frame.payload.count == 9 else {
            throw BluetoothAgentKeyEventV3Error.invalidFrame
        }
        let bytes = frame.payload
        try self.init(
            key: Int(bytes[0]),
            generation: UInt32(bytes[1]) | UInt32(bytes[2]) << 8 |
                UInt32(bytes[3]) << 16 | UInt32(bytes[4]) << 24,
            eventSequence: UInt16(bytes[5]) | UInt16(bytes[6]) << 8,
            firmwareBootID: UInt16(bytes[7]) | UInt16(bytes[8]) << 8
        )
    }

    public func frame() throws -> AgentDiagnosticFrame {
        try AgentDiagnosticFrame(type: .agentKeyV3, nonce: 0, payload: [
            UInt8(key),
            UInt8(truncatingIfNeeded: generation), UInt8(truncatingIfNeeded: generation >> 8),
            UInt8(truncatingIfNeeded: generation >> 16), UInt8(truncatingIfNeeded: generation >> 24),
            UInt8(truncatingIfNeeded: eventSequence), UInt8(truncatingIfNeeded: eventSequence >> 8),
            UInt8(truncatingIfNeeded: firmwareBootID), UInt8(truncatingIfNeeded: firmwareBootID >> 8)
        ])
    }
}

/// Per-connection sequence watermark, independent of snapshot generations.
/// Construct a fresh filter after disconnect or a verified firmware reboot.
/// Rejected events never advance the watermark. This is accidental replay
/// protection, not cryptographic authentication of keyboard input.
public struct BluetoothAgentKeyEventV3Filter: Sendable {
    private var lastSequence: UInt16?
    public init() {}

    public mutating func accept(
        _ event: BluetoothAgentKeyEventV3,
        negotiated: Bool,
        firmwareBootID: UInt16,
        provenSnapshot: PhysicalAgentKeySnapshot?,
        taskSwitching: Bool
    ) -> Bool {
        guard negotiated, taskSwitching,
              event.firmwareBootID == firmwareBootID,
              let snapshot = provenSnapshot,
              event.generation == snapshot.generation,
              snapshot.isManaged(event.key),
              snapshot.states[event.key] != .unassigned else { return false }
        if let lastSequence {
            let distance = event.eventSequence &- lastSequence
            guard distance > 0, distance < 0x8000 else { return false }
        }
        lastSequence = event.eventSequence
        return true
    }
}
