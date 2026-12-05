import AgentLightCore

/// Mirrors the currently registered controller's selection capability. Viewing
/// a key never routes a command; only the explicit task action uses this gate.
enum AgentTaskInteraction {
    static func canActivate(_ task: CanonicalAgentTask, sourceConnected: Bool) -> Bool {
        if task.authoritativeSource != .codexMicro { return task.localDestination != nil }
        return sourceConnected && task.supportsSelection
            && task.authoritativeSource == .codexMicro
            && task.observations[.codexMicro]?.sourceSlot != nil
    }
}
