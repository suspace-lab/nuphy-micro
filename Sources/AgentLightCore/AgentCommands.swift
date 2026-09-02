import Foundation

public enum AgentCommand: Equatable, Sendable {
    case select
    case open
    case approve
    case deny
    case answer(String)
    case interrupt
    case resume
}

public protocol AgentController: Sendable {
    func canHandle(task: CanonicalAgentTask, command: AgentCommand) async -> Bool
    func execute(task: CanonicalAgentTask, command: AgentCommand) async throws
}

public enum AgentCommandRouterError: Error, Equatable, Sendable {
    case unsupported
}

public actor AgentCommandRouter {
    private var controllers: [any AgentController]

    public init(controllers: [any AgentController] = []) {
        self.controllers = controllers
    }

    public func register(_ controller: any AgentController) {
        controllers.append(controller)
    }

    public func route(_ command: AgentCommand, to task: CanonicalAgentTask) async throws {
        for controller in controllers {
            if await controller.canHandle(task: task, command: command) {
                try await controller.execute(task: task, command: command)
                return
            }
        }
        throw AgentCommandRouterError.unsupported
    }
}
