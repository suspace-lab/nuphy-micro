import AgentLightCore
import Foundation

/// Closed, engineering-only fault catalogue. It deliberately carries semantic
/// state rather than arbitrary HID bytes so a support package can disclose
/// exactly what was injected without crossing the diagnostics privacy boundary.
enum DiagnosticFaultInjection: String, Codable, CaseIterable, Sendable {
    case none
    case nativeShimEmptySlot
    case appNormalize
    case droppedDelta
    case hidWriteFailure
    case safePhase
    case firmwareRetainsExpiredEvent
    case rendererWrongColor
}

struct DiagnosticInjectedPipelineEvidence: Codable, Equatable, Sendable {
    let intended: AgentDiagnosticState?
    let source: AgentDiagnosticState
    let normalized: AgentDiagnosticState
    let planned: AgentDiagnosticState
    let transmitted: AgentDiagnosticState
    let hidWriteSucceeded: Bool

    static func make(
        fault: DiagnosticFaultInjection,
        slot: Int,
        baseline: AgentDiagnosticState
    ) -> DiagnosticInjectedPipelineEvidence? {
        guard fault != .none,
              (0..<AgentDiagnosticState.keyCount).contains(slot),
              let changed = changingSlot(slot, in: baseline) else { return nil }

        switch fault {
        case .none:
            return nil
        case .nativeShimEmptySlot:
            return .init(
                intended: baseline,
                source: changed,
                normalized: changed,
                planned: changed,
                transmitted: changed,
                hidWriteSucceeded: true
            )
        case .appNormalize:
            return .init(
                intended: nil,
                source: baseline,
                normalized: changed,
                planned: changed,
                transmitted: changed,
                hidWriteSucceeded: true
            )
        case .droppedDelta:
            return .init(
                intended: nil,
                source: changed,
                normalized: changed,
                planned: baseline,
                transmitted: baseline,
                hidWriteSucceeded: true
            )
        case .hidWriteFailure:
            return .init(
                intended: nil,
                source: baseline,
                normalized: baseline,
                planned: baseline,
                transmitted: baseline,
                hidWriteSucceeded: false
            )
        case .safePhase, .firmwareRetainsExpiredEvent, .rendererWrongColor:
            return nil
        }
    }

    private static func changingSlot(
        _ slot: Int,
        in baseline: AgentDiagnosticState
    ) -> AgentDiagnosticState? {
        var states = baseline.states
        states[slot] = states[slot] == .off ? .working : .off
        return try? AgentDiagnosticState(
            states: states,
            activeKeyCount: baseline.activeKeyCount,
            features: baseline.features,
            selectedKey: baseline.selectedKey,
            events: baseline.events,
            synced: baseline.synced,
            wireCapability: baseline.wireCapability
        )
    }
}
