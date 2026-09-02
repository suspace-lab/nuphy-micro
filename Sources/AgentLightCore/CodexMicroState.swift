import Foundation

/// The public Codex Micro states documented by OpenAI. This model deliberately
/// contains no transport-specific fields: the Desktop protocol is not public.
public enum CodexMicroSlotState: UInt8, Codable, CaseIterable, Sendable {
    case unassigned = 0
    case idle = 1
    case thinking = 2
    case complete = 3
    case requiresInput = 4
    case error = 5

    public var agentStatus: AgentSessionStatus? {
        switch self {
        case .unassigned: nil
        case .idle: .idle
        case .thinking: .working
        case .complete: .complete
        case .requiresInput: .waiting
        case .error: .error
        }
    }
}

public enum CodexMicroStateError: Error, Equatable, Sendable {
    case invalidSlotCount(Int)
    case invalidSelectedSlot(Int)
}

/// An atomic snapshot of all six Agent Key slots.
public struct CodexMicroSnapshot: Codable, Equatable, Sendable {
    public static let slotCount = 6

    public let generation: UInt32
    public let slots: [CodexMicroSlotState]
    public let selectedSlot: Int?

    public init(
        generation: UInt32,
        slots: [CodexMicroSlotState],
        selectedSlot: Int? = nil
    ) throws {
        guard slots.count == Self.slotCount else {
            throw CodexMicroStateError.invalidSlotCount(slots.count)
        }
        if let selectedSlot, !slots.indices.contains(selectedSlot) {
            throw CodexMicroStateError.invalidSelectedSlot(selectedSlot)
        }
        self.generation = generation
        self.slots = slots
        self.selectedSlot = selectedSlot
    }

    public var aggregateStatus: CodexMicroSlotState {
        if slots.contains(.error) { return .error }
        if slots.contains(.requiresInput) { return .requiresInput }
        if slots.contains(.thinking) { return .thinking }
        if slots.contains(.complete) { return .complete }
        if slots.contains(.idle) { return .idle }
        return .unassigned
    }

    /// Produces one stable Codex session per assigned physical slot. Unassigned
    /// slots emit idle so a caller can atomically clear records from an older snapshot.
    public var agentEvents: [AgentEvent] {
        slots.enumerated().map { index, state in
            AgentEvent(
                provider: .codex,
                sessionID: "codex-micro-slot-\(index + 1)",
                status: state.agentStatus ?? .idle
            )
        }
    }
}

/// Owns the last accepted complete snapshot. It never merges individual slots.
public struct CodexMicroState: Equatable, Sendable {
    public private(set) var snapshot: CodexMicroSnapshot?

    public init(snapshot: CodexMicroSnapshot? = nil) {
        self.snapshot = snapshot
    }

    @discardableResult
    public mutating func replace(with newSnapshot: CodexMicroSnapshot) -> Bool {
        if let snapshot, newSnapshot.generation <= snapshot.generation {
            return false
        }
        snapshot = newSnapshot
        return true
    }

    public mutating func disconnect() {
        snapshot = nil
    }
}
