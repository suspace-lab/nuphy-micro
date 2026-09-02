import Foundation
import Testing
@testable import AgentLightApp

@Test("diagnostic trace is bounded by age and capacity")
func diagnosticTraceBounds() {
    var trace = DiagnosticTrace(appSessionId: "0000000000000001", capacity: 2, retentionMs: 100)
    for time in [UInt64(0), 50, 200] {
        trace.append(DiagnosticEvent(
            appSessionId: "ignored", wallClock: .init(timeIntervalSince1970: 0),
            monotonicMs: time, stage: .source, kind: .sourceSnapshot
        ), nowMs: time)
    }
    #expect(trace.events.map(\.monotonicMs) == [200])
}

@Test("raw bytes are captured only inside the bounded diagnostic session")
func diagnosticTraceRawBytePrivacy() {
    var trace = DiagnosticTrace(appSessionId: "A", capacity: 10, retentionMs: 1_000_000)
    func event(_ time: UInt64) -> DiagnosticEvent {
        DiagnosticEvent(
            appSessionId: "ignored", wallClock: .init(timeIntervalSince1970: 0),
            monotonicMs: time, stage: .send, kind: .snapshot,
            rawBytes: [0xAD, 0x01], rawByteCount: 2
        )
    }
    trace.append(event(0), nowMs: 0)
    _ = trace.beginCapture(id: 37, nowMs: 1)
    trace.append(event(2), nowMs: 2)
    trace.append(event(60_002), nowMs: 60_002)

    #expect(trace.events[0].rawBytes == nil)
    #expect(trace.events[1].captureId == 37)
    #expect(trace.events[1].rawBytes == [0xAD, 0x01])
    #expect(trace.events[2].captureId == nil)
    #expect(trace.events[2].rawBytes == nil)
    #expect(trace.events.allSatisfy { $0.rawByteCount == 2 })
}

@Test("inbound diagnostic symbols use the same capture-only raw-byte boundary")
func diagnosticInboundSymbolPrivacy() {
    var trace = DiagnosticTrace(appSessionId: "S", capacity: 10, retentionMs: 1_000_000)
    func append(_ symbol: UInt8, at time: UInt64) {
        trace.append(DiagnosticEvent(
            appSessionId: "ignored", wallClock: .init(timeIntervalSince1970: 0),
            monotonicMs: time, stage: .acknowledgment, kind: .diagnosticSymbol,
            logicalCodes: [symbol], rawBytes: [symbol], rawByteCount: 1
        ), nowMs: time)
    }
    append(7, at: 0)
    _ = trace.beginCapture(id: 91, nowMs: 1)
    append(0, at: 2)

    #expect(trace.events[0].logicalCodes == [7])
    #expect(trace.events[0].rawBytes == nil)
    #expect(trace.events[1].captureId == 91)
    #expect(trace.events[1].rawBytes == [0])
}

@Test("BLE session barrier requires a newer HELLO with the exact END nonce")
func diagnosticHelloBarrierCorrelation() {
    #expect(!DiagnosticHelloBarrier.isSatisfied(
        expectedNonce: 19, after: 7, currentEpoch: 7, lastNonce: 19
    ))
    #expect(!DiagnosticHelloBarrier.isSatisfied(
        expectedNonce: 19, after: 7, currentEpoch: 8, lastNonce: 0
    ))
    #expect(DiagnosticHelloBarrier.isSatisfied(
        expectedNonce: 19, after: 7, currentEpoch: 8, lastNonce: 19
    ))
}

@Test("diagnostic capture gate permits only one ready session")
func diagnosticCaptureSingleFlightGate() {
    #expect(DiagnosticCaptureGate.canBegin(
        supported: true, hasActiveCapture: false,
        counterCaptureInProgress: false, transportReady: true
    ))
    #expect(!DiagnosticCaptureGate.canBegin(
        supported: true, hasActiveCapture: true,
        counterCaptureInProgress: false, transportReady: true
    ))
    #expect(!DiagnosticCaptureGate.canBegin(
        supported: true, hasActiveCapture: false,
        counterCaptureInProgress: true, transportReady: true
    ))
    #expect(!DiagnosticCaptureGate.canBegin(
        supported: true, hasActiveCapture: false,
        counterCaptureInProgress: false, transportReady: false
    ))
}

@Test("BLE preflight is tagged but raw capture starts after counters-before")
func diagnosticTraceBeginAnchor() {
    var trace = DiagnosticTrace(appSessionId: "A", capacity: 10, retentionMs: 1_000_000)
    _ = trace.beginCapture(id: 37, nowMs: 1, startsRawBytes: false)
    trace.append(DiagnosticEvent(
        appSessionId: "ignored", wallClock: .init(timeIntervalSince1970: 0),
        monotonicMs: 2, stage: .source, kind: .sourceSnapshot,
        sourceGeneration: 9, sourceStates: [.thinking]
    ), nowMs: 2)
    trace.append(DiagnosticEvent(
        appSessionId: "ignored", wallClock: .init(timeIntervalSince1970: 0),
        monotonicMs: 10_000, stage: .acknowledgment, kind: .stateProof,
        rawBytes: [1]
    ), nowMs: 10_000)
    trace.anchorCapture(id: 37, nowMs: 20_000)
    trace.append(DiagnosticEvent(
        appSessionId: "ignored", wallClock: .init(timeIntervalSince1970: 0),
        monotonicMs: 70_000, stage: .acknowledgment, kind: .stateProof,
        rawBytes: [2]
    ), nowMs: 70_000)
    trace.append(DiagnosticEvent(
        appSessionId: "ignored", wallClock: .init(timeIntervalSince1970: 0),
        monotonicMs: 80_001, stage: .acknowledgment, kind: .stateProof,
        rawBytes: [3]
    ), nowMs: 80_001)
    trace.append(DiagnosticEvent(
        appSessionId: "ignored", wallClock: .init(timeIntervalSince1970: 0),
        monotonicMs: 130_000, stage: .acknowledgment, kind: .counters
    ), nowMs: 130_000)

    #expect(trace.events[0].captureId == 37)
    #expect(trace.events[0].sourceGeneration == 9)
    #expect(trace.events[1].captureId == 37)
    #expect(trace.events[1].rawBytes == nil)
    #expect(trace.events[2].captureId == 37)
    #expect(trace.events[2].rawBytes == [2])
    #expect(trace.events[3].captureId == nil)
    #expect(trace.events[3].rawBytes == nil)
    #expect(trace.supportEvents(captureId: 37).contains { $0.monotonicMs == 130_000 })
}

@Test("a failed BEGIN cancels raw-byte capture without deleting its prelude")
func diagnosticTraceBeginFailure() {
    var trace = DiagnosticTrace(appSessionId: "A", capacity: 10, retentionMs: 1_000_000)
    trace.append(DiagnosticEvent(
        appSessionId: "ignored", wallClock: .init(timeIntervalSince1970: 0),
        monotonicMs: 1, stage: .plan, kind: .diagnosticRequest,
        rawBytes: [1], rawByteCount: 1
    ), nowMs: 1)
    _ = trace.beginCapture(id: 37, nowMs: 2)
    trace.cancelCapture(id: 37)
    trace.append(DiagnosticEvent(
        appSessionId: "ignored", wallClock: .init(timeIntervalSince1970: 0),
        monotonicMs: 3, stage: .send, kind: .failure,
        rawBytes: [2], rawByteCount: 1, succeeded: false
    ), nowMs: 3)

    #expect(trace.events.map(\.captureId) == [nil, nil])
    #expect(trace.events.allSatisfy { $0.rawBytes == nil && $0.rawByteCount == 1 })
}

@Test("diagnostic JSONL exposes only the closed privacy-safe schema")
func diagnosticTraceSchemaPrivacy() throws {
    var trace = DiagnosticTrace(appSessionId: "B", capacity: 10, retentionMs: 1_000)
    let sequence = trace.nextTxSequence()
    trace.append(DiagnosticEvent(
        appSessionId: "ignored", txSequence: sequence, wireNonce: 19,
        wallClock: .init(timeIntervalSince1970: 0), monotonicMs: 1,
        stage: .plan, kind: .recoverySnapshot, reason: .terminalClear,
        sourceGeneration: 4, sourceStates: [.unassigned, .thinking],
        states: [.off, .working], activeKeyCount: 2, selectedKey: nil
    ), nowMs: 1)
    let text = try #require(String(data: trace.jsonLines(), encoding: .utf8))
    #expect(text.contains("\"stage\":\"plan\""))
    #expect(text.contains("\"schema\":4"))
    #expect(text.contains("\"wireNonce\":19"))
    #expect(text.contains("\"sourceStates\":[\"unassigned\",\"thinking\"]"))
    #expect(!text.localizedCaseInsensitiveContains("title"))
    #expect(!text.localizedCaseInsensitiveContains("prompt"))
    #expect(!text.localizedCaseInsensitiveContains("path"))
}

@Test("support timeline keeps the 30-second prelude and excludes other captures")
func diagnosticSupportTimelineScope() {
    var trace = DiagnosticTrace(appSessionId: "C", capacity: 20, retentionMs: 1_000_000)
    func append(_ time: UInt64) {
        trace.append(DiagnosticEvent(
            appSessionId: "ignored", wallClock: .init(timeIntervalSince1970: 0),
            monotonicMs: time, stage: .source, kind: .sourceSnapshot
        ), nowMs: time)
    }
    append(1)
    append(70_001)
    _ = trace.beginCapture(id: 37, nowMs: 100_000)
    append(100_001)
    append(160_002)
    append(165_000)
    _ = trace.beginCapture(id: 38, nowMs: 170_000)
    append(170_001)
    trace.cancelCapture(id: 38)
    append(170_002)

    let selected = trace.supportEvents(captureId: 37)
    #expect(selected.map(\.monotonicMs) == [70_001, 100_001, 160_002, 165_000])
    #expect(!selected.contains { $0.captureId == 38 })
    #expect(!selected.contains { $0.monotonicMs == 170_002 })
}

@Test("a late visible observation stays attached without reopening raw capture")
func lateDiagnosticObservationStaysAttached() {
    var trace = DiagnosticTrace(appSessionId: "late", capacity: 20, retentionMs: 1_000_000)
    let captureId: UInt32 = 42
    _ = trace.beginCapture(id: captureId, nowMs: 1_000)
    trace.append(DiagnosticEvent(
        appSessionId: "late", captureId: captureId,
        wallClock: .init(timeIntervalSince1970: 0), monotonicMs: 200_000,
        stage: .output, kind: .observedOutput, observedSlot: 6,
        observedFactoryEffect: true
    ), nowMs: 200_000)

    let observation = trace.events.last
    #expect(observation?.captureId == captureId)
    #expect(observation?.rawBytes == nil)
    #expect(trace.supportEvents(captureId: captureId).contains {
        $0.kind == .observedOutput && $0.observedFactoryEffect == true
    })
}

@Test("wake-to-ready latency uses monotonic connection events")
func wakeToReadyLatency() {
    var trace = DiagnosticTrace(appSessionId: "wake", capacity: 20, retentionMs: 1_000_000)
    trace.append(DiagnosticEvent(
        appSessionId: "wake", wallClock: .init(timeIntervalSince1970: 0),
        monotonicMs: 10_000, stage: .connection, kind: .systemWake,
        succeeded: true
    ), nowMs: 10_000)
    trace.append(DiagnosticEvent(
        appSessionId: "wake", wallClock: .init(timeIntervalSince1970: 0),
        monotonicMs: 10_125, stage: .connection, kind: .connected,
        succeeded: true, connectionTransport: .usb
    ), nowMs: 10_125)
    trace.append(DiagnosticEvent(
        appSessionId: "wake", wallClock: .init(timeIntervalSince1970: 0),
        monotonicMs: 10_480, stage: .connection, kind: .connected,
        succeeded: true, connectionTransport: .bluetooth
    ), nowMs: 10_480)

    #expect(trace.latestRecoveryLatencyMs(transport: .usb) == 125)
    #expect(trace.latestRecoveryLatencyMs(transport: .bluetooth) == 480)
}

@Test("disconnect-to-ready latency uses one transport epoch")
func reconnectLatency() {
    var trace = DiagnosticTrace(appSessionId: "reconnect", capacity: 20, retentionMs: 1_000_000)
    trace.append(DiagnosticEvent(
        appSessionId: "reconnect", wallClock: .init(timeIntervalSince1970: 0),
        monotonicMs: 20_000, stage: .connection, kind: .disconnected,
        succeeded: false, connectionTransport: .bluetooth
    ), nowMs: 20_000)
    trace.append(DiagnosticEvent(
        appSessionId: "reconnect", wallClock: .init(timeIntervalSince1970: 0),
        monotonicMs: 22_350, stage: .connection, kind: .connected,
        succeeded: true, connectionTransport: .bluetooth
    ), nowMs: 22_350)

    #expect(trace.latestReconnectLatencyMs(transport: .bluetooth) == 2_350)
    #expect(trace.latestReconnectLatencyMs(transport: .usb) == nil)
}
