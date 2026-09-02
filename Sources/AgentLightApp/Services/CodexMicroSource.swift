import AgentLightCore
import OSLog

final class CodexMicroAgentController: AgentController, @unchecked Sendable {
    private weak var controller: CodexMicroNativeShimController?

    @MainActor
    init(controller: CodexMicroNativeShimController) {
        self.controller = controller
    }

    func canHandle(task: CanonicalAgentTask, command: AgentCommand) async -> Bool {
        command == .select && task.observations[.codexMicro]?.sourceSlot != nil
    }

    func execute(task: CanonicalAgentTask, command: AgentCommand) async throws {
        guard command == .select,
              let slot = task.observations[.codexMicro]?.sourceSlot else {
            throw AgentCommandRouterError.unsupported
        }
        try await MainActor.run {
            guard let controller else { throw AgentCommandRouterError.unsupported }
            try controller.selectSlot(slot)
        }
    }
}

private let codexMicroLogger = Logger(
    subsystem: "com.qiaosu.NuphyMicro",
    category: "CodexMicro"
)

enum CodexMicroSourceStatus: Equatable, Sendable {
    case unavailable
    case syncing
    case connected
    case incompatible
}

struct CodexMicroSourceUpdate: Equatable, Sendable {
    let snapshot: CodexMicroSnapshot
    let events: [AgentEvent]
}

/// Receive-only state decoder used by the Native Shim bridge. Process launch,
/// synthetic-device discovery, and optional Agent Key input remain isolated in
/// CodexMicroNativeShimController.
actor CodexMicroSource {
    private(set) var status: CodexMicroSourceStatus = .unavailable
    private var decoder = CodexMicroReportDecoder()
    private var state = CodexMicroState()
    private var nextGeneration: UInt32 = 1

    func beginSync() {
        decoder.reset()
        state.disconnect()
        status = .syncing
        codexMicroLogger.info("Codex Micro source is waiting for a thread-status snapshot")
    }

    func ingest(report: [UInt8]) -> [CodexMicroSourceUpdate] {
        guard status == .syncing || status == .connected else { return [] }
        let messages: [CodexMicroCommunityMessage]
        do {
            messages = try decoder.feed(report)
        } catch {
            let header = report.prefix(12).map { String(format: "%02X", $0) }.joined(separator: " ")
            codexMicroLogger.error(
                "Codex Micro report decode failed: \(String(describing: error), privacy: .public); length=\(report.count); header=\(header, privacy: .public)"
            )
            failIncompatible()
            return []
        }

        var updates: [CodexMicroSourceUpdate] = []
        for message in messages {
            do {
                guard let snapshot = try CodexMicroThreadStatusDecoder.snapshot(
                    from: message,
                    generation: nextGeneration,
                    previous: state.snapshot
                ) else { continue }
                guard state.replace(with: snapshot) else { continue }
                if nextGeneration == UInt32.max {
                    state.disconnect()
                    nextGeneration = 1
                } else {
                    nextGeneration += 1
                }
                status = .connected
                let slotSummary = snapshot.slots.enumerated().map { index, slot in
                    "\(index + 1)=\(String(describing: slot))"
                }.joined(separator: ",")
                codexMicroLogger.info(
                    "Accepted Codex Micro snapshot generation=\(snapshot.generation), aggregate=\(String(describing: snapshot.aggregateStatus)), selected=\(snapshot.selectedSlot ?? -1), slots=[\(slotSummary, privacy: .public)]"
                )
                updates.append(CodexMicroSourceUpdate(
                    snapshot: snapshot,
                    events: snapshot.agentEvents
                ))
            } catch {
                let shape = diagnosticShape(of: message.parameters)
                codexMicroLogger.error(
                    "Codex Micro message decode failed: \(String(describing: error), privacy: .public); method=\(message.method, privacy: .public); params=\(shape, privacy: .public)"
                )
                failIncompatible()
                return []
            }
        }
        return updates
    }

    func disconnect() -> [AgentEvent] {
        let clearEvents = state.snapshot?.slots.indices.map { index in
            AgentEvent(
                provider: .codex,
                sessionID: "codex-micro-slot-\(index + 1)",
                status: .idle
            )
        } ?? []
        decoder.reset()
        state.disconnect()
        status = .unavailable
        return clearEvents
    }

    private func failIncompatible() {
        decoder.reset()
        state.disconnect()
        status = .incompatible
    }
}

/// Describes only JSON structure and protocol numbers. String contents are
/// deliberately omitted so diagnostics cannot contain task titles or text.
private func diagnosticShape(of value: AnySendableJSON, depth: Int = 0) -> String {
    guard depth < 5 else { return "<depth-limit>" }
    switch value {
    case .null:
        return "null"
    case .bool(let value):
        return value ? "true" : "false"
    case .number(let value):
        return String(value)
    case .string:
        return "<string>"
    case .array(let values):
        return "[" + values.map { diagnosticShape(of: $0, depth: depth + 1) }
            .joined(separator: ",") + "]"
    case .object(let fields):
        return "{" + fields.keys.sorted().map { key in
            "\(key):\(diagnosticShape(of: fields[key]!, depth: depth + 1))"
        }.joined(separator: ",") + "}"
    }
}
