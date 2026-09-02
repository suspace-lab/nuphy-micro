import Foundation
import Testing
@testable import AgentLightCore

@Test("a live Native Shim owner suppresses only legacy Codex hooks")
func nativeSourceGate() throws {
    let directory = FileManager.default.temporaryDirectory
        .appending(path: UUID().uuidString, directoryHint: .isDirectory)
    let gate = CodexStateSourceGate(url: directory.appending(path: "owner.json"))
    defer { try? FileManager.default.removeItem(at: directory) }

    #expect(gate.shouldAcceptHook(for: .codex))
    try gate.activate()
    #expect(!gate.shouldAcceptHook(for: .codex))
    #expect(gate.shouldAcceptHook(for: .claudeCode))
    gate.deactivate()
    #expect(gate.shouldAcceptHook(for: .codex))
}
