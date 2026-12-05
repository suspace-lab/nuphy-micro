import Foundation

/// Product-neutral six-state vocabulary used between adapters, aggregation,
/// and device projection. Provider-native `working` values map to `thinking`.
public enum UnifiedAgentState: String, Codable, CaseIterable, Sendable {
    case unassigned
    case idle
    case thinking
    case complete
    case requiresInput
    case error

    public init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        let value = try container.decode(String.self)
        if value == "working" {
            self = .thinking
        } else if let state = Self(rawValue: value) {
            self = state
        } else {
            throw DecodingError.dataCorruptedError(
                in: container,
                debugDescription: "Unknown unified agent state: \(value)"
            )
        }
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(rawValue)
    }
}

public extension UnifiedAgentState {
    var codexMicroSlotState: CodexMicroSlotState {
        switch self {
        case .unassigned: .unassigned
        case .idle: .idle
        case .thinking: .thinking
        case .complete: .complete
        case .requiresInput: .requiresInput
        case .error: .error
        }
    }
}

public struct AgentProviderID: RawRepresentable, Codable, Hashable, Sendable,
    ExpressibleByStringLiteral {
    public let rawValue: String

    public init(rawValue: String) {
        self.rawValue = rawValue
    }

    public init(stringLiteral value: String) {
        self.init(rawValue: value)
    }

    public static let codex: Self = "codex"
    public static let claudeCode: Self = "claude-code"
}

public struct SourceSessionID: RawRepresentable, Codable, Hashable, Sendable,
    ExpressibleByStringLiteral, CustomStringConvertible {
    public let rawValue: String

    public init(rawValue: String) {
        self.rawValue = rawValue
    }

    public init(stringLiteral value: String) {
        self.init(rawValue: value)
    }

    public var description: String { rawValue }
}

public enum AttentionReason: String, Codable, Sendable {
    case permission
    case input
}

public struct UnifiedAgentSession: Identifiable, Codable, Equatable, Sendable {
    public let id: SourceSessionID
    public let provider: AgentProviderID
    public let source: String
    public let projectPath: String?
    public let title: String?
    public let state: UnifiedAgentState
    public let attentionReason: AttentionReason?
    public let sourceSlot: Int?
    public let supportsSelection: Bool
    public let updatedAt: Date

    public init(
        id: SourceSessionID,
        provider: AgentProviderID,
        source: String,
        projectPath: String? = nil,
        title: String? = nil,
        state: UnifiedAgentState,
        attentionReason: AttentionReason? = nil,
        sourceSlot: Int? = nil,
        supportsSelection: Bool = false,
        updatedAt: Date = Date()
    ) {
        self.id = id
        self.provider = provider
        self.source = source
        self.projectPath = projectPath
        self.title = title
        self.state = state
        self.attentionReason = attentionReason
        self.sourceSlot = sourceSlot
        self.supportsSelection = supportsSelection
        self.updatedAt = updatedAt
    }
}

/// Converts the complete native six-slot snapshot into the common session
/// representation. `unassigned` slots are omitted; an assigned idle slot is
/// retained because it is still a real Codex task and may be selected.
public enum CodexMicroSessionProjection {
    public static func sessions(
        from snapshot: CodexMicroSnapshot,
        updatedAt: Date = Date()
    ) -> [UnifiedAgentSession] {
        snapshot.slots.enumerated().compactMap { index, state in
            guard state != .unassigned else { return nil }
            return UnifiedAgentSession(
                id: SourceSessionID(rawValue: "codex-micro:\(index)"),
                provider: .codex,
                source: "codexMicro",
                state: state.unifiedState,
                sourceSlot: index,
                supportsSelection: true,
                updatedAt: updatedAt
            )
        }
    }
}

public extension CodexMicroSlotState {
    var unifiedState: UnifiedAgentState {
        switch self {
        case .unassigned: .unassigned
        case .idle: .idle
        case .thinking: .thinking
        case .complete: .complete
        case .requiresInput: .requiresInput
        case .error: .error
        }
    }
}

/// Selection policy for native Hook tasks; native Micro slots retain their mapping.
public enum HookTaskAllocationStrategy: String, Codable, CaseIterable, Sendable {
    case recent
    case priority
    case custom

    public static let `default`: Self = .priority
}

public enum SlotAllocationMode: String, Codable, CaseIterable, Sendable {
    case partitioned
    case shared
    case hybrid
}

/// A rule may select a provider/source/project/session. Rules with a concrete
/// session ID are fixed assignments; broader rules define a partition.
public struct SlotAllocationRule: Codable, Equatable, Sendable {
    public var keys: [Int]
    public var source: String?
    public var provider: AgentProviderID?
    public var projectPath: String?
    public var sessionID: SourceSessionID?
    /// Optional source-native slot, primarily used for Codex Micro's
    /// six-slot task-selection mapping. This is intentionally separate from
    /// the physical key index: a compact/partitioned assignment may move a
    /// source slot while preserving the reverse-selection metadata.
    public var sourceSlot: Int?

    public init(
        keys: [Int],
        source: String? = nil,
        provider: AgentProviderID? = nil,
        projectPath: String? = nil,
        sessionID: SourceSessionID? = nil,
        sourceSlot: Int? = nil
    ) {
        self.keys = keys
        self.source = source
        self.provider = provider
        self.projectPath = projectPath
        self.sessionID = sessionID
        self.sourceSlot = sourceSlot
    }

    var isConcrete: Bool {
        sessionID != nil || projectPath != nil || sourceSlot != nil
    }

    func matches(_ session: UnifiedAgentSession) -> Bool {
        if let sessionID, session.id != sessionID { return false }
        if let projectPath, session.projectPath != projectPath { return false }
        if let provider, session.provider != provider { return false }
        if let source, session.source != source { return false }
        if let sourceSlot, session.sourceSlot != sourceSlot { return false }
        return true
    }
}

public struct SlotAllocationConfiguration: Codable, Equatable, Sendable {
    public static let currentSchemaVersion = 1
    public static let maximumKeyCount = 10

    public var schemaVersion: Int
    public var mode: SlotAllocationMode
    public var activeKeyCount: Int
    public var partitions: [SlotAllocationRule]
    public var fixed: [SlotAllocationRule]

    public init(
        schemaVersion: Int = Self.currentSchemaVersion,
        mode: SlotAllocationMode = .shared,
        activeKeyCount: Int = CodexMicroSnapshot.slotCount,
        partitions: [SlotAllocationRule] = [],
        fixed: [SlotAllocationRule] = []
    ) {
        self.schemaVersion = schemaVersion
        self.mode = mode
        self.activeKeyCount = min(Self.maximumKeyCount, max(1, activeKeyCount))
        self.partitions = partitions
        self.fixed = fixed
    }

    public static let `default` = Self()
}

public struct SlotAssignment: Codable, Equatable, Sendable {
    public let key: Int
    public let session: UnifiedAgentSession

    public init(key: Int, session: UnifiedAgentSession) {
        self.key = key
        self.session = session
    }
}

public struct SlotAllocationResult: Codable, Equatable, Sendable {
    public let slots: [SlotAssignment?]
    public let overflowCount: Int

    public init(slots: [SlotAssignment?], overflowCount: Int) {
        self.slots = slots
        self.overflowCount = overflowCount
    }

    public var assigned: [SlotAssignment] { slots.compactMap { $0 } }
}

/// Deterministic, sticky physical-key allocator. It is deliberately independent of
/// transport and does not send intermediate frames; callers publish one final
/// snapshot after an allocation decision.
public struct SlotAllocationEngine: Sendable {
    public let configuration: SlotAllocationConfiguration

    public init(configuration: SlotAllocationConfiguration = .default) {
        self.configuration = configuration
    }

    public func allocate(
        sessions: [UnifiedAgentSession],
        previous: SlotAllocationResult? = nil,
        hookStrategy: HookTaskAllocationStrategy? = nil,
        unreadTaskIDs: Set<SourceSessionID> = []
    ) -> SlotAllocationResult {
        let keyCount = min(
            SlotAllocationConfiguration.maximumKeyCount,
            max(1, configuration.activeKeyCount)
        )
        var slots = Array<SlotAssignment?>(repeating: nil, count: keyCount)
        let unique = Dictionary(sessions.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let candidates = unique.values.filter { $0.state != .unassigned }

        var previousKey: [SourceSessionID: Int] = [:]
        if let previous {
            for assignment in previous.assigned {
                previousKey[assignment.session.id] = assignment.key
            }
        }

        var ordered = candidates.sorted {
            let leftPriority = Self.priority($0.state)
            let rightPriority = Self.priority($1.state)
            if leftPriority != rightPriority { return leftPriority > rightPriority }
            let leftSticky = previousKey[$0.id] ?? Int.max
            let rightSticky = previousKey[$1.id] ?? Int.max
            if leftSticky != rightSticky { return leftSticky < rightSticky }
            if $0.updatedAt != $1.updatedAt { return $0.updatedAt > $1.updatedAt }
            return $0.id.rawValue < $1.id.rawValue
        }

        if let hookStrategy, hookStrategy != .custom {
            // Replace only Hook positions in the established ordering, so comparisons
            // remain transitive and other sources retain their existing policy.
            let hookIndices = ordered.indices.filter {
                ordered[$0].source == AgentObservationSource.nativeHooks.rawValue
            }
            let hooks = hookIndices.map { ordered[$0] }.sorted {
                if hookStrategy == .priority {
                    func rank(_ session: UnifiedAgentSession) -> Int {
                        if session.state == .requiresInput || session.state == .error { return 3 }
                        if unreadTaskIDs.contains(session.id) { return 2 }
                        if session.state == .thinking { return 1 }
                        return 0
                    }
                    if rank($0) != rank($1) { return rank($0) > rank($1) }
                }
                if $0.updatedAt != $1.updatedAt { return $0.updatedAt > $1.updatedAt }
                return $0.id.rawValue < $1.id.rawValue
            }
            for (index, session) in zip(hookIndices, hooks) { ordered[index] = session }
        }

        var assignedIDs = Set<SourceSessionID>()
        var usedKeys = Set<Int>()
        let availableKeys = Array(0..<keyCount)

        func validKeys(_ rule: SlotAllocationRule) -> [Int] {
            rule.keys.filter { availableKeys.contains($0) }
        }

        func preferredKeys(for session: UnifiedAgentSession, in keys: [Int]) -> [Int] {
            if hookStrategy != nil && hookStrategy != .custom && session.source == AgentObservationSource.nativeHooks.rawValue {
                return keys
            }
            // Binding changes and smaller layouts can retire a previous key.
            // Preserve its position only within this rule's current keys.
            guard let sticky = previousKey[session.id], keys.contains(sticky) else {
                return keys
            }
            return [sticky] + keys.filter { $0 != sticky }
        }

        func assign(_ session: UnifiedAgentSession, to key: Int) {
            guard !assignedIDs.contains(session.id), !usedKeys.contains(key) else { return }
            slots[key] = SlotAssignment(key: key, session: session)
            assignedIDs.insert(session.id)
            usedKeys.insert(key)
        }

        // Preserve Codex Micro's native slot position only for the legacy
        // unconfigured shared layout. A configured ten-key layout supplies
        // explicit source-slot rules so native slots can move to any physical
        // key without claiming a key reserved for another provider.
        if configuration.mode == .shared,
           configuration.partitions.isEmpty,
           configuration.fixed.isEmpty {
            for session in ordered where session.source == AgentObservationSource.codexMicro.rawValue {
                if let key = session.sourceSlot, availableKeys.contains(key) {
                    assign(session, to: key)
                }
            }
        }

        // A concrete session/project rule always wins over provider/source
        // partitions and claims its first stable available key.
        for session in ordered {
            for rule in configuration.fixed where rule.isConcrete && rule.matches(session) {
                if let key = preferredKeys(for: session, in: validKeys(rule))
                    .first(where: { !usedKeys.contains($0) }) {
                    assign(session, to: key)
                }
                break
            }
        }

        // A broad fixed rule (for example a provider or source) reserves its
        // keys for matching sessions. Keeping this pass separate means a
        // concrete session rule wins even when the user listed a broad rule
        // first in the configuration file.
        for rule in configuration.fixed where !rule.isConcrete {
            let keys = validKeys(rule)
            for session in ordered where !assignedIDs.contains(session.id) && rule.matches(session) {
                if let key = preferredKeys(for: session, in: keys)
                    .first(where: { !usedKeys.contains($0) }) {
                    assign(session, to: key)
                }
            }
        }

        let partitionRules: [SlotAllocationRule] = switch configuration.mode {
        case .partitioned, .hybrid: configuration.partitions
        case .shared: []
        }
        for rule in partitionRules where !rule.isConcrete {
            let keys = validKeys(rule)
            for session in ordered where !assignedIDs.contains(session.id) && rule.matches(session) {
                if let key = preferredKeys(for: session, in: keys)
                    .first(where: { !usedKeys.contains($0) }) {
                    assign(session, to: key)
                }
            }
        }

        let pool: [Int]
        let reservedFixedKeys = Set(configuration.fixed.flatMap(validKeys))
        switch configuration.mode {
        case .shared:
            pool = availableKeys.filter { !reservedFixedKeys.contains($0) }
        case .partitioned:
            pool = []
        case .hybrid:
            let partitionKeys = Set(configuration.partitions.flatMap(validKeys))
            pool = availableKeys.filter {
                !partitionKeys.contains($0) && !reservedFixedKeys.contains($0)
            }
        }
        for session in ordered where !assignedIDs.contains(session.id) {
            if let key = preferredKeys(for: session, in: pool)
                .first(where: { !usedKeys.contains($0) }) {
                assign(session, to: key)
            }
        }

        return SlotAllocationResult(
            slots: slots,
            overflowCount: max(0, candidates.count - assignedIDs.count)
        )
    }

    private static func priority(_ state: UnifiedAgentState) -> Int {
        switch state {
        case .requiresInput: 6
        case .error: 5
        case .thinking: 4
        case .complete: 3
        case .idle: 2
        case .unassigned: 0
        }
    }
}
