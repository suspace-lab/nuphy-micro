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
    /// Actual winners, resolved independently per provider by `tasks(now:)`.
    public private(set) var activeSources: [AgentProviderID: AgentObservationSource] = [:]
    public private(set) var sourcePriorities: [AgentProviderID: [AgentObservationSource]]
    public private(set) var latestObservationTimes: [AgentObservationSource: Date] = [:]
    private var unavailableSources: Set<AgentObservationSource> = []
    private var observations: [String: [AgentObservationSource: UnifiedTaskObservation]] = [:]
    private var completionStartedAt: [String: [AgentObservationSource: Date]] = [:]
    private var acknowledgedCompletions: [String: Set<AgentObservationSource>] = [:]

    public static let defaultSourcePriorities: [AgentProviderID: [AgentObservationSource]] = [
        .codex: [.codexMicro, .nativeHooks, .ccamCodex, .codeIsland],
        .claudeCode: [.nativeHooks, .ccamClaudeCode, .codeIsland],
    ]

    public init(
        policies: [AgentObservationSource: AgentSourcePolicy] = AgentSourcePolicy.defaults,
        activeSources: [AgentProviderID: AgentObservationSource]? = nil,
        sourcePriorities: [AgentProviderID: [AgentObservationSource]]? = nil
    ) {
        self.policies = policies
        // Explicit single-source clients remain supported. The application
        // supplies the complete ordered source list for every provider.
        self.sourcePriorities = sourcePriorities
            ?? activeSources?.mapValues { [$0] }
            ?? Self.defaultSourcePriorities
    }

    public mutating func setSourcePriorities(_ priorities: [AgentProviderID: [AgentObservationSource]]) {
        sourcePriorities = priorities
    }

    /// A transport failure excludes its cached observations immediately;
    /// recovery still needs an unexpired event before the source can win.
    public mutating func setSourceAvailable(_ available: Bool, source: AgentObservationSource) {
        if available { unavailableSources.remove(source) }
        else { unavailableSources.insert(source) }
    }

    /// Explicit single-source mode for clients that intentionally restrict a provider.
    public mutating func setActiveSource(_ source: AgentObservationSource, for provider: AgentProviderID) {
        sourcePriorities[provider] = [source]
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
            if let previous = observations[key]?[source], previous.timestamp > observation.timestamp { continue }
            let previous = observations[key]?[source]
            let changedTurn = observation.metadata["turn_id"]?.stringValue.map {
                $0 != previous?.metadata["turn_id"]?.stringValue
            } ?? false
            if observation.status != .complete || changedTurn {
                acknowledgedCompletions[key]?.remove(source)
                completionStartedAt[key]?.removeValue(forKey: source)
            }
            if observation.status == .complete, completionStartedAt[key]?[source] == nil {
                completionStartedAt[key, default: [:]][source] = observation.timestamp
            }
            observations[key, default: [:]][source] = observation
            latestObservationTimes[source] = max(latestObservationTimes[source] ?? .distantPast, observation.timestamp)
        }
    }

    public mutating func acknowledge(taskID: String, at date: Date = Date()) {
        guard let task = tasks(now: date).first(where: { $0.id == taskID }),
              task.state == .complete else { return }
        acknowledgedCompletions[taskID, default: []].insert(task.authoritativeSource)
    }

    public mutating func tasks(now: Date = Date(), completionAutoClearAfter: TimeInterval? = nil) -> [CanonicalAgentTask] {
        prune(now: now)
        if let seconds = completionAutoClearAfter, seconds.isFinite, seconds > 0 {
            for (id, sources) in completionStartedAt {
                for (source, start) in sources where now.timeIntervalSince(start) >= seconds {
                    acknowledgedCompletions[id, default: []].insert(source)
                }
            }
        }
        // Select the provider's whole snapshot, never a separate winner for
        // each task. Lower-priority sources keep receiving and caching events.
        var available: [AgentProviderID: Set<AgentObservationSource>] = [:]
        for values in observations.values {
            for observation in values.values where observation.status != .unassigned
                && !unavailableSources.contains(observation.source) {
                available[observation.provider, default: []].insert(observation.source)
            }
        }
        activeSources = sourcePriorities.reduce(into: [:]) { result, item in
            result[item.key] = item.value.first { available[item.key]?.contains($0) == true }
        }
        return observations.compactMap { id, values in
            guard let provider = values.values.first?.provider,
                  let activeSource = activeSources[provider],
                  let activeObservation = values[activeSource], activeObservation.status != .unassigned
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
                acknowledgedCompletions.removeValue(forKey: id)
                completionStartedAt.removeValue(forKey: id)
            } else {
                acknowledgedCompletions[id] = acknowledgedCompletions[id]?.intersection(Set(retained.keys))
                completionStartedAt[id] = completionStartedAt[id]?.filter { retained[$0.key] != nil }
                observations[id] = retained
            }
        }
    }

    private func derive(
        id: String,
        observations values: [AgentObservationSource: UnifiedTaskObservation]
    ) -> CanonicalAgentTask? {
        guard let authoritative = values.values.first else { return nil }
        let acknowledged = acknowledgedCompletions[id]?.contains(authoritative.source) ?? false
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
