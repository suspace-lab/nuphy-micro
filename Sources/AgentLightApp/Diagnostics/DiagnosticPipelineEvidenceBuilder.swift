import AgentLightCore
import AgentLightHID
import Foundation

/// Reconstructs the privacy-safe semantic state at each observable App stage.
/// Raw HID bytes are never interpreted as user input; only the reserved Agent
/// wire logical codes already recorded by the transport are replayed here.
enum DiagnosticPipelineEvidenceBuilder {
    static func build(
        trace: DiagnosticTrace,
        captureId: UInt32?,
        injected: DiagnosticInjectedPipelineEvidence? = nil,
        normalized: AgentDiagnosticState?,
        firmware: AgentDiagnosticStateProof?,
        render: AgentDiagnosticRenderProof?,
        countersBefore: AgentDiagnosticCounters?,
        countersAfter: AgentDiagnosticCounters?,
        observed: DiagnosticObservedColor?
    ) -> DiagnosticPipelineEvidence {
        let events = trace.supportEvents(captureId: captureId).filter {
            captureId == nil || $0.captureId == captureId
        }
        let source = injected?.source ?? normalized.flatMap { sourceState(in: events, metadata: $0) }
        let planned = injected?.planned ?? events.last(where: {
            $0.stage == .plan && semanticKinds.contains($0.kind)
        }).flatMap(state(from:))
        let transmitted = injected?.transmitted
            ?? normalized.flatMap { replayTransmittedState(events, metadata: $0) }
        let sends = events.filter {
            $0.stage == .send && (semanticKinds.contains($0.kind) || $0.kind == .failure)
        }
        let hidWriteSucceeded: Bool? = injected?.hidWriteSucceeded
            ?? (sends.isEmpty ? nil : sends.allSatisfy { $0.succeeded == true })

        return DiagnosticPipelineEvidence(
            intendedState: injected?.intended,
            sourceState: source,
            normalizedState: injected?.normalized ?? normalized,
            plannedState: planned,
            transmittedState: transmitted,
            hidWriteSucceeded: hidWriteSucceeded,
            // BEGIN/capture requests do not commit Agent state. Counter
            // sequences are therefore used for parser deltas only; treating an
            // unchanged sequence as ingress loss would be a false diagnosis.
            commitSequenceBefore: nil,
            commitSequenceAfter: nil,
            countersBefore: countersBefore,
            countersAfter: countersAfter,
            firmware: firmware,
            render: render,
            observed: observed
        )
    }

    private static let semanticKinds: Set<DiagnosticKind> = [
        .metadata, .delta, .event, .snapshot, .recoverySnapshot, .release,
    ]

    private static func sourceState(
        in events: [DiagnosticEvent],
        metadata: AgentDiagnosticState
    ) -> AgentDiagnosticState? {
        guard let source = events.last(where: {
            $0.stage == .source && $0.kind == .sourceSnapshot
        }), let slots = source.sourceStates else { return nil }
        let padded = Array(slots.prefix(AgentDiagnosticState.keyCount)) + Array(
            repeating: .unassigned,
            count: max(0, AgentDiagnosticState.keyCount - slots.count)
        )
        let states: [AgentDiagnosticSlotState] = padded.map {
            switch $0 {
            case .thinking: .working
            case .requiresInput: .waiting
            case .error: .attention
            default: .off
            }
        }
        let eventTypes: [AgentDiagnosticEventType?] = padded.map {
            switch $0 {
            case .complete: .complete
            case .error: .error
            default: nil
            }
        }
        return try? AgentDiagnosticState(
            states: states,
            activeKeyCount: metadata.activeKeyCount,
            features: metadata.features,
            selectedKey: source.selectedKey,
            events: eventTypes,
            synced: true,
            wireCapability: metadata.wireCapability
        )
    }

    private static func state(from event: DiagnosticEvent) -> AgentDiagnosticState? {
        guard var states = event.states,
              let activeKeyCount = event.activeKeyCount,
              let features = event.features,
              let capability = event.wireCapability else { return nil }
        states += Array(repeating: .off, count: max(0, AgentDiagnosticState.keyCount - states.count))
        var eventTypes = event.eventTypes ?? []
        eventTypes += Array(
            repeating: nil,
            count: max(0, AgentDiagnosticState.keyCount - eventTypes.count)
        )
        return try? AgentDiagnosticState(
            states: Array(states.prefix(AgentDiagnosticState.keyCount)),
            activeKeyCount: activeKeyCount,
            features: AgentDiagnosticFeatureFlags(rawValue: features),
            selectedKey: event.selectedKey,
            events: Array(eventTypes.prefix(AgentDiagnosticState.keyCount)),
            synced: true,
            wireCapability: capability
        )
    }

    private static func replayTransmittedState(
        _ events: [DiagnosticEvent],
        metadata expected: AgentDiagnosticState
    ) -> AgentDiagnosticState? {
        var states = Array(repeating: AgentDiagnosticSlotState.off, count: AgentDiagnosticState.keyCount)
        var eventTypes = Array<AgentDiagnosticEventType?>(
            repeating: nil, count: AgentDiagnosticState.keyCount
        )
        var activeKeyCount = 0
        var features = AgentDiagnosticFeatureFlags()
        var selectedKey: Int?
        var capability = expected.wireCapability
        var synced = false
        var observedSnapshot = false

        for event in events where event.stage == .encode && semanticKinds.contains(event.kind) {
            guard let logical = event.logicalCodes else { continue }
            if let wireCapability = event.wireCapability { capability = wireCapability }
            switch event.kind {
            case .metadata:
                guard let start = logical.firstIndex(of: 85), start + 3 < logical.count,
                      logical[start + 2] == 86 else { continue }
                let first = logical[start + 1]
                let second = logical[start + 3]
                activeKeyCount = Int(first & 0x0F) + 1
                features = []
                if first & 0x10 != 0 { features.insert(.slotLights) }
                if second & 0x10 != 0 { features.insert(.statusBar) }
                if second & 0x20 != 0 { features.insert(.taskSwitching) }
                let selected = Int(second & 0x0F)
                selectedKey = selected == 15 ? nil : selected
            case .snapshot, .recoverySnapshot:
                guard let start = logical.firstIndex(where: { $0 & 0x70 == 0x60 }),
                      start + 4 < logical.count else { continue }
                let fragments = Array(logical[(start + 1)...(start + 4)])
                guard fragments.enumerated().allSatisfy({ index, value in
                    value >> 5 == UInt8(index)
                }) else { continue }
                var packed: UInt32 = 0
                for (index, fragment) in fragments.enumerated() {
                    packed |= UInt32(fragment & 0x1F) << UInt32(index * 5)
                }
                guard AgentWireEncoder.snapshotCRC4(packed) == logical[start] & 0x0F else { continue }
                for index in states.indices {
                    states[index] = AgentDiagnosticSlotState(
                        rawValue: UInt8((packed >> UInt32(index * 2)) & 3)
                    ) ?? .off
                }
                eventTypes = Array(repeating: nil, count: AgentDiagnosticState.keyCount)
                synced = true
                observedSnapshot = true
            case .delta:
                guard let code = logical.last(where: { $0 < 40 }) else { continue }
                let slot = Int(code / 4)
                guard states.indices.contains(slot) else { continue }
                states[slot] = AgentDiagnosticSlotState(rawValue: code & 3) ?? .off
            case .event:
                guard let code = logical.last(where: { (40..<80).contains($0) }) else { continue }
                let value = code - 40
                let slot = Int(value / 4)
                guard eventTypes.indices.contains(slot) else { continue }
                eventTypes[slot] = AgentDiagnosticEventType(rawValue: value & 3)
            case .release:
                synced = false
                activeKeyCount = 0
                selectedKey = nil
                eventTypes = Array(repeating: nil, count: AgentDiagnosticState.keyCount)
            default:
                break
            }
        }
        guard observedSnapshot else { return nil }
        return try? AgentDiagnosticState(
            states: states,
            activeKeyCount: activeKeyCount,
            features: features,
            selectedKey: selectedKey,
            events: eventTypes,
            synced: synced,
            wireCapability: capability
        )
    }
}
