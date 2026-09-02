import AgentLightCore
import Foundation
import Testing
@testable import AgentLightApp

@Test("Native hook bridge delivers one event over the local socket")
func nativeHookBridgeDelivers() async throws {
    let path = "/tmp/nuphy-hook-test-\(UUID().uuidString.prefix(8))/hooks.sock"
    let monitor = NativeHookMonitor(socketPath: path)
    await monitor.start()
    defer { Task { await monitor.stop() } }
    let available = await monitor.available
    #expect(available)

    let payload = Data(#"{"hook_event_name":"UserPromptSubmit","session_id":"one","turn_id":"turn","cwd":"/project"}"#.utf8)
    #expect(NativeHookBridgeClient.forward(
        provider: .codex, eventName: "UserPromptSubmit", payload: payload, socketPath: path
    ) == .delivered)

    try await waitUntil { await monitor.currentObservations().count == 1 }
    let current = await monitor.currentObservations()
    let observation = try #require(current.first)
    #expect(observation.status == .thinking)
    #expect(observation.sessionID == "one")
}

@Test("Bridge fails open for malformed input and an unavailable socket")
func nativeHookBridgeFailsOpen() {
    let start = Date()
    #expect(NativeHookBridgeClient.forward(
        provider: .codex,
        eventName: "Stop",
        payload: Data("not-json".utf8),
        socketPath: "/tmp/nuphy-hook-missing-\(UUID().uuidString).sock"
    ) == .invalidPayload)
    let valid = Data(#"{"hook_event_name":"Stop","session_id":"one"}"#.utf8)
    #expect(NativeHookBridgeClient.forward(
        provider: .codex,
        eventName: "Stop",
        payload: valid,
        socketPath: "/tmp/nuphy-hook-missing-\(UUID().uuidString).sock"
    ) == .unavailable)
    #expect(Date().timeIntervalSince(start) < 0.5)
}

@Test("Native hook monitor accepts concurrent sessions")
func nativeHookConcurrentSessions() async throws {
    let path = "/tmp/nuphy-hook-concurrent-\(UUID().uuidString.prefix(8))/hooks.sock"
    let monitor = NativeHookMonitor(socketPath: path)
    await monitor.start()
    defer { Task { await monitor.stop() } }

    await withTaskGroup(of: NativeHookBridgeResult.self) { group in
        for index in 0..<12 {
            group.addTask {
                let payload = Data("{\"hook_event_name\":\"PreToolUse\",\"session_id\":\"s\(index)\"}".utf8)
                return NativeHookBridgeClient.forward(
                    provider: .codex,
                    eventName: "PreToolUse",
                    payload: payload,
                    socketPath: path
                )
            }
        }
        for await result in group { #expect(result == .delivered) }
    }
    try await waitUntil { await monitor.currentObservations().count == 12 }
}

@Test("Native hook monitor accepts new events after restart")
func nativeHookMonitorRestarts() async throws {
    let path = "/tmp/nuphy-hook-restart-\(UUID().uuidString.prefix(8))/hooks.sock"
    let monitor = NativeHookMonitor(socketPath: path)
    await monitor.start()
    await monitor.stop()
    #expect(!(await monitor.available))

    await monitor.start()
    #expect(await monitor.available)
    let payload = Data(#"{"hook_event_name":"Stop","session_id":"resumed"}"#.utf8)
    #expect(NativeHookBridgeClient.forward(
        provider: .codex, eventName: "Stop", payload: payload, socketPath: path
    ) == .delivered)
    try await waitUntil { await monitor.currentObservations().contains { $0.sessionID == "resumed" } }
    await monitor.stop()
}

private func waitUntil(
    timeout: Duration = .seconds(2),
    condition: @escaping @Sendable () async -> Bool
) async throws {
    let clock = ContinuousClock()
    let deadline = clock.now.advanced(by: timeout)
    while clock.now < deadline {
        if await condition() { return }
        try await Task.sleep(for: .milliseconds(10))
    }
    Issue.record("Timed out waiting for native hook event")
}
