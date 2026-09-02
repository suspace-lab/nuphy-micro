import Foundation
import Testing
@testable import AgentLightCore

private func communityFrames(_ object: Any, prefixed: Bool = false) throws -> [[UInt8]] {
    let json = try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])
    let payload = json + Data([0x0d, 0x0a])
    return stride(from: 0, to: payload.count, by: 61).map { offset in
        let chunk = Array(payload[offset..<min(offset + 61, payload.count)])
        var frame = Array(repeating: UInt8(0), count: prefixed ? 64 : 63)
        let start = prefixed ? 1 : 0
        if prefixed { frame[0] = 6 }
        frame[start] = 2
        frame[start + 1] = UInt8(chunk.count)
        frame.replaceSubrange((start + 2)..<(start + 2 + chunk.count), with: chunk)
        return frame
    }
}

private func threadEntry(
    _ id: Int,
    color: UInt32,
    brightness: Double = 1,
    effect: Int = 1,
    speed: Double = 0
) -> [String: Any] {
    ["id": id, "c": color, "b": brightness, "e": effect, "s": speed, "sk": 0, "sa": 0]
}

private func threadMessage(_ entries: [[String: Any]]) -> [String: Any] {
    ["m": "v.oai.thstatus", "p": entries]
}

@Test("Community Report 6 decoder reassembles USB and BLE-prefixed frames")
func communityFrameReassembly() throws {
    let object: [String: Any] = [
        "m": "v.oai.thstatus",
        "p": (0..<6).map { threadEntry($0, color: 0x304ffe) },
    ]
    for prefixed in [false, true] {
        var decoder = CodexMicroReportDecoder()
        var messages: [CodexMicroCommunityMessage] = []
        for frame in try communityFrames(object, prefixed: prefixed) {
            messages += try decoder.feed(frame)
        }
        #expect(messages.count == 1)
        #expect(messages.first?.method == "v.oai.thstatus")
    }
}

@Test("Community decoder ignores other opcodes and strips unknown payloads")
func communityDecoderSanitizesUnknownMessages() throws {
    var decoder = CodexMicroReportDecoder()
    #expect(try decoder.feed(Array(repeating: 0, count: 63)).isEmpty)

    let frames = try communityFrames([
        "m": "device.status",
        "p": ["battery": 91, "unexpected": "discard me"],
    ])
    var messages: [CodexMicroCommunityMessage] = []
    for frame in frames {
        messages += try decoder.feed(frame)
    }
    let message = try #require(messages.first)
    #expect(message.method == "device.status")
    #expect(message.parameters == .null)
}

@Test("Community decoder rejects malformed lengths and bounds its buffer")
func communityDecoderBoundsInput() throws {
    var badLength = Array(repeating: UInt8(0), count: 63)
    badLength[0] = 2
    badLength[1] = 62
    var decoder = CodexMicroReportDecoder()
    #expect(throws: CodexMicroCommunityProtocolError.invalidChunkLength(62)) {
        try decoder.feed(badLength)
    }

    var full = Array(repeating: UInt8(ascii: "x"), count: 63)
    full[0] = 2
    full[1] = 61
    var didOverflow = false
    for _ in 0..<300 {
        do {
            _ = try decoder.feed(full)
        } catch CodexMicroCommunityProtocolError.bufferLimitExceeded {
            didOverflow = true
            break
        }
    }
    #expect(didOverflow)
}

@Test("Community thread status maps all six factory colors and selected breath")
func communityThreadStatusMapping() throws {
    let entries = [
        threadEntry(0, color: 0, brightness: 0, effect: 0),
        threadEntry(1, color: 0xffffff),
        threadEntry(2, color: 0x304ffe),
        threadEntry(3, color: 0x00ff4c, effect: 4, speed: 0.4),
        threadEntry(4, color: 0xff6d00),
        threadEntry(5, color: 0xff0033),
    ]
    var decoder = CodexMicroReportDecoder()
    var messages: [CodexMicroCommunityMessage] = []
    for frame in try communityFrames(threadMessage(entries)) {
        messages += try decoder.feed(frame)
    }
    let message = try #require(messages.first)
    let snapshot = try #require(try CodexMicroThreadStatusDecoder.snapshot(
        from: message,
        generation: 88
    ))
    #expect(snapshot.generation == 88)
    #expect(snapshot.slots == [.unassigned, .idle, .thinking, .complete, .requiresInput, .error])
    #expect(snapshot.selectedSlot == 3)
}

@Test("Current Desktop thread status accepts incremental e/m updates")
func currentDesktopIncrementalThreadStatus() throws {
    func decoded(_ entries: [[String: Any]]) throws -> CodexMicroCommunityMessage {
        var decoder = CodexMicroReportDecoder()
        var messages: [CodexMicroCommunityMessage] = []
        for frame in try communityFrames(threadMessage(entries)) {
            messages += try decoder.feed(frame)
        }
        return try #require(messages.first)
    }

    // This is the exact field shape exercised by codex-micro-app's self-test.
    let first = try #require(try CodexMicroThreadStatusDecoder.snapshot(
        from: decoded([["id": 0, "c": 0x00ff4c, "e": 1, "m": 0]]),
        generation: 1
    ))
    #expect(first.slots == [.complete, .unassigned, .unassigned, .unassigned, .unassigned, .unassigned])
    #expect(first.selectedSlot == nil)

    let second = try #require(try CodexMicroThreadStatusDecoder.snapshot(
        from: decoded([["id": 3, "c": 0x304ffe, "e": 4, "m": 1]]),
        generation: 2,
        previous: first
    ))
    #expect(second.slots == [.complete, .unassigned, .unassigned, .thinking, .unassigned, .unassigned])
    #expect(second.selectedSlot == 3)

    let ordinaryRefresh = try #require(try CodexMicroThreadStatusDecoder.snapshot(
        from: decoded([["id": 3, "c": 0x304ffe, "e": 1, "m": 1]]),
        generation: 3,
        previous: second
    ))
    #expect(ordinaryRefresh.selectedSlot == 3)

    let third = try #require(try CodexMicroThreadStatusDecoder.snapshot(
        from: decoded([["id": 3, "c": 0, "e": 0, "m": 0]]),
        generation: 4,
        previous: ordinaryRefresh
    ))
    #expect(third.slots[3] == .unassigned)
    #expect(third.selectedSlot == nil)
}

@Test("A complete current Desktop snapshot without e=4 retains selection")
func currentDesktopCompleteSnapshotRetainsSelection() throws {
    func decoded(_ entries: [[String: Any]]) throws -> CodexMicroCommunityMessage {
        var decoder = CodexMicroReportDecoder()
        var messages: [CodexMicroCommunityMessage] = []
        for frame in try communityFrames(threadMessage(entries)) {
            messages += try decoder.feed(frame)
        }
        return try #require(messages.first)
    }

    let selected = try CodexMicroSnapshot(
        generation: 1,
        slots: [.thinking, .idle, .idle, .idle, .idle, .idle],
        selectedSlot: 0
    )
    let entries = (0..<CodexMicroSnapshot.slotCount).map { index in
        ["id": index, "c": index == 0 ? 0x304ffe : 0xffffff, "e": 1, "m": 0]
    }
    let retained = try #require(try CodexMicroThreadStatusDecoder.snapshot(
        from: decoded(entries),
        generation: 2,
        previous: selected
    ))
    #expect(retained.selectedSlot == 0)
}

@Test("Community thread status rejects empty, duplicate, and unknown slot data")
func communityThreadStatusRejectsAmbiguity() throws {
    func decoded(_ entries: [[String: Any]]) throws -> CodexMicroCommunityMessage {
        var decoder = CodexMicroReportDecoder()
        var messages: [CodexMicroCommunityMessage] = []
        for frame in try communityFrames(threadMessage(entries)) {
            messages += try decoder.feed(frame)
        }
        return try #require(messages.first)
    }

    let empty = try decoded([])
    #expect(throws: CodexMicroCommunityProtocolError.incompleteSnapshot(0)) {
        try CodexMicroThreadStatusDecoder.snapshot(from: empty, generation: 1)
    }

    var duplicateEntries = (0..<6).map { threadEntry($0, color: 0xffffff) }
    duplicateEntries[5]["id"] = 4
    let duplicate = try decoded(duplicateEntries)
    #expect(throws: CodexMicroCommunityProtocolError.duplicateSlot(4)) {
        try CodexMicroThreadStatusDecoder.snapshot(from: duplicate, generation: 1)
    }

    var unknownEntries = (0..<6).map { threadEntry($0, color: 0xffffff) }
    unknownEntries[2]["c"] = 0x123456
    let unknown = try decoded(unknownEntries)
    #expect(throws: CodexMicroCommunityProtocolError.invalidColor(0x123456)) {
        try CodexMicroThreadStatusDecoder.snapshot(from: unknown, generation: 1)
    }
}
