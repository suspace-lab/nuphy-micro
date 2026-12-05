import AgentLightCore
import Foundation
import Testing
@testable import AgentLightApp

@Test("Codex titles select latest rename and skip malformed index lines")
func codexHookTitleParsing() {
    let input = """
    {"id":"one","thread_name":" Old ","updated_at":"2026-09-05T10:00:00Z"}
    broken
    {"id":"one","thread_name":"新标题","updated_at":"2026-09-05T10:00:00.500Z"}
    {"id":"one","thread_name":"older","updated_at":"2026-09-04T10:00:00Z"}
    {"id":"two","thread_name":" Other "}
    {"id":"one","thread_name":" "}
    """
    #expect(CodexHookTitleStore.parse(input) == ["one": "新标题", "two": "Other"])
}

@Test("Native hook titles refresh after late generation without changing task events")
func nativeHookTitlesRefresh() async throws {
    let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let store = CodexHookTitleStore(environment: ["CODEX_HOME": root.path])
    let monitor = NativeHookMonitor(socketPath: "/tmp/nuphy-title-\(UUID().uuidString.prefix(8))/hooks.sock", titleStore: store)
    let time = Date(timeIntervalSince1970: 100)
    await monitor.ingest(NativeHookEvent(provider: .codex, eventName: "Stop", sessionID: "one", timestamp: time))
    #expect(await monitor.currentObservations().first?.title == nil)
    try Data(#"{"id":"one","thread_name":"Actual task title"}"#.utf8).write(to: store.indexURL)
    await monitor.refreshTitles()
    let updated = try #require(await monitor.currentObservations().first)
    #expect(updated.title == "Actual task title")
    #expect(updated.status == .complete)
    #expect(updated.timestamp == time)
    #expect(updated.source == .nativeHooks)
    #expect(await monitor.currentTriggers().first?.title == "Actual task title")
    #expect(await monitor.currentTriggers().count == 1)
    try Data(#"{"id":"one","thread_name":"Renamed task with longer title"}"#.utf8).write(to: store.indexURL)
    await monitor.refreshTitles()
    #expect(await monitor.currentObservations().first?.title == "Renamed task with longer title")
}
