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
    let receipt = try #require(await monitor.currentTriggers().first)
    #expect(receipt.eventName == "UserPromptSubmit")
    #expect(receipt.sessionID == "one")
    #expect(receipt.mappedState == .thinking)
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

@Test("hook receipt history preserves repeated triggers and unmapped events")
func nativeHookHistoryPreservesReceipts() async throws {
    let monitor = NativeHookMonitor(socketPath: "/tmp/nuphy-history-\(UUID().uuidString.prefix(8))/hooks.sock")
    let event = NativeHookEvent(provider: .codex, eventName: "PreToolUse", sessionID: "same",
        turnID: "turn", toolName: "Read", cwd: "/project", timestamp: Date(timeIntervalSince1970: 100))
    await monitor.ingest(event)
    await monitor.ingest(event)
    await monitor.ingest(NativeHookEvent(provider: .codex, eventName: "UnknownHook", sessionID: "same"))
    let records = await monitor.currentTriggers()
    #expect(records.count == 3)
    #expect(Set(records.map(\.id)).count == 3)
    #expect(records[0].mappedState == nil)
    #expect(records[1].mappedState == .thinking)
    #expect(records[1].toolName == "Read")
    #expect(records[1].turnID == "turn")
    #expect(records[1].eventAt == event.timestamp)
    #expect(records[1].receivedAt > event.timestamp)
    #expect(await monitor.currentObservations().count == 1)
}

@Test("hook receipt history is bounded and clearing does not clear live tasks")
func nativeHookHistoryIsBoundedAndIndependent() async {
    let monitor = NativeHookMonitor(socketPath: "/tmp/nuphy-history-limit-\(UUID().uuidString.prefix(8))/hooks.sock")
    for index in 0..<105 {
        await monitor.ingest(NativeHookEvent(provider: .claudeCode, eventName: "Stop", sessionID: "s-\(index)"))
    }
    let records = await monitor.currentTriggers()
    #expect(records.count == NativeHookMonitor.triggerHistoryLimit)
    #expect(records.first?.sessionID == "s-104")
    #expect(records.last?.sessionID == "s-5")
    await monitor.clearTriggerHistory()
    #expect(await monitor.currentTriggers().isEmpty)
    #expect(await monitor.currentObservations().count == 105)
}

@Test("hook history stream carries complete receipt snapshots through bursts and clear")
func nativeHookHistoryStreamIncludesBursts() async throws {
    let monitor = NativeHookMonitor(socketPath: "/tmp/nuphy-history-stream-\(UUID().uuidString.prefix(8))/hooks.sock")
    var iterator = monitor.triggerSnapshots.makeAsyncIterator()
    let initial = await iterator.next()
    #expect(initial?.isEmpty == true)
    for _ in 0..<3 {
        await monitor.ingest(NativeHookEvent(provider: .codex, eventName: "PreToolUse", sessionID: "one"))
    }
    let burst = try #require(await iterator.next())
    #expect(burst.count == 3)
    await monitor.clearTriggerHistory()
    let cleared = await iterator.next()
    #expect(cleared?.isEmpty == true)
}

@Test("Only a started socket owner can remove the receiver path")
func nativeHookSocketOwnership() async throws {
    let path = "/tmp/nuphy-owner-\(UUID().uuidString.prefix(8))/hooks.sock"
    let monitor = NativeHookMonitor(socketPath: path)
    await monitor.start()
    defer { Task { await monitor.stop() } }
    do {
        let unstarted = NativeHookSocketServer(socketPath: path)
        unstarted.stop()
    }
    let competitor = NativeHookSocketServer(socketPath: path)
    #expect(throws: NativeHookSocketError.self) { try competitor.start() }
    competitor.stop()
    let payload = Data(#"{"hook_event_name":"Stop","session_id":"ownership"}"#.utf8)
    #expect(NativeHookBridgeClient.forward(provider: .codex, eventName: "Stop", payload: payload, socketPath: path) == .delivered)
    try await waitUntil { await monitor.currentObservations().first?.status == .complete }
    await monitor.stop()
    try competitor.start()
    competitor.stop()
}
