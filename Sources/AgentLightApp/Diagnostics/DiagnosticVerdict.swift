import AgentLightCore
import AgentLightHID
import Foundation

enum DiagnosticVerdictCode: String, Codable, Equatable, Sendable {
    case stateSource
    case appNormalize
    case appDeliveryPolicy
    case encoder
    case hidTransport
    case firmwareIngress
    case firmwareParser
    case firmwareStateLifecycle
    case consistent
    case transportOrParser
    case firmwareRenderer
    case factoryRGB
    case outputAfterRenderer
    case insufficientEvidence
}

enum DiagnosticConfidence: String, Codable, Equatable, Sendable {
    case high
    case medium
    case low
}

struct DiagnosticVerdict: Codable, Equatable, Sendable {
    let code: DiagnosticVerdictCode
    let confidence: DiagnosticConfidence
    let firstMismatch: String?
    let missingEvidence: [String]
    let recommendedNextStep: String

    init(
        code: DiagnosticVerdictCode,
        confidence: DiagnosticConfidence,
        firstMismatch: String?,
        missingEvidence: [String]
    ) {
        self.code = code
        self.confidence = confidence
        self.firstMismatch = firstMismatch
        self.missingEvidence = missingEvidence
        recommendedNextStep = switch code {
        case .stateSource: "Inspect the Native Shim or upstream Agent state source."
        case .appNormalize: "Inspect App state normalization, range, selected-slot, and event mapping."
        case .appDeliveryPolicy: "Inspect App coalescing, recovery, and transmission planning."
        case .encoder: "Inspect AgentWireEncoder output against the planned logical codes."
        case .hidTransport: "Inspect macOS HID permission, connection, and device-session recovery."
        case .firmwareIngress: "Inspect nRF forwarding, BLE polling windows, and raw-byte delivery."
        case .firmwareParser: "Inspect capability, phase, ordering, CRC, and parser timeout counters."
        case .firmwareStateLifecycle: "Inspect firmware event expiry and state lifecycle housekeeping."
        case .consistent: "No mismatch was evidenced; capture the visibly abnormal slot if the issue recurs."
        case .transportOrParser: "Inspect the first differing canonical field and firmware parser reject counters."
        case .firmwareRenderer: "Inspect firmware ownership, event overlay, and render decision logic."
        case .factoryRGB: "Inspect VIA or factory RGB settings and the Agent ownership boundary."
        case .outputAfterRenderer: "Inspect framebuffer/PWM flush and any RGB writer after Agent rendering."
        case .insufficientEvidence: "Repeat a same-capture slot proof and record the visible output."
        }
    }
}

struct DiagnosticPipelineEvidence: Sendable {
    let intendedState: AgentDiagnosticState?
    let sourceState: AgentDiagnosticState?
    let normalizedState: AgentDiagnosticState?
    let plannedState: AgentDiagnosticState?
    let transmittedState: AgentDiagnosticState?
    let hidWriteSucceeded: Bool?
    let commitSequenceBefore: UInt32?
    let commitSequenceAfter: UInt32?
    let countersBefore: AgentDiagnosticCounters?
    let countersAfter: AgentDiagnosticCounters?
    let firmware: AgentDiagnosticStateProof?
    let render: AgentDiagnosticRenderProof?
    let observed: DiagnosticObservedColor?
}

enum DiagnosticObservedColor: Equatable, Sendable {
    case rgb(AgentDiagnosticRGB)
    case flashingPurple
    case factoryEffect
}

enum DiagnosticVerdictEngine {
    static func evaluate(slot: Int, evidence: DiagnosticPipelineEvidence) -> DiagnosticVerdict {
        if let intended = evidence.intendedState, let source = evidence.sourceState,
           intended != source {
            return .init(code: .stateSource, confidence: .high,
                         firstMismatch: "sourceState", missingEvidence: [])
        }
        if let source = evidence.sourceState, let normalized = evidence.normalizedState,
           source != normalized {
            return .init(code: .appNormalize, confidence: .high,
                         firstMismatch: "normalizedState", missingEvidence: [])
        }
        if let normalized = evidence.normalizedState, let planned = evidence.plannedState,
           normalized != planned {
            return .init(code: .appDeliveryPolicy, confidence: .high,
                         firstMismatch: "plannedState", missingEvidence: [])
        }
        if let planned = evidence.plannedState, let transmitted = evidence.transmittedState,
           planned != transmitted {
            return .init(code: .encoder, confidence: .high,
                         firstMismatch: "transmittedState", missingEvidence: [])
        }
        if evidence.hidWriteSucceeded == false {
            return .init(code: .hidTransport, confidence: .high,
                         firstMismatch: "hidWrite", missingEvidence: [])
        }
        if evidence.hidWriteSucceeded == true,
           let countersBefore = evidence.countersBefore,
           let countersAfter = evidence.countersAfter,
           countersAfter.rejectedPackets > countersBefore.rejectedPackets {
            return .init(code: .firmwareParser, confidence: .high,
                         firstMismatch: firstIncreasedRejectReason(
                            before: countersBefore, after: countersAfter
                         ), missingEvidence: [])
        }
        if let expected = evidence.normalizedState,
           let firmware = evidence.firmware,
           expected.events.indices.contains(slot),
           expected.events[slot] == nil,
           firmware.state.events.indices.contains(slot),
           firmware.state.events[slot] != nil,
           firmware.eventRemainingMs[slot] == 0 {
            return .init(
                code: .firmwareStateLifecycle,
                confidence: .high,
                firstMismatch: "expiredEventRetained",
                missingEvidence: []
            )
        }
        if evidence.hidWriteSucceeded == true,
           let before = evidence.commitSequenceBefore,
           let after = evidence.commitSequenceAfter,
           before == after {
            return .init(code: .firmwareIngress, confidence: .medium,
                         firstMismatch: "commitSequence", missingEvidence: [])
        }
        // A downstream digest/proof match cannot prove that the App started
        // from the correct source snapshot. High-confidence conclusions are
        // capture-scoped end to end, so never substitute an older prelude
        // source or silently omit S0.
        guard evidence.sourceState != nil else {
            return .init(
                code: .insufficientEvidence,
                confidence: .low,
                firstMismatch: nil,
                missingEvidence: ["sourceState"]
            )
        }
        return evaluate(
            slot: slot,
            expected: evidence.normalizedState,
            firmware: evidence.firmware,
            render: evidence.render,
            observed: evidence.observed
        )
    }

    static func evaluate(
        slot: Int,
        expected: AgentDiagnosticState?,
        firmware: AgentDiagnosticStateProof?,
        render: AgentDiagnosticRenderProof?,
        observed: DiagnosticObservedColor?
    ) -> DiagnosticVerdict {
        var missing: [String] = []
        if expected == nil { missing.append("expectedState") }
        if firmware == nil { missing.append("firmwareStateProof") }
        if render == nil { missing.append("renderProof") }
        guard (0..<AgentDiagnosticState.keyCount).contains(slot),
              let expected, let firmware else {
            return .init(
                code: .insufficientEvidence,
                confidence: .low,
                firstMismatch: nil,
                missingEvidence: missing.isEmpty ? ["validSlot"] : missing
            )
        }
        guard expected.stateDigest == firmware.state.stateDigest else {
            return .init(
                code: .transportOrParser,
                confidence: .high,
                firstMismatch: firstStateMismatch(expected, firmware.state),
                missingEvidence: []
            )
        }
        guard let render else {
            return .init(
                code: .insufficientEvidence,
                confidence: .low,
                firstMismatch: nil,
                missingEvidence: missing
            )
        }
        guard firmware.nonce == render.nonce else {
            return .init(
                code: .insufficientEvidence,
                confidence: .low,
                firstMismatch: "captureNonce",
                missingEvidence: ["matchingCaptureNonce"]
            )
        }
        guard render.slot == slot else {
            return .init(
                code: .insufficientEvidence,
                confidence: .low,
                firstMismatch: "captureNonceOrSlot",
                missingEvidence: ["matchingRenderProof"]
            )
        }
        if render.owner == .factory {
            let factoryOwnershipExpected = !firmware.state.synced ||
                !firmware.state.features.contains(.slotLights) ||
                slot >= firmware.state.activeKeyCount
            if factoryOwnershipExpected {
                if let observed, !factoryObservationMatches(observed) {
                    return .init(
                        code: .factoryRGB,
                        confidence: .high,
                        firstMismatch: "visibleOutput",
                        missingEvidence: []
                    )
                }
                return .init(
                    code: .consistent,
                    confidence: observed == nil ? .medium : .high,
                    firstMismatch: nil,
                    missingEvidence: observed == nil ? ["observedOutput"] : []
                )
            }
            return .init(
                code: .factoryRGB,
                confidence: .high,
                firstMismatch: "owner",
                missingEvidence: observed == nil ? ["observedOutput"] : []
            )
        }
        let firmwareEvent = firmware.state.events[slot]
        if render.semanticState != firmware.state.states[slot] ||
            render.eventActive != (firmwareEvent != nil) ||
            (render.eventActive && render.eventType != firmwareEvent) {
            return .init(
                code: .firmwareRenderer,
                confidence: .high,
                firstMismatch: "renderDecision",
                missingEvidence: []
            )
        }
        if let observed, !observation(observed, matches: render.rgbAfterScale) {
            return .init(
                code: .outputAfterRenderer,
                confidence: .high,
                firstMismatch: "visibleOutput",
                missingEvidence: []
            )
        }
        return .init(
            code: .consistent,
            confidence: observed == nil ? .medium : .high,
            firstMismatch: nil,
            missingEvidence: observed == nil ? ["observedOutput"] : []
        )
    }

    private static func firstStateMismatch(
        _ expected: AgentDiagnosticState,
        _ actual: AgentDiagnosticState
    ) -> String {
        if expected.states != actual.states { return "states" }
        if expected.activeKeyCount != actual.activeKeyCount { return "activeKeyCount" }
        if expected.features != actual.features { return "features" }
        if expected.selectedKey != actual.selectedKey { return "selectedKey" }
        if expected.events != actual.events { return "events" }
        if expected.synced != actual.synced { return "synced" }
        if expected.wireCapability != actual.wireCapability { return "wireCapability" }
        return "stateDigest"
    }

    private static func firstIncreasedRejectReason(
        before: AgentDiagnosticCounters,
        after: AgentDiagnosticCounters
    ) -> String {
        let names = [
            "unknownLogical", "metadataRange", "metadataOrder", "snapshotOrder",
            "snapshotCRC", "snapshotTimeout", "safePhaseSync", "duplicate",
            "expiredState", "diagnosticRequest",
        ]
        let count = min(names.count, min(
            before.rejectedPacketsByReason.count,
            after.rejectedPacketsByReason.count
        ))
        for index in 0..<count
        where after.rejectedPacketsByReason[index] > before.rejectedPacketsByReason[index] {
            return "parserReject.\(names[index])"
        }
        return "parserReject"
    }

    private static func observation(
        _ observed: DiagnosticObservedColor,
        matches rendered: AgentDiagnosticRGB
    ) -> Bool {
        switch observed {
        case .rgb(let value): value == rendered
        case .flashingPurple:
            UInt16(rendered.red) > UInt16(rendered.green) * 2 &&
                UInt16(rendered.blue) > UInt16(rendered.green) * 2
        case .factoryEffect: false
        }
    }

    private static func factoryObservationMatches(_ observed: DiagnosticObservedColor) -> Bool {
        if case .factoryEffect = observed { return true }
        return false
    }
}
