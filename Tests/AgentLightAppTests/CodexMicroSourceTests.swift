import AgentLightCore
import Foundation
import Testing
@testable import AgentLightApp

private func sourceFrames() throws -> [[UInt8]] {
    let colors = [0, 0xffffff, 0x304ffe, 0x00ff4c, 0xff6d00, 0xff0033]
    let entries: [[String: Any]] = colors.enumerated().map { index, color in
        [
            "id": index,
            "c": color,
            "b": index == 0 ? 0.0 : 1.0,
            "e": index == 0 ? 0 : (index == 2 ? 4 : 1),
            "s": index == 2 ? 0.4 : 0.0,
            "sk": 0,
            "sa": 0,
        ]
    }
    let data = try JSONSerialization.data(
        withJSONObject: ["m": "v.oai.thstatus", "p": entries]
    ) + Data([0x0d, 0x0a])
    return stride(from: 0, to: data.count, by: 61).map { offset in
        let chunk = Array(data[offset..<min(offset + 61, data.count)])
        var frame = Array(repeating: UInt8(0), count: 63)
        frame[0] = 2
        frame[1] = UInt8(chunk.count)
        frame.replaceSubrange(2..<(2 + chunk.count), with: chunk)
        return frame
    }
}

@Test("CodexMicroSource accepts a legacy complete snapshot")
func sourceAcceptsLegacyCompleteSnapshot() async throws {
    let source = CodexMicroSource()
    await source.beginSync()
    #expect(await source.status == .syncing)

    var updates: [CodexMicroSourceUpdate] = []
    for frame in try sourceFrames() {
        updates += await source.ingest(report: frame)
    }
    let update = try #require(updates.first)
    #expect(updates.count == 1)
    #expect(update.snapshot.slots == [.unassigned, .idle, .thinking, .complete, .requiresInput, .error])
    #expect(update.snapshot.selectedSlot == 2)
    #expect(update.events.count == 6)
    #expect(await source.status == .connected)
}

@Test("CodexMicroSource accumulates current Desktop incremental updates")
func sourceAcceptsIncrementalCurrentDesktopStatus() async throws {
    func frames(_ entries: [[String: Any]]) throws -> [[UInt8]] {
        let data = try JSONSerialization.data(
            withJSONObject: ["m": "v.oai.thstatus", "p": entries]
        ) + Data([0x0d, 0x0a])
        return stride(from: 0, to: data.count, by: 61).map { offset in
            let chunk = Array(data[offset..<min(offset + 61, data.count)])
            var frame = Array(repeating: UInt8(0), count: 63)
            frame[0] = 2
            frame[1] = UInt8(chunk.count)
            frame.replaceSubrange(2..<(2 + chunk.count), with: chunk)
            return frame
        }
    }

    let source = CodexMicroSource()
    await source.beginSync()
    var firstUpdates: [CodexMicroSourceUpdate] = []
    for frame in try frames([["id": 0, "c": 0x00ff4c, "e": 1, "m": 0]]) {
        firstUpdates += await source.ingest(report: frame)
    }
    let first = try #require(firstUpdates.first)
    #expect(first.snapshot.slots[0] == .complete)
    #expect(await source.status == .connected)

    var secondUpdates: [CodexMicroSourceUpdate] = []
    for frame in try frames([["id": 2, "c": 0x304ffe, "e": 4, "m": 1]]) {
        secondUpdates += await source.ingest(report: frame)
    }
    let second = try #require(secondUpdates.first)
    #expect(second.snapshot.slots[0] == .complete)
    #expect(second.snapshot.slots[2] == .thinking)
    #expect(second.snapshot.selectedSlot == 2)
}

@Test("CodexMicroSource disconnect atomically clears six Codex sessions")
func sourceDisconnectClearsSessions() async throws {
    let source = CodexMicroSource()
    await source.beginSync()
    for frame in try sourceFrames() {
        _ = await source.ingest(report: frame)
    }
    let events = await source.disconnect()
    #expect(events.count == 6)
    #expect(events.allSatisfy { $0.provider == .codex && $0.status == .idle })
    #expect(await source.status == .unavailable)
}

@Test("CodexMicroSource fails closed on malformed community frames")
func sourceRejectsMalformedFrame() async {
    let source = CodexMicroSource()
    await source.beginSync()
    _ = await source.ingest(report: [1, 2, 3])
    #expect(await source.status == .incompatible)
    #expect(await source.ingest(report: Array(repeating: 0, count: 63)).isEmpty)
}

@Test("Ordered report stream survives rapid multi-frame lighting updates")
func orderedReportStreamPreservesFrameOrder() async throws {
    let source = CodexMicroSource()
    await source.beginSync()
    let reports = AsyncStream<[UInt8]>.makeStream()
    let consumer = Task {
        var updateCount = 0
        for await report in reports.stream {
            updateCount += await source.ingest(report: report).count
        }
        return updateCount
    }

    let messageFrames = try sourceFrames()
    for _ in 0..<50 {
        for frame in messageFrames {
            reports.continuation.yield(frame)
        }
    }
    reports.continuation.finish()

    #expect(await consumer.value == 50)
    #expect(await source.status == .connected)
}
