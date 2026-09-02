import AgentLightCore
import AgentLightHID
import Foundation
import Testing
@testable import AgentLightApp

@Test("purple-slot fixture attributes the first evidenced mismatch")
func diagnosticPurpleAttribution() throws {
    let expected = try testDiagnosticState()
    let firmware = try AgentDiagnosticStateProof(frame: AgentDiagnosticFrame(
        type: .stateProof,
        nonce: 7,
        payload: expected.canonicalBytes + [4, 0, 0, 0] + Array(repeating: 0, count: 10)
    ))

    let outputMismatch = DiagnosticVerdictEngine.evaluate(
        slot: 4,
        expected: expected,
        firmware: firmware,
        render: try renderProof(owner: 1, layer: 1, rgb: [48, 48, 48]),
        observed: .flashingPurple
    )
    #expect(outputMismatch.code == .outputAfterRenderer)
    #expect(outputMismatch.firstMismatch == "visibleOutput")

    let factory = DiagnosticVerdictEngine.evaluate(
        slot: 4,
        expected: expected,
        firmware: firmware,
        render: try renderProof(owner: 0, layer: 0, rgb: [0, 0, 0], effect: 4),
        observed: .flashingPurple
    )
    #expect(factory.code == .factoryRGB)

    let factoryOwnedState = try AgentDiagnosticState(
        states: Array(repeating: .off, count: AgentDiagnosticState.keyCount),
        activeKeyCount: 3,
        features: [.slotLights],
        selectedKey: nil,
        events: Array(repeating: nil, count: AgentDiagnosticState.keyCount),
        synced: true,
        wireCapability: .full8Bit
    )
    let factoryOwnedProof = try AgentDiagnosticStateProof(frame: AgentDiagnosticFrame(
        type: .stateProof,
        nonce: 7,
        payload: factoryOwnedState.canonicalBytes + [4, 0, 0, 0] +
            Array(repeating: 0, count: AgentDiagnosticState.keyCount)
    ))
    let normalFactoryOwner = DiagnosticVerdictEngine.evaluate(
        slot: 4,
        expected: factoryOwnedState,
        firmware: factoryOwnedProof,
        render: try renderProof(owner: 0, layer: 0, rgb: [0, 0, 0], effect: 4),
        observed: nil
    )
    #expect(normalFactoryOwner.code == .consistent)
    #expect(normalFactoryOwner.missingEvidence == ["observedOutput"])

    let observedFactoryOwner = DiagnosticVerdictEngine.evaluate(
        slot: 4,
        expected: factoryOwnedState,
        firmware: factoryOwnedProof,
        render: try renderProof(owner: 0, layer: 0, rgb: [0, 0, 0], effect: 4),
        observed: .factoryEffect
    )
    #expect(observedFactoryOwner.code == .consistent)
    #expect(observedFactoryOwner.confidence == .high)
    #expect(observedFactoryOwner.missingEvidence.isEmpty)

    let purpleFactoryOutput = DiagnosticVerdictEngine.evaluate(
        slot: 4,
        expected: factoryOwnedState,
        firmware: factoryOwnedProof,
        render: try renderProof(owner: 0, layer: 0, rgb: [0, 0, 0], effect: 4),
        observed: .flashingPurple
    )
    #expect(purpleFactoryOutput.code == .factoryRGB)
    #expect(purpleFactoryOutput.confidence == .high)
    #expect(purpleFactoryOutput.firstMismatch == "visibleOutput")
}

@Test("digest mismatch wins before downstream render symptoms")
func diagnosticDigestMismatchAttribution() throws {
    let expected = try testDiagnosticState()
    var actualBytes = expected.canonicalBytes
    actualBytes[1] = 1
    let actual = try AgentDiagnosticState.decodeCanonicalBytes(actualBytes)
    let firmware = try AgentDiagnosticStateProof(frame: AgentDiagnosticFrame(
        type: .stateProof, nonce: 1,
        payload: actual.canonicalBytes + [2, 0, 0, 0] + Array(repeating: 0, count: 10)
    ))
    let verdict = DiagnosticVerdictEngine.evaluate(
        slot: 0, expected: expected, firmware: firmware, render: nil, observed: nil
    )
    #expect(verdict.code == .transportOrParser)
    #expect(verdict.firstMismatch == "states")
}

@Test("missing capture evidence never produces a guessed diagnosis")
func diagnosticInsufficientEvidence() {
    let verdict = DiagnosticVerdictEngine.evaluate(
        slot: 4, expected: nil, firmware: nil, render: nil, observed: .flashingPurple
    )
    #expect(verdict.code == .insufficientEvidence)
    #expect(verdict.confidence == .low)
}

@Test("matching downstream proofs cannot hide a missing capture source")
func diagnosticMissingCaptureSource() throws {
    let expected = try testDiagnosticState()
    let proof = try stateProof(expected, commit: 9)
    let render = try renderProof(owner: 1, layer: 1, rgb: [48, 48, 48])
    let verdict = DiagnosticVerdictEngine.evaluate(slot: 4, evidence: evidence(
        source: nil,
        normalized: expected,
        planned: expected,
        transmitted: expected,
        hid: true,
        firmware: proof,
        render: render,
        observed: .rgb(render.rgbAfterScale)
    ))

    #expect(verdict.code == .insufficientEvidence)
    #expect(verdict.confidence == .low)
    #expect(verdict.missingEvidence == ["sourceState"])
}

@Test("fault-injection matrix attributes the first broken pipeline layer")
func diagnosticFaultInjectionMatrix() throws {
    let base = try testDiagnosticState()
    let changed = try diagnosticState(slot: 0, state: .working)
    let proof = try stateProof(base, commit: 11)
    let changedProof = try stateProof(changed, commit: 11)
    let goodRender = try renderProof(owner: 1, layer: 1, rgb: [48, 48, 48])

    #expect(DiagnosticVerdictEngine.evaluate(slot: 4, evidence: evidence(
        intended: base, source: changed, normalized: changed
    )).code == .stateSource)
    #expect(DiagnosticVerdictEngine.evaluate(slot: 4, evidence: evidence(
        intended: base, source: base, normalized: changed
    )).code == .appNormalize)
    #expect(DiagnosticVerdictEngine.evaluate(slot: 4, evidence: evidence(
        intended: base, source: base, normalized: base, planned: changed
    )).code == .appDeliveryPolicy)
    #expect(DiagnosticVerdictEngine.evaluate(slot: 4, evidence: evidence(
        intended: base, source: base, normalized: base, planned: base, transmitted: changed
    )).code == .encoder)
    #expect(DiagnosticVerdictEngine.evaluate(slot: 4, evidence: evidence(
        intended: base, source: base, normalized: base, planned: base,
        transmitted: base, hid: false
    )).code == .hidTransport)
    #expect(DiagnosticVerdictEngine.evaluate(slot: 4, evidence: evidence(
        intended: base, source: base, normalized: base, planned: base,
        transmitted: base, hid: true, commitBefore: 10, commitAfter: 10
    )).code == .firmwareIngress)

    let before = try counters(rejected: 0, snapshotCRCRejects: 0)
    let after = try counters(rejected: 1, snapshotCRCRejects: 1)
    let parser = DiagnosticVerdictEngine.evaluate(slot: 4, evidence: evidence(
        intended: base, source: base, normalized: base, planned: base,
        transmitted: base, hid: true, commitBefore: 10, commitAfter: 10,
        countersBefore: before, countersAfter: after
    ))
    #expect(parser.code == .firmwareParser)
    #expect(parser.firstMismatch == "parserReject.snapshotCRC")

    let parserWithoutCommitWindow = DiagnosticVerdictEngine.evaluate(
        slot: 4,
        evidence: evidence(
            normalized: base, planned: base, transmitted: base, hid: true,
            countersBefore: before, countersAfter: after
        )
    )
    #expect(parserWithoutCommitWindow.code == .firmwareParser)
    #expect(parserWithoutCommitWindow.firstMismatch == "parserReject.snapshotCRC")

    var retainedEvents = Array<AgentDiagnosticEventType?>(
        repeating: nil, count: AgentDiagnosticState.keyCount
    )
    retainedEvents[4] = .cancelled
    let retained = try AgentDiagnosticState(
        states: base.states,
        activeKeyCount: base.activeKeyCount,
        features: base.features,
        selectedKey: base.selectedKey,
        events: retainedEvents,
        synced: true,
        wireCapability: base.wireCapability
    )
    let expiredProof = try stateProof(retained, commit: 11)
    let lifecycle = DiagnosticVerdictEngine.evaluate(slot: 4, evidence: evidence(
        normalized: base, planned: base, transmitted: base, hid: true,
        firmware: expiredProof
    ))
    #expect(lifecycle.code == .firmwareStateLifecycle)
    #expect(lifecycle.firstMismatch == "expiredEventRetained")

    #expect(DiagnosticVerdictEngine.evaluate(slot: 4, evidence: evidence(
        intended: base, source: base, normalized: base, planned: base,
        transmitted: base, hid: true, commitBefore: 10, commitAfter: 11,
        firmware: changedProof
    )).code == .transportOrParser)
    #expect(DiagnosticVerdictEngine.evaluate(slot: 4, evidence: evidence(
        intended: base, source: base, normalized: base, planned: base,
        transmitted: base, hid: true, commitBefore: 10, commitAfter: 11,
        firmware: proof,
        render: try renderProof(owner: 1, layer: 1, rgb: [48, 48, 48], semantic: 1)
    )).code == .firmwareRenderer)
    #expect(DiagnosticVerdictEngine.evaluate(slot: 4, evidence: evidence(
        intended: base, source: base, normalized: base, planned: base,
        transmitted: base, hid: true, commitBefore: 10, commitAfter: 11,
        firmware: proof, render: try renderProof(owner: 0, layer: 0, rgb: [0, 0, 0], effect: 4),
        observed: .flashingPurple
    )).code == .factoryRGB)
    #expect(DiagnosticVerdictEngine.evaluate(slot: 4, evidence: evidence(
        intended: base, source: base, normalized: base, planned: base,
        transmitted: base, hid: true, commitBefore: 10, commitAfter: 11,
        firmware: proof, render: goodRender, observed: .flashingPurple
    )).code == .outputAfterRenderer)
}

@Test("real trace evidence replays snapshot and event overlays before attribution")
func diagnosticPipelineTraceReplay() throws {
    let expected = try AgentDiagnosticState(
        states: Array(repeating: .off, count: 10), activeKeyCount: 6,
        features: [.slotLights, .statusBar, .taskSwitching], selectedKey: nil,
        events: [.complete] + Array(repeating: nil, count: 9),
        synced: true, wireCapability: .full8Bit
    )
    let firmware = try stateProof(expected, commit: 11)
    let render = try renderProof(owner: 1, layer: 1, rgb: [48, 48, 48])

    let complete = pipelineTrace(expected: expected, includeEvent: true, sendSucceeded: true)
    let completeEvidence = DiagnosticPipelineEvidenceBuilder.build(
        trace: complete, captureId: 77, normalized: expected,
        firmware: firmware, render: render,
        countersBefore: nil, countersAfter: nil, observed: nil
    )
    #expect(DiagnosticVerdictEngine.evaluate(
        slot: 4, evidence: completeEvidence
    ).code == .consistent)

    let missingEvent = pipelineTrace(expected: expected, includeEvent: false, sendSucceeded: true)
    let missingEvidence = DiagnosticPipelineEvidenceBuilder.build(
        trace: missingEvent, captureId: 77, normalized: expected,
        firmware: firmware, render: render,
        countersBefore: nil, countersAfter: nil, observed: nil
    )
    #expect(DiagnosticVerdictEngine.evaluate(
        slot: 4, evidence: missingEvidence
    ).code == .encoder)

    let failedSend = pipelineTrace(expected: expected, includeEvent: true, sendSucceeded: false)
    let failedEvidence = DiagnosticPipelineEvidenceBuilder.build(
        trace: failedSend, captureId: 77, normalized: expected,
        firmware: firmware, render: render,
        countersBefore: nil, countersAfter: nil, observed: nil
    )
    #expect(DiagnosticVerdictEngine.evaluate(
        slot: 4, evidence: failedEvidence
    ).code == .hidTransport)
}

@Test("closed engineering injections reach their intended first mismatch")
func diagnosticEngineeringFaultInjections() throws {
    let baseline = try testDiagnosticState()
    let expectations: [(DiagnosticFaultInjection, DiagnosticVerdictCode)] = [
        (.nativeShimEmptySlot, .stateSource),
        (.appNormalize, .appNormalize),
        (.droppedDelta, .appDeliveryPolicy),
        (.hidWriteFailure, .hidTransport),
    ]
    for (fault, expectedCode) in expectations {
        let injected = try #require(DiagnosticInjectedPipelineEvidence.make(
            fault: fault, slot: 4, baseline: baseline
        ))
        let evidence = DiagnosticPipelineEvidence(
            intendedState: injected.intended,
            sourceState: injected.source,
            normalizedState: injected.normalized,
            plannedState: injected.planned,
            transmittedState: injected.transmitted,
            hidWriteSucceeded: injected.hidWriteSucceeded,
            commitSequenceBefore: nil,
            commitSequenceAfter: nil,
            countersBefore: nil,
            countersAfter: nil,
            firmware: nil,
            render: nil,
            observed: nil
        )
        #expect(DiagnosticVerdictEngine.evaluate(slot: 4, evidence: evidence).code == expectedCode)
    }
    #expect(DiagnosticInjectedPipelineEvidence.make(
        fault: .none, slot: 4, baseline: baseline
    ) == nil)
    #expect(DiagnosticInjectedPipelineEvidence.make(
        fault: .safePhase, slot: 4, baseline: baseline
    ) == nil)
}

private func testDiagnosticState() throws -> AgentDiagnosticState {
    try AgentDiagnosticState(
        states: Array(repeating: .off, count: 10), activeKeyCount: 6,
        features: [.slotLights, .statusBar, .taskSwitching], selectedKey: nil,
        synced: true, wireCapability: .safe5Bit
    )
}

private func diagnosticState(slot: Int, state: AgentDiagnosticSlotState) throws -> AgentDiagnosticState {
    var states = Array(repeating: AgentDiagnosticSlotState.off, count: 10)
    states[slot] = state
    return try AgentDiagnosticState(
        states: states, activeKeyCount: 6,
        features: [.slotLights, .statusBar, .taskSwitching], selectedKey: nil,
        synced: true, wireCapability: .safe5Bit
    )
}

private func pipelineTrace(
    expected: AgentDiagnosticState,
    includeEvent: Bool,
    sendSucceeded: Bool
) -> DiagnosticTrace {
    var trace = DiagnosticTrace(appSessionId: "PIPELINE", capacity: 40, retentionMs: 100_000)
    _ = trace.beginCapture(id: 77, nowMs: 1_000)
    func append(_ event: DiagnosticEvent, at time: UInt64) {
        trace.append(event, nowMs: time)
    }
    append(DiagnosticEvent(
        appSessionId: "ignored", wallClock: .init(timeIntervalSince1970: 0),
        monotonicMs: 1_001, stage: .source, kind: .sourceSnapshot,
        sourceStates: [.complete, .unassigned, .unassigned, .unassigned, .unassigned, .unassigned]
    ), at: 1_001)
    append(DiagnosticEvent(
        appSessionId: "ignored", txSequence: 1,
        wallClock: .init(timeIntervalSince1970: 0), monotonicMs: 1_002,
        stage: .plan, kind: .recoverySnapshot, expectedDigest: expected.stateDigestHex,
        states: expected.states, eventTypes: expected.events,
        activeKeyCount: expected.activeKeyCount, features: expected.features.rawValue,
        selectedKey: expected.selectedKey, wireCapability: expected.wireCapability
    ), at: 1_002)

    var encoder = AgentWireEncoder(capability: .full8Bit)
    let metadata = encoder.encodeMetadata(try! AgentWireMetadata(
        activeKeyCount: 6, slotLights: true, statusBar: true,
        taskSwitching: true, selectedKey: nil
    ), capsLockOn: false).map(AgentWireEncoder.logicalFromFullWireByte)
    let snapshot = try! encoder.encodeSnapshot(
        Array(repeating: .off, count: 10), capsLockOn: false
    ).map(AgentWireEncoder.logicalFromFullWireByte)
    let event = try! encoder.encodeEvent(
        keyIndex: 0, event: .complete, capsLockOn: false
    ).map(AgentWireEncoder.logicalFromFullWireByte)
    let packets: [(UInt32, DiagnosticKind, [UInt8])] = [
        (2, .metadata, metadata), (3, .recoverySnapshot, snapshot),
    ] + (includeEvent ? [(4, .event, event)] : [])
    for (offset, packet) in packets.enumerated() {
        let time = UInt64(1_003 + offset * 2)
        append(DiagnosticEvent(
            appSessionId: "ignored", txSequence: packet.0,
            wallClock: .init(timeIntervalSince1970: 0), monotonicMs: time,
            stage: .encode, kind: packet.1, logicalCodes: packet.2,
            wireCapability: .full8Bit
        ), at: time)
        append(DiagnosticEvent(
            appSessionId: "ignored", txSequence: packet.0,
            wallClock: .init(timeIntervalSince1970: 0), monotonicMs: time + 1,
            stage: .send, kind: packet.1, succeeded: sendSucceeded,
            wireCapability: .full8Bit
        ), at: time + 1)
    }
    return trace
}

private func stateProof(_ state: AgentDiagnosticState, commit: UInt32) throws -> AgentDiagnosticStateProof {
    try AgentDiagnosticStateProof(frame: AgentDiagnosticFrame(
        type: .stateProof, nonce: 7,
        payload: state.canonicalBytes + littleEndian(commit) + Array(repeating: 0, count: 10)
    ))
}

private func evidence(
    intended: AgentDiagnosticState? = nil,
    source: AgentDiagnosticState? = nil,
    normalized: AgentDiagnosticState? = nil,
    planned: AgentDiagnosticState? = nil,
    transmitted: AgentDiagnosticState? = nil,
    hid: Bool? = nil,
    commitBefore: UInt32? = nil,
    commitAfter: UInt32? = nil,
    countersBefore: AgentDiagnosticCounters? = nil,
    countersAfter: AgentDiagnosticCounters? = nil,
    firmware: AgentDiagnosticStateProof? = nil,
    render: AgentDiagnosticRenderProof? = nil,
    observed: DiagnosticObservedColor? = nil
) -> DiagnosticPipelineEvidence {
    .init(
        intendedState: intended, sourceState: source, normalizedState: normalized,
        plannedState: planned, transmittedState: transmitted, hidWriteSucceeded: hid,
        commitSequenceBefore: commitBefore, commitSequenceAfter: commitAfter,
        countersBefore: countersBefore, countersAfter: countersAfter,
        firmware: firmware, render: render, observed: observed
    )
}

private func counters(rejected: UInt32, snapshotCRCRejects: UInt32) throws -> AgentDiagnosticCounters {
    var reasons = Array(repeating: UInt32(0), count: 10)
    reasons[4] = snapshotCRCRejects
    return try AgentDiagnosticCounters(pages: [
        0: counterPage(0, [0, 0, rejected, 10, 0, 0, 0]),
        1: counterPage(1, Array(repeating: 0, count: 7)),
        2: counterPage(2, Array(reasons[0..<7])),
        3: counterPage(3, Array(reasons[7..<10]) + [0, 0xFFFF_FFFF, 0, 1]),
    ])
}

private func counterPage(_ page: UInt8, _ values: [UInt32]) throws -> AgentDiagnosticCounterPage {
    let payload = [page] + values.flatMap(littleEndian)
    return try AgentDiagnosticCounterPage(frame: AgentDiagnosticFrame(
        type: .counters, nonce: 9, payload: payload
    ))
}

private func littleEndian(_ value: UInt32) -> [UInt8] {
    [UInt8(truncatingIfNeeded: value), UInt8(truncatingIfNeeded: value >> 8),
     UInt8(truncatingIfNeeded: value >> 16), UInt8(truncatingIfNeeded: value >> 24)]
}

private func renderProof(
    owner: UInt8,
    layer: UInt8,
    rgb: [UInt8],
    effect: UInt8 = 0,
    semantic: UInt8 = 0
) throws -> AgentDiagnosticRenderProof {
    try AgentDiagnosticRenderProof(frame: AgentDiagnosticFrame(
        type: .renderProof, nonce: 7,
        payload: [
            4, owner, layer, semantic, 0, 0, 0, effect,
            rgb[0], rgb[1], rgb[2], 255,
            rgb[0], rgb[1], rgb[2],
            1, 0, 0, 0, 1, 0, 0, 0,
        ]
    ))
}
