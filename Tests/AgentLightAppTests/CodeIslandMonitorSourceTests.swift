import AgentLightCore
import Foundation
import Testing
@testable import AgentLightApp

@Test("CodeIsland source receives loopback webhook events")
func codeIslandSourceReceivesWebhook() async throws {
    let source = CodeIslandMonitorSource(configuration: .init(port: 0, path: "/codeisland/events"))
    await source.start()
    defer { Task { await source.stop() } }
    let url = try #require(await source.webhookURL)
    #expect(url.host == "127.0.0.1")

    var request = URLRequest(url: url)
    request.httpMethod = "POST"
    request.setValue("application/json", forHTTPHeaderField: "Content-Type")
    request.httpBody = Data(#"{"event":"Stop","session_id":"ci-1","source":"codex","cwd":"/project","tool_name":"","timestamp":"2026-09-01T12:00:00.000Z","raw":{}}"#.utf8)
    let (_, response) = try await URLSession.shared.data(for: request)
    #expect((response as? HTTPURLResponse)?.statusCode == 202)

    try await waitForCodeIsland {
        await source.currentObservations().contains {
            $0.sessionID == "ci-1" && $0.status == .complete && $0.source == .codeIsland
        }
    }
}

@Test("CodeIsland source ignores malformed webhook data")
func codeIslandSourceIgnoresMalformedWebhook() async throws {
    let source = CodeIslandMonitorSource(configuration: .init(port: 0, path: "/codeisland/events"))
    await source.start()
    defer { Task { await source.stop() } }
    let url = try #require(await source.webhookURL)
    var request = URLRequest(url: url)
    request.httpMethod = "POST"
    request.httpBody = Data(#"{"event":"Stop"}"#.utf8)
    _ = try await URLSession.shared.data(for: request)
    try await Task.sleep(for: .milliseconds(30))
    #expect(await source.currentObservations().isEmpty)
}

private func waitForCodeIsland(
    timeout: Duration = .seconds(2),
    condition: @escaping @Sendable () async -> Bool
) async throws {
    let clock = ContinuousClock()
    let deadline = clock.now.advanced(by: timeout)
    while clock.now < deadline {
        if await condition() { return }
        try await Task.sleep(for: .milliseconds(10))
    }
    Issue.record("Timed out waiting for CodeIsland webhook observation")
}
