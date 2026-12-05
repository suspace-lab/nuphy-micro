import AgentLightCore
import Foundation

/// A bounded in-memory receipt history, separate from the latest task snapshot.
/// Raw hook payloads (prompts, tool arguments, credentials) are not retained here.
struct NativeHookTriggerRecord: Identifiable, Equatable, Sendable {
    let id: UUID
    let receivedAt: Date
    let eventAt: Date
    let provider: AgentProviderID
    let eventName: String
    let sessionID: String
    let turnID: String?
    let toolName: String?
    let cwd: String?
    var title: String?
    let mappedState: UnifiedAgentState?

    init(event: NativeHookEvent, mappedState: UnifiedAgentState?, receivedAt: Date = Date(), title: String? = nil) {
        id = UUID()
        self.receivedAt = receivedAt
        eventAt = event.timestamp
        provider = event.provider
        eventName = event.eventName
        sessionID = event.sessionID
        turnID = event.turnID
        toolName = event.toolName
        cwd = event.cwd
        self.title = title
        self.mappedState = mappedState
    }
}
