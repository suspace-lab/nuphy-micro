import Foundation

public struct AgentSourcePolicy: Equatable, Sendable {
    public let source: AgentObservationSource
    public let expireAfter: TimeInterval

    public init(
        source: AgentObservationSource,
        expireAfter: TimeInterval
    ) {
        self.source = source
        self.expireAfter = expireAfter
    }

    public static let defaults: [AgentObservationSource: AgentSourcePolicy] = [
        .nativeHooks: .init(
            source: .nativeHooks, expireAfter: 15 * 60
        ),
        .codexMicro: .init(
            source: .codexMicro, expireAfter: 15 * 60
        ),
        .ccamCodex: .init(
            source: .ccamCodex, expireAfter: 15 * 60
        ),
        .ccamClaudeCode: .init(
            source: .ccamClaudeCode, expireAfter: 15 * 60
        ),
        .codeIsland: .init(
            source: .codeIsland, expireAfter: 15 * 60
        ),
    ]
}

public struct CanonicalAgentTask: Identifiable, Equatable, Sendable {
    public let id: String
    public let provider: AgentProviderID
    public let sessionID: String
    public let taskID: String?
    public let observations: [AgentObservationSource: UnifiedTaskObservation]
    public let state: UnifiedAgentState
    public let title: String?
    public let cwd: String?
    public let unread: Bool
    public let authoritativeSource: AgentObservationSource
    public let updatedAt: Date
    public let sourceSlot: Int?
    public let supportsSelection: Bool
}

/// Retains the latest observation from every source and derives a canonical
/// task without exposing provider schemas or device transport details.
public struct AgentStateAggregator: Sendable {
    public let policies: [AgentObservationSource: AgentSourcePolicy]
    public private(set) var activeSources: [AgentProviderID: AgentObservationSource]
    private var observations: [String: [AgentObservationSource: UnifiedTaskObservation]] = [:]
    private var acknowledgedAt: [String: Date] = [:]

    public init(
        policies: [AgentObservationSource: AgentSourcePolicy] = AgentSourcePolicy.defaults,
        activeSources: [AgentProviderID: AgentObservationSource] = [
            .codex: .codexMicro,
            .claudeCode: .nativeHooks,
        ]
    ) {
        self.policies = policies
        self.activeSources = activeSources
    }

    /// Selects exactly one monitoring source for a provider. Observations from
    /// other sources remain cached so switching is immediate, but they cannot
    /// influence the provider's canonical task list.
    public mutating func setActiveSource(
        _ source: AgentObservationSource,
        for provider: AgentProviderID
    ) {
        activeSources[provider] = source
    }

    public func activeSource(for provider: AgentProviderID) -> AgentObservationSource? {
        activeSources[provider]
    }

    public mutating func ingestSnapshot(
        source: AgentObservationSource,
        observations incoming: [UnifiedTaskObservation]
    ) {
        for observation in incoming where observation.source == source {
            let key = canonicalID(for: observation)
            observations[key, default: [:]][source] = observation
        }
    }

    public mutating func acknowledge(taskID: String, at date: Date = Date()) {
        acknowledgedAt[taskID] = date
    }

    public mutating func tasks(now: Date = Date()) -> [CanonicalAgentTask] {
        prune(now: now)
        return observations.compactMap { id, values in
            guard let provider = values.values.first?.provider,
                  let activeSource = activeSources[provider],
                  let activeObservation = values[activeSource]
            else { return nil }
            return derive(
                id: id,
                observations: [activeSource: activeObservation]
            )
        }.sorted {
            if Self.statePriority($0.state) != Self.statePriority($1.state) {
                return Self.statePriority($0.state) > Self.statePriority($1.state)
            }
            if $0.updatedAt != $1.updatedAt { return $0.updatedAt > $1.updatedAt }
            return $0.id < $1.id
        }
    }

    private func canonicalID(for observation: UnifiedTaskObservation) -> String {
        let identity = observation.taskID ?? observation.sessionID
        return "\(observation.provider.rawValue):\(identity)"
    }

    private mutating func prune(now: Date) {
        for (id, values) in observations {
            let retained = values.filter { source, observation in
                let expiry = policies[source]?.expireAfter ?? 15 * 60
                return now.timeIntervalSince(observation.timestamp) <= expiry
            }
            if retained.isEmpty {
                observations.removeValue(forKey: id)
                acknowledgedAt.removeValue(forKey: id)
            } else {
                observations[id] = retained
            }
        }
    }

    private func derive(
        id: String,
        observations values: [AgentObservationSource: UnifiedTaskObservation]
    ) -> CanonicalAgentTask? {
        guard let authoritative = values.values.first else { return nil }
        let acknowledged = acknowledgedAt[id].map { $0 >= authoritative.timestamp } ?? false
        let state: UnifiedAgentState = acknowledged && authoritative.status == .complete
            ? .idle : authoritative.status
        return CanonicalAgentTask(
            id: id,
            provider: authoritative.provider,
            sessionID: authoritative.sessionID,
            taskID: authoritative.taskID,
            observations: values,
            state: state,
            title: authoritative.title,
            cwd: authoritative.cwd,
            unread: authoritative.unread && !acknowledged,
            authoritativeSource: authoritative.source,
            updatedAt: authoritative.timestamp,
            sourceSlot: authoritative.sourceSlot,
            supportsSelection: authoritative.supportsSelection
        )
    }

    private static func statePriority(_ state: UnifiedAgentState) -> Int {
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

public extension CanonicalAgentTask {
    var unifiedSession: UnifiedAgentSession {
        UnifiedAgentSession(
            id: SourceSessionID(rawValue: id),
            provider: provider,
            source: authoritativeSource.rawValue,
            projectPath: cwd,
            title: title,
            state: state,
            attentionReason: state == .requiresInput ? .input : nil,
            sourceSlot: sourceSlot,
            supportsSelection: supportsSelection,
            updatedAt: updatedAt
        )
    }
}

public extension SlotAllocationResult {
    func codexMicroSnapshot(generation: UInt32) throws -> CodexMicroSnapshot {
        let states = slots.map { assignment -> CodexMicroSlotState in
            guard let assignment else { return CodexMicroSlotState.unassigned }
            return switch assignment.session.state {
            case .unassigned: .unassigned
            case .idle: .idle
            case .thinking: .thinking
            case .complete: .complete
            case .requiresInput: .requiresInput
            case .error: .error
            }
        }
        return try CodexMicroSnapshot(generation: generation, slots: states)
    }
}
