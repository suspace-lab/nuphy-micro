import AgentLightCore
import Foundation

enum AgentKeysTaskLayout {
    static func allocate(
        tasks: [CanonicalAgentTask],
        bindings: [Int: KeyboardKeyBinding],
        takenOverKeys: Set<Int>,
        previous: [Int: String] = [:]
    ) -> [Int: String] {
        var result: [Int: String] = [:]
        let currentTasks = Dictionary(uniqueKeysWithValues: tasks.map { ($0.id, $0) })

        for (key, taskID) in previous {
            guard takenOverKeys.contains(key), let task = currentTasks[taskID],
                  bindings[key]?.provider.matches(task.provider) == true else { continue }
            result[key] = taskID
        }

        let ordered = tasks.sorted {
            if priority($0.state) != priority($1.state) {
                return priority($0.state) > priority($1.state)
            }
            if $0.updatedAt != $1.updatedAt { return $0.updatedAt > $1.updatedAt }
            return $0.id < $1.id
        }
        for task in ordered where !result.values.contains(task.id) {
            let allProviderKeys = takenOverKeys.sorted().filter {
                bindings[$0]?.provider.matches(task.provider) == true
            }
            let available = allProviderKeys.filter { result[$0] == nil }
            guard !available.isEmpty else { continue }
            let sourceKey = task.sourceSlot.flatMap {
                allProviderKeys.indices.contains($0) ? allProviderKeys[$0] : nil
            }
            result[sourceKey.flatMap { available.contains($0) ? $0 : nil } ?? available[0]] = task.id
        }
        return result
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

extension KeyboardBindingProvider {
    var agentProvider: AgentProvider? {
        switch self {
        case .none: nil
        case .codex: .codex
        case .claudeCode: .claudeCode
        }
    }

    var providerID: AgentProviderID? {
        switch self {
        case .none: nil
        case .codex: .codex
        case .claudeCode: .claudeCode
        }
    }

    func matches(_ provider: AgentProviderID) -> Bool {
        providerID == provider
    }
}

extension AgentProviderID {
    var agentProvider: AgentProvider { self == .claudeCode ? .claudeCode : .codex }
    var displayName: String { self == .claudeCode ? "Claude Code" : "Codex" }
}

extension UnifiedAgentState {
    var agentKeysTitle: String {
        switch self {
        case .unassigned: "Unassigned"
        case .idle: "Idle"
        case .thinking: "Working"
        case .complete: "Done"
        case .requiresInput: "Needs input"
        case .error: "Error"
        }
    }

    var agentKeysSymbol: String {
        switch self {
        case .unassigned: "questionmark.circle"
        case .idle: "pause.circle"
        case .thinking: "bolt.fill"
        case .complete: "checkmark.circle.fill"
        case .requiresInput: "exclamationmark.circle.fill"
        case .error: "xmark.octagon.fill"
        }
    }
}
