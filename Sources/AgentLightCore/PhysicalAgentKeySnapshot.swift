import Foundation

/// Device-facing state for the complete Air60 V2 number row. This is separate
/// from `CodexMicroSnapshot`, whose six slots describe the upstream Codex
/// source rather than physical keyboard positions.
public struct PhysicalAgentKeySnapshot: Equatable, Sendable {
    public static let keyCount = 10

    public let generation: UInt32
    public let managedMask: UInt16
    public let states: [UnifiedAgentState]
    public let selectedKey: Int?

    public init(
        generation: UInt32,
        managedMask: UInt16,
        states: [UnifiedAgentState],
        selectedKey: Int? = nil
    ) throws {
        guard states.count == Self.keyCount else {
            throw PhysicalAgentKeySnapshotError.invalidKeyCount(states.count)
        }
        let validMask = UInt16((1 << Self.keyCount) - 1)
        guard managedMask & ~validMask == 0 else {
            throw PhysicalAgentKeySnapshotError.invalidManagedMask(managedMask)
        }
        if let selectedKey {
            guard states.indices.contains(selectedKey),
                  managedMask & (1 << selectedKey) != 0,
                  states[selectedKey] != .unassigned else {
                throw PhysicalAgentKeySnapshotError.invalidSelectedKey(selectedKey)
            }
        }
        self.generation = generation
        self.managedMask = managedMask
        self.states = states
        self.selectedKey = selectedKey
    }

    public func isManaged(_ key: Int) -> Bool {
        states.indices.contains(key) && managedMask & (1 << key) != 0
    }

    public var aggregateState: UnifiedAgentState {
        let visible = states.indices.compactMap { isManaged($0) ? states[$0] : nil }
        if visible.contains(.error) { return .error }
        if visible.contains(.requiresInput) { return .requiresInput }
        if visible.contains(.thinking) { return .thinking }
        if visible.contains(.complete) { return .complete }
        if visible.contains(.idle) { return .idle }
        return .unassigned
    }
}

public enum PhysicalAgentKeySnapshotError: Error, Equatable, Sendable {
    case invalidKeyCount(Int)
    case invalidManagedMask(UInt16)
    case invalidSelectedKey(Int)
}

public extension SlotAllocationResult {
    func physicalAgentKeySnapshot(
        generation: UInt32,
        managedKeys: Set<Int>,
        selectedKey: Int? = nil
    ) throws -> PhysicalAgentKeySnapshot {
        var states = Array(repeating: UnifiedAgentState.unassigned, count: PhysicalAgentKeySnapshot.keyCount)
        for assignment in assigned where states.indices.contains(assignment.key) {
            states[assignment.key] = assignment.session.state
        }
        let mask = managedKeys.reduce(into: UInt16(0)) { result, key in
            guard states.indices.contains(key) else { return }
            result |= 1 << key
        }
        return try PhysicalAgentKeySnapshot(
            generation: generation,
            managedMask: mask,
            states: states,
            selectedKey: selectedKey
        )
    }
}

public extension SlotAllocationConfiguration {
    /// User bindings describe all ten physical keys, independently of transport
    /// capability. Legacy delivery projects only the first six slots; it must
    /// never move an unsupported assignment onto another provider's key.
    static func physicalKeys(providers: [Int: AgentProviderID], supportedKeyCount _: Int) -> Self {
        let partitions = [AgentProviderID.codex, .claudeCode].compactMap { provider in
            let keys = providers.keys.sorted().filter { providers[$0] == provider }
            return keys.isEmpty ? nil : SlotAllocationRule(keys: keys, provider: provider)
        }
        let codex = providers.keys.sorted().filter { providers[$0] == .codex }
        let fixed = codex.prefix(CodexMicroSnapshot.slotCount).enumerated().map { slot, key in
            SlotAllocationRule(keys: [key], source: AgentObservationSource.codexMicro.rawValue, sourceSlot: slot)
        }
        return Self(mode: .partitioned, activeKeyCount: PhysicalAgentKeySnapshot.keyCount,
                    partitions: partitions, fixed: fixed)
    }
}

public extension SlotAllocationConfiguration {
    /// Explicit task bindings never fall back to unrelated live tasks.
    /// Out-of-range keys remain in user preferences but cannot claim device slots.
    static func customTaskKeys(_ bindings: [Int: SourceSessionID], supportedKeyCount: Int) -> Self {
        let count = supportedKeyCount >= PhysicalAgentKeySnapshot.keyCount
            ? PhysicalAgentKeySnapshot.keyCount : CodexMicroSnapshot.slotCount
        return Self(mode: .partitioned, activeKeyCount: count, fixed: bindings.keys.sorted().compactMap { key in
            guard (0..<count).contains(key), let id = bindings[key] else { return nil }
            return SlotAllocationRule(keys: [key], sessionID: id)
        })
    }
}
