import AgentLightCore
import Foundation
import Testing
@testable import AgentLightApp

@Test("Codex Micro replay fixture round-trips only normalized state")
func codexMicroReplayFixtureRoundTrips() throws {
    let directory = FileManager.default.temporaryDirectory
        .appending(path: UUID().uuidString, directoryHint: .isDirectory)
    defer { try? FileManager.default.removeItem(at: directory) }
    let store = CodexMicroReplayFixtureStore(url: directory.appending(path: "fixture.json"))
    let snapshot = try CodexMicroSnapshot(
        generation: 9,
        slots: [.thinking, .idle, .complete, .requiresInput, .error, .unassigned],
        selectedSlot: 0
    )

    try store.beginRecording()
    try store.append(snapshot, capturedAt: Date(timeIntervalSince1970: 123))
    let fixture = try store.load()

    #expect(store.exists)
    #expect(fixture.schema == CodexMicroReplayFixture.schema)
    #expect(fixture.samples.count == 1)
    #expect(fixture.samples[0].capturedAt == Date(timeIntervalSince1970: 123))
    #expect(fixture.samples[0].snapshot == snapshot)
    let encoded = try String(decoding: Data(contentsOf: store.url), as: UTF8.self)
    #expect(!encoded.contains("title"))
    #expect(!encoded.contains("path"))
    #expect(!encoded.contains("prompt"))
}

@MainActor
@Test("Codex Micro replay releases its diagnostic overlay when no live source exists")
func codexMicroReplayReleasesOverlay() async throws {
    let directory = FileManager.default.temporaryDirectory
        .appending(path: UUID().uuidString, directoryHint: .isDirectory)
    defer { try? FileManager.default.removeItem(at: directory) }
    let store = CodexMicroReplayFixtureStore(url: directory.appending(path: "fixture.json"))
    let snapshot = try CodexMicroSnapshot(
        generation: 4,
        slots: [.thinking, .idle, .unassigned, .unassigned, .unassigned, .unassigned],
        selectedSlot: 0
    )
    try store.beginRecording()
    try store.append(snapshot, capturedAt: Date(timeIntervalSince1970: 123))

    let controller = CodexMicroNativeShimController(replayStore: store)
    var observed: [(CodexMicroSnapshot?, Bool)] = []
    controller.onSnapshotChanged = { observed.append(($0, $1)) }

    try await controller.replayRecordedSequence()

    #expect(observed.count == 2)
    #expect(observed[0].0 == snapshot)
    #expect(observed[0].1)
    #expect(observed[1].0 == nil)
    #expect(!observed[1].1)
}
