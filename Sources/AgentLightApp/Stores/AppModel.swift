import AgentLightCore
import AgentLightHID
import AppKit
import Foundation
import Observation
import OSLog

private let hidLogger = Logger(subsystem: "com.qiaosu.NuphyMicro", category: "HID")

enum EnhancedKeyboardDisableReason {
    case user
    case appShutdown

    var persistsDisabledPreference: Bool { self == .user }
}

private enum EnhancedDeliveryTransport: Sendable {
    case usb
    case bluetooth
}

private struct BluetoothEnhancedConfiguration: Equatable, Sendable {
    let brightnessLevel: UInt8
}

private struct PendingBluetoothEnhancedUpdate: Sendable {
    var physicalSnapshot: PhysicalAgentKeySnapshot? = nil
    let revision: UInt64
    let snapshot: CodexMicroSnapshot
    let features: LightingFeatureFlags
    let brightnessLevel: UInt8
    let configuration: BluetoothEnhancedConfiguration
    let activeKeyCount: Int
}

private struct BluetoothV2CommitProof: Sendable {
    let kind: UInt8
    let digest: UInt16
    let minimumCommitSequence: UInt32?
    let snapshot: CodexMicroSnapshot?
}

private enum AgentWireV2CommitKind {
    static let snapshot: UInt8 = 6
    static let configuration: UInt8 = 8
}

private enum DiagnosticCounterCapturePhase {
    case before
    case after
}

private enum DiagnosticCaptureError: LocalizedError {
    case bluetoothBarrierTimedOut

    var errorDescription: String? {
        switch self {
        case .bluetoothBarrierTimedOut:
            "Bluetooth diagnostic session barrier was not acknowledged"
        }
    }
}

struct DiagnosticHelloBarrier {
    static func isSatisfied(
        expectedNonce: UInt8,
        after baselineEpoch: UInt64,
        currentEpoch: UInt64,
        lastNonce: UInt8?
    ) -> Bool {
        currentEpoch > baselineEpoch && lastNonce == expectedNonce
    }
}

/// Commit sequence numbers are uint32 values on the firmware. A receipt is
/// valid for a staged write only when it is strictly newer than the sequence
/// observed before that write, using the usual half-range wrap rule. Equality
/// and older values are stale (including a receipt replayed from a prior
/// session); a nil baseline is retained for the first receipt after HELLO.
func agentWireCommitSequenceIsNewer(
    _ candidate: UInt32,
    than baseline: UInt32?
) -> Bool {
    guard let baseline else { return candidate != 0 }
    let distance = candidate &- baseline
    return distance != 0 && distance < 0x8000_0000
}

struct DiagnosticCaptureGate {
    static func canBegin(
        supported: Bool,
        hasActiveCapture: Bool,
        counterCaptureInProgress: Bool,
        transportReady: Bool
    ) -> Bool {
        supported && !hasActiveCapture && !counterCaptureInProgress && transportReady
    }
}

func agentWireNeedsAuthoritativeClear(
    previous: [AgentWireState],
    current: [AgentWireState]
) -> Bool {
    zip(previous, current).contains { old, new in
        old != .off && new == .off
    }
}

/// Legacy Agent Wire represents Complete/Error as events layered over its
/// four-state base. A terminal task can therefore change while the projected
/// base remains off (for example Complete -> Idle, or when a completed task
/// moves to another slot). In those cases a delta cannot clear the old event;
/// force an atomic snapshot so firmware drops every old overlay before
/// replaying the terminal states at their new slots.
func agentWireNeedsAuthoritativeSnapshot(
    previous: CodexMicroSnapshot,
    current: CodexMicroSnapshot
) -> Bool {
    let previousStates = previous.slots.map { state -> AgentWireState in
        switch state {
        case .thinking: .working
        case .requiresInput: .waiting
        case .error: .attention
        default: .off
        }
    }
    let currentStates = current.slots.map { state -> AgentWireState in
        switch state {
        case .thinking: .working
        case .requiresInput: .waiting
        case .error: .attention
        default: .off
        }
    }
    if agentWireNeedsAuthoritativeClear(previous: previousStates, current: currentStates) {
        return true
    }
    return zip(previous.slots, current.slots).contains { old, new in
        old != new && (old == .complete || old == .error ||
                       new == .complete || new == .error)
    }
}

/// Chooses between a committed v2 snapshot and a one-slot delta. Changing the
/// active prefix is itself a snapshot boundary: the receiver applies config
/// before state, so a slot that just moved outside the prefix cannot be sent
/// as a rejected delta. Selection and all multi-slot changes stay atomic too.
func agentWireV2NeedsSnapshot(
    previous: CodexMicroSnapshot?,
    current: CodexMicroSnapshot,
    previousConfiguration: AgentWireV2Configuration?,
    currentConfiguration: AgentWireV2Configuration,
    snapshotSynced: Bool
) -> Bool {
    guard snapshotSynced, let previous else { return true }
    guard previousConfiguration?.activeKeyCount == currentConfiguration.activeKeyCount else {
        return true
    }
    if previous.selectedSlot != current.selectedSlot { return true }
    let changedSlots = zip(previous.slots, current.slots)
        .filter { $0 != $1 }
        .count
    return changedSlots != 1
}

/// Codex Micro can briefly publish an empty six-slot window while rebuilding
/// its task-to-key mapping. V2 gives `unassigned` the stronger meaning
/// "release this physical slot", so applying that window would visibly drop
/// takeover even though the shim connection is still healthy. Preserve the
/// last assigned snapshot until a non-empty window arrives or the source
/// explicitly disconnects. Partial clears remain authoritative, which keeps
/// task removal and movement semantics intact.
func codexMicroShouldPreserveAssignedSnapshot(
    previous: CodexMicroSnapshot?,
    previousIsReplay: Bool,
    incoming: CodexMicroSnapshot,
    isReplay: Bool
) -> Bool {
    guard !previousIsReplay, !isReplay,
          previous?.slots.contains(where: { $0 != .unassigned }) == true else {
        return false
    }
    return incoming.slots.allSatisfy { $0 == .unassigned }
}

/// A matching snapshot receipt proves more than transport delivery: its CRC16
/// covers the active-key count, features, brightness, selection, synced bit,
/// and all six slots. Do not leave an older configuration proof armed after
/// accepting it, or that stale proof will later force a false recovery.
func agentWireV2CommitReceiptSubsumesConfiguration(_ kind: UInt8) -> Bool {
    kind == AgentWireV2CommitKind.snapshot
}

enum BluetoothV2ProofRecoveryAction: Equatable, Sendable {
    case snapshot
    case wakeAndSnapshot
    case renegotiate
}

/// A missing low-rate input receipt means the device-side commit is unknown,
/// not that the firmware dropped its rendered state. Escalate gradually so a
/// noisy receipt channel cannot repeatedly expose the stock lighting layer.
func bluetoothV2ProofRecoveryAction(failureCount: Int) -> BluetoothV2ProofRecoveryAction {
    switch failureCount {
    case ..<1: .snapshot
    case 1: .wakeAndSnapshot
    default: .renegotiate
    }
}

struct AgentHeartbeatRecoveryPolicy {
    private(set) var successfulHeartbeats = 0
    private(set) var recoveryRequired = false

    mutating func nextSendRequiresRecovery(periodicInterval: Int) -> Bool {
        precondition(periodicInterval > 0)
        successfulHeartbeats += 1
        if recoveryRequired || successfulHeartbeats >= periodicInterval {
            successfulHeartbeats = 0
            recoveryRequired = false
            return true
        }
        return false
    }

    mutating func recordFailure() {
        successfulHeartbeats = 0
        recoveryRequired = true
    }

    /// v2 uses a commit-proof gate for configuration/snapshots and should not
    /// replay a full snapshot on a healthy periodic heartbeat. Recovery is
    /// requested only after an actual transport failure or proof timeout.
    mutating func takeRecoveryIfRequired() -> Bool {
        guard recoveryRequired else { return false }
        recoveryRequired = false
        successfulHeartbeats = 0
        return true
    }
}

struct BluetoothDiagnosticHeartbeatPolicy {
    static func shouldSendV2Heartbeat(
        diagnosticCaptureActive: Bool,
        diagnosticV2SessionPreserved: Bool,
        v2Advertised: Bool,
        v2Armed: Bool,
        hasSnapshot: Bool
    ) -> Bool {
        v2Advertised && v2Armed && hasSnapshot &&
            (!diagnosticCaptureActive || diagnosticV2SessionPreserved)
    }
}

struct BluetoothFirmwareIdentity: Equatable, Sendable {
    let bootId: UInt16
    let buildId: UInt32
    let capability: AgentDiagnosticWireCapability
    let supportsAgentWireV2: Bool
}

enum BluetoothV2HelloAction: Equatable, Sendable {
    case capabilityEvidence
    case hardNegotiate
}

enum BluetoothV2RecoveryPhase: Equatable, Sendable {
    case none
    case softSnapshotPending(epoch: UInt64)
    case softSnapshotSent(epoch: UInt64)
    case hardNegotiating
}

/// Keeps host HID reconstruction separate from firmware protocol ownership.
/// A recovering -> rebuilding -> ready sequence is one epoch and can claim at
/// most one soft replay. Firmware identity evidence is intentionally unrelated
/// to the diagnostics capture barrier.
struct BluetoothV2RecoveryState: Equatable, Sendable {
    private(set) var hostHIDEpoch: UInt64 = 0
    private(set) var phase: BluetoothV2RecoveryPhase = .none
    private(set) var lastFirmwareIdentity: BluetoothFirmwareIdentity?
    private(set) var helloCount: UInt64 = 0
    private(set) var coalescedHelloCount: UInt64 = 0
    private(set) var softReplayCount: UInt64 = 0

    @discardableResult
    mutating func beginSoftRecovery() -> Bool {
        switch phase {
        case .softSnapshotPending, .softSnapshotSent, .hardNegotiating:
            return false
        case .none:
            hostHIDEpoch &+= 1
            phase = .softSnapshotPending(epoch: hostHIDEpoch)
            return true
        }
    }

    mutating func claimSoftReplay() -> Bool {
        guard case .softSnapshotPending(let epoch) = phase else { return false }
        phase = .softSnapshotSent(epoch: epoch)
        softReplayCount &+= 1
        return true
    }

    mutating func receiveHello(
        identity: BluetoothFirmwareIdentity,
        sessionArmed: Bool
    ) -> BluetoothV2HelloAction {
        helloCount &+= 1
        defer { lastFirmwareIdentity = identity }

        if let previous = lastFirmwareIdentity {
            if previous == identity {
                coalescedHelloCount &+= 1
                return .capabilityEvidence
            }
            phase = .hardNegotiating
            return .hardNegotiate
        }

        // The first capability response normally follows the App's initial
        // HELLO. If the session is already armed (or a soft replay is active),
        // it confirms that negotiation rather than starting a second one.
        if sessionArmed || isSoftRecovery {
            return .capabilityEvidence
        }
        phase = .hardNegotiating
        return .hardNegotiate
    }

    mutating func beginHardNegotiation() {
        phase = .hardNegotiating
    }

    mutating func acceptLatestSnapshotReceipt() {
        switch phase {
        case .softSnapshotSent, .hardNegotiating:
            phase = .none
        case .none, .softSnapshotPending:
            break
        }
    }

    var isSoftRecovery: Bool {
        switch phase {
        case .softSnapshotPending, .softSnapshotSent: true
        case .none, .hardNegotiating: false
        }
    }
}

enum BluetoothHandshakeTimeoutAction: Equatable, Sendable {
    case ignore
    case rebuildHIDSession

    static func resolve(
        enhancedEnabled: Bool,
        bluetoothTransportActive: Bool,
        status: EnhancedKeyboardStatus
    ) -> Self {
        guard enhancedEnabled, bluetoothTransportActive, status == .syncing else {
            return .ignore
        }
        return .rebuildHIDSession
    }
}

enum MonitoringSourcePriorityItem: String, CaseIterable, Identifiable, Sendable {
    case codexMicro
    case nativeHooks
    case externalCCAM
    case codeIsland

    var id: Self { self }

    func source(for provider: AgentProviderID) -> AgentObservationSource? {
        switch (self, provider) {
        case (.codexMicro, .codex): .codexMicro
        case (.nativeHooks, .codex), (.nativeHooks, .claudeCode): .nativeHooks
        case (.externalCCAM, .codex): .ccamCodex
        case (.externalCCAM, .claudeCode): .ccamClaudeCode
        case (.codeIsland, .codex), (.codeIsland, .claudeCode): .codeIsland
        default: nil
        }
    }

    func contains(_ observationSource: AgentObservationSource) -> Bool {
        source(for: .codex) == observationSource
            || source(for: .claudeCode) == observationSource
    }
}

enum NativeHookPreference {
    private static let keyPrefix = "nativeHookEnabled."

    static func storedValue(
        for provider: AgentProvider,
        defaults: UserDefaults = .standard
    ) -> Bool? {
        let key = keyPrefix + provider.rawValue
        guard defaults.object(forKey: key) != nil else { return nil }
        return defaults.bool(forKey: key)
    }

    static func setEnabled(
        _ enabled: Bool,
        for provider: AgentProvider,
        defaults: UserDefaults = .standard
    ) {
        defaults.set(enabled, forKey: keyPrefix + provider.rawValue)
    }
}

@MainActor
@Observable
final class AppModel {
    var keyboardModel: String?
    var isConnected = false
    var keyboardError: String?
    var integrationError: String?
    var hidAccessState: NuPhyHIDAccessState = .unknown
    var codexMicroStatus: CodexMicroNativeShimStatus = .stopped
    var codexMicroSnapshot: CodexMicroSnapshot?
    var codexMicroSnapshotIsReplay = false
    var codexMicroReplayAvailable = false
    var codexMicroReplayRecording = false
    var agentTasks: [CanonicalAgentTask] = []
    var physicalAgentKeySnapshot: PhysicalAgentKeySnapshot?
    var agentKeyTaskIDsByKey: [Int: String] = [:]
    var agentKeyOverflowCount = 0
    var agentKeyManagedCount = PhysicalAgentKeySnapshot.keyCount
    /// The UI always models ten physical keys. This value is negotiated per
    /// USB firmware session and remains six for the BLE v2 transport.
    var agentKeySupportedCount = CodexMicroSnapshot.slotCount
    var activeMonitoringSources: [AgentProviderID: AgentObservationSource] = [
        .codex: .codexMicro,
        .claudeCode: .nativeHooks,
    ]
    var monitoringSourcePriority = MonitoringSourcePriorityItem.allCases
    var nativeHookInstallations: [AgentProvider: Bool] = [:]
    var nativeHookOperationProvider: AgentProvider?
    var nativeHookConfigurationMessage: String?
    var codeIslandWebhookURL = "http://127.0.0.1:48321/codeisland/events"
    var enhancedKeyboardStatus: EnhancedKeyboardStatus = .unavailable
    var enhancedKeyboardEnabled = false
    var enhancedSlotLightsEnabled = true
    var enhancedStatusBarEnabled = true
    var enhancedActiveKeyCount = 6
    var enhancedBrightnessPercent = 100
    var agentWireCapability: AgentWireCapability = .full8Bit
    var enhancedBatteryPercent = 100
    var enhancedBatteryIsCharging = false
    var diagnosticSupported = false
    var diagnosticFirmwareBootId: UInt16?
    var diagnosticFirmwareBuildId: UInt32?
    var diagnosticSchema: UInt8?
    var diagnosticWireCapability: AgentDiagnosticWireCapability?
    var diagnosticFirmwareCommitSequence: UInt32?
    var diagnosticFirmwareDigest: String?
    var diagnosticCaptureId: UInt32?
    var diagnosticLastCaptureId: UInt32?
    var diagnosticLatestStateProof: AgentDiagnosticStateProof?
    var diagnosticLatestRenderProof: AgentDiagnosticRenderProof?
    var diagnosticExpectedState: AgentDiagnosticState?
    var diagnosticCapturedExpectedState: AgentDiagnosticState?
    var diagnosticVerdict: DiagnosticVerdict?
    var diagnosticObservedColor: DiagnosticObservedColor?
    var diagnosticExportMessage: String?
    var diagnosticCapturedKeyboardProductName: String?
    var diagnosticCapturedConnection: String?
    var diagnosticCapturedFirmwareBuildId: UInt32?
    var diagnosticCapturedFirmwareBootId: UInt16?
    var diagnosticCapturedSchema: UInt8?
    var diagnosticCapturedWireCapability: AgentDiagnosticWireCapability?
    var diagnosticCapturedSourceStates: [DiagnosticSourceSlotState]?
    var diagnosticCapturedSourceGeneration: UInt32?
    var diagnosticCountersBefore: AgentDiagnosticCounters?
    var diagnosticCountersAfter: AgentDiagnosticCounters?
    var diagnosticEngineeringFaultsEnabled = false
    var diagnosticFaultInjection: DiagnosticFaultInjection = .none
    var diagnosticCounterCaptureInProgress: Bool {
        diagnosticCounterCapturePhase != nil
    }
    var canBeginDiagnosticCapture: Bool {
        if bluetoothV3BootID != nil { return false }
        // Diagnostic schema v1 cannot express v3's sparse managed mask.
        // Do not present its legacy projection as a complete ten-key proof.
        if enhancedDeliveryTransport == .usb,
           usbLightingCapability.protocolVersion == LightingPacketV3.version { return false }
        let transportReady = switch enhancedDeliveryTransport {
        case .usb: enhancedDeviceReady
        case .bluetooth: bluetoothEnhancedAvailable
        case nil: false
        }
        return DiagnosticCaptureGate.canBegin(
            supported: diagnosticSupported,
            hasActiveCapture: diagnosticCaptureId != nil,
            counterCaptureInProgress: diagnosticCounterCaptureInProgress,
            transportReady: transportReady
        )
    }

    private let keyboard = KeyboardController()
    @ObservationIgnored private let codexMicro: CodexMicroNativeShimController
    @ObservationIgnored private let ccamMonitorSource: CcamMonitorSource
    @ObservationIgnored private let codeIslandMonitorSource: CodeIslandMonitorSource
    @ObservationIgnored private let nativeHookMonitor: NativeHookMonitor
    @ObservationIgnored private let codexMicroMonitorDriver: BufferedMonitorSourceDriver
    @ObservationIgnored private let monitorRegistry: MonitorRegistry
    @ObservationIgnored private let agentCommandRouter: AgentCommandRouter
    @ObservationIgnored private let integrationInstaller: IntegrationInstaller
    @ObservationIgnored private let enhancedKeyboard = EnhancedNuPhyHIDTransport()
    @ObservationIgnored private var keyboardConnectionTask: Task<Void, Never>?
    @ObservationIgnored private var keyboardAgentKeyTask: Task<Void, Never>?
    @ObservationIgnored private var keyboardEnhancedAcknowledgmentTask: Task<Void, Never>?
    @ObservationIgnored private var keyboardBatteryTask: Task<Void, Never>?
    @ObservationIgnored private var keyboardAgentWireTransmissionTask: Task<Void, Never>?
    @ObservationIgnored private var keyboardDiagnosticTask: Task<Void, Never>?
    @ObservationIgnored private var keyboardDiagnosticSymbolTask: Task<Void, Never>?
    @ObservationIgnored private var monitorRegistryTask: Task<Void, Never>?
    @ObservationIgnored private var agentAggregationTickTask: Task<Void, Never>?
    @ObservationIgnored private var diagnosticCaptureTimeoutTask: Task<Void, Never>?
    @ObservationIgnored private var diagnosticCounterTimeoutTask: Task<Void, Never>?
    @ObservationIgnored private var enhancedConnectionTask: Task<Void, Never>?
    @ObservationIgnored private var enhancedInputTask: Task<Void, Never>?
    @ObservationIgnored private var enhancedHeartbeatTask: Task<Void, Never>?
    @ObservationIgnored private var enhancedBluetoothTransmissionTask: Task<Void, Never>?
    @ObservationIgnored private var enhancedBluetoothAckTimeoutTask: Task<Void, Never>?
    @ObservationIgnored private var enhancedZeroBrightnessTask: Task<Void, Never>?
    @ObservationIgnored private var enhancedBluetoothActiveAckPending = false
    @ObservationIgnored private var pendingBluetoothUpdate: PendingBluetoothEnhancedUpdate?
    @ObservationIgnored private var bluetoothUpdateRevisions = BluetoothEnhancedUpdateRevisions()
    @ObservationIgnored private var lastBluetoothConfiguration: BluetoothEnhancedConfiguration?
    /// v2 bootstraps compatibility. Ten-key v3 requires a validated capability
    /// HELLO and is never probed by sending new payloads to an old parser.
    @ObservationIgnored private var bluetoothAgentWireV2Advertised = true
    @ObservationIgnored private var bluetoothV3BootID: UInt16?
    @ObservationIgnored private var bluetoothV3BuildID: UInt32?
    @ObservationIgnored private var bluetoothV3Delivery = BluetoothV3DeliveryState()
    @ObservationIgnored private var bluetoothV3Events = BluetoothAgentKeyEventV3Filter()
    @ObservationIgnored private var bluetoothAgentWireV2Armed = false
    @ObservationIgnored private var bluetoothAgentWireV2SnapshotSynced = false
    @ObservationIgnored private var lastBluetoothAgentWireV2Configuration: AgentWireV2Configuration?
    @ObservationIgnored private var bluetoothAgentWireV2PendingProofs: [BluetoothV2CommitProof] = []
    @ObservationIgnored private var bluetoothAgentWireV2ProofDeadline: TimeInterval = -.infinity
    @ObservationIgnored private var bluetoothAgentWireV2ProofFailureCount = 0
    @ObservationIgnored private var bluetoothAgentWireV2ForceWakeNextSnapshot = false
    @ObservationIgnored private var bluetoothV2Recovery = BluetoothV2RecoveryState()
    @ObservationIgnored private var enhancedHeartbeatSupervisorGeneration: UInt64 = 0
    /// BLE uses the versioned compact six-slot snapshot as its authoritative
    /// state channel. Keep the last committed payload so periodic recovery can
    /// resend it with a fresh sequence number after a lost frame or reconnect.
    @ObservationIgnored private var lastBluetoothLightingSnapshot: CodexMicroSnapshot?
    @ObservationIgnored private var lastBluetoothLightingFeatures: LightingFeatureFlags = []
    @ObservationIgnored private var lastAgentWireSnapshot: CodexMicroSnapshot?
    @ObservationIgnored private var lastAgentWireMetadata: AgentWireMetadata?
    @ObservationIgnored private var agentAggregator = AgentStateAggregator()
    @ObservationIgnored private var agentAllocation = SlotAllocationResult(
        slots: Array(repeating: nil, count: PhysicalAgentKeySnapshot.keyCount),
        overflowCount: 0
    )
    @ObservationIgnored private var agentKeyProviders: [Int: AgentProviderID] =
        Dictionary(uniqueKeysWithValues: (0..<PhysicalAgentKeySnapshot.keyCount).map {
            ($0, $0 < CodexMicroSnapshot.slotCount ? .codex : .claudeCode)
        })
    @ObservationIgnored private var canonicalAgentSnapshot: CodexMicroSnapshot?
    @ObservationIgnored private var systemWakeMonitor: SystemWakeMonitor?
    @ObservationIgnored private var isDeliveryReady = false
    @ObservationIgnored private var enhancedDeviceReady = false
    @ObservationIgnored private var usbLightingCapability: EnhancedLightingCapability = .legacyV2
    @ObservationIgnored private var usbLightingDelivery = USBLightingDeliveryState()
    @ObservationIgnored private var enhancedGeneration = UInt32(
        truncatingIfNeeded: Int64(Date().timeIntervalSince1970 * 1_000)
    )
    @ObservationIgnored private var enhancedActiveGeneration: UInt32?
    @ObservationIgnored private var enhancedDisableGeneration: UInt32?
    @ObservationIgnored private var enhancedDeliveryTransport: EnhancedDeliveryTransport?
    @ObservationIgnored private var brightnessControl = EnhancedBrightnessControl(userPercent: 100)
    @ObservationIgnored private(set) var diagnosticTrace = DiagnosticTrace()
    @ObservationIgnored private var diagnosticCapturedSourceEvent: DiagnosticEvent?
    @ObservationIgnored private var diagnosticActiveFaultInjection: DiagnosticFaultInjection = .none
    @ObservationIgnored private var diagnosticInjectedPipelineEvidence: DiagnosticInjectedPipelineEvidence?
    @ObservationIgnored private var diagnosticNonce: UInt8 = 1
    @ObservationIgnored private var diagnosticRequestedSlot: Int?
    @ObservationIgnored private var diagnosticRequestedNonce: UInt8?
    @ObservationIgnored private var diagnosticHelloEpoch: UInt64 = 0
    @ObservationIgnored private var diagnosticLastHelloNonce: UInt8?
    @ObservationIgnored private var diagnosticBarrierNonce: UInt8 = 1
    // This phase directly drives the enabled state of the slot-capture buttons.
    // Keep it observable so completing the counter snapshot causes
    // SwiftUI to re-evaluate `diagnosticCounterCaptureInProgress` immediately.
    private var diagnosticCounterCapturePhase: DiagnosticCounterCapturePhase?
    @ObservationIgnored private var diagnosticCounterPages: [UInt8: AgentDiagnosticCounterPage] = [:]
    @ObservationIgnored private var diagnosticExpectedCounterPage: UInt8?
    @ObservationIgnored private var diagnosticExpectedCounterNonce: UInt8?
    @ObservationIgnored private var diagnosticCounterSeriesNonce: UInt8?
    @ObservationIgnored private var diagnosticCounterRetryCount = 0
    @ObservationIgnored private var diagnosticV2SessionPreserved = false

    private var diagnosticCounterPageLimit: UInt8 {
        bluetoothAgentWireV2Advertised ? 4 : 3
    }

    private static let enhancedEnabledKey = "enhancedKeyboardEnabled"
    private static let slotLightsKey = "enhancedSlotLightsEnabled"
    private static let statusBarKey = "enhancedStatusBarEnabled"
    private static let activeKeyCountKey = "enhancedActiveKeyCount"
    private static let brightnessKey = "enhancedBrightnessPercent"
    private static let diagnosticEngineeringFaultsEnabledKey = "diagnosticEngineeringFaultsEnabled"
    private static let diagnosticFaultInjectionKey = "diagnosticFaultInjection"
    private static let codexMonitoringSourceKey = "codexMonitoringSource"
    private static let claudeMonitoringSourceKey = "claudeMonitoringSource"
    private static let monitoringSourcePriorityKey = "monitoringSourcePriority"
    /// A BLE counters frame is 103 released HID symbols. On the real Air60 V2
    /// it takes roughly 6.8 seconds, and the first page may wait behind the
    /// BEGIN State Proof plus Commit Receipt. An 8-second timer therefore
    /// retransmitted page 0 just before its valid response arrived, creating a
    /// permanent train of out-of-order duplicate pages. Keep one bounded wait
    /// above the measured head-of-line interval before retrying.
    private static let diagnosticCounterPageTimeout: Duration = .seconds(20)
    /* A production commit receipt is 43 released HID symbols. At a 40 ms
     * press hold it needs at least 1.72 s before release gaps and can wait
     * behind one coalesced receipt. Eight seconds was marginal on real BLE
     * and caused false hard recoveries; retain a bounded but realistic
     * end-to-end window. */
    private static let bluetoothV2ProofTimeout: TimeInterval = 15

    init() {
        let defaults = UserDefaults.standard
        enhancedKeyboardEnabled = defaults.bool(forKey: Self.enhancedEnabledKey)
        enhancedSlotLightsEnabled = defaults.object(forKey: Self.slotLightsKey) == nil
            ? true : defaults.bool(forKey: Self.slotLightsKey)
        enhancedStatusBarEnabled = defaults.object(forKey: Self.statusBarKey) == nil
            ? true : defaults.bool(forKey: Self.statusBarKey)
        enhancedActiveKeyCount = min(6, max(1,
            defaults.object(forKey: Self.activeKeyCountKey) as? Int ?? 6
        ))
        agentWireCapability = NuPhyHIDTransport.configuredAgentWireCapability
        let storedBrightness = defaults.object(forKey: Self.brightnessKey) as? Int ?? 100
        let initialBrightness = min(100, max(0, storedBrightness))
        enhancedBrightnessPercent = initialBrightness
        brightnessControl = EnhancedBrightnessControl(userPercent: initialBrightness)
        diagnosticEngineeringFaultsEnabled = defaults.bool(
            forKey: Self.diagnosticEngineeringFaultsEnabledKey
        )
        diagnosticFaultInjection = DiagnosticFaultInjection(
            rawValue: defaults.string(forKey: Self.diagnosticFaultInjectionKey) ?? ""
        ) ?? .none
        let storedPriority = (defaults.stringArray(forKey: Self.monitoringSourcePriorityKey) ?? [])
            .compactMap(MonitoringSourcePriorityItem.init(rawValue:))
        let sourcePriority = storedPriority
            + MonitoringSourcePriorityItem.allCases.filter { !storedPriority.contains($0) }
        monitoringSourcePriority = sourcePriority
        let selectedMonitoringSources = Self.selectedMonitoringSources(for: sourcePriority)
        activeMonitoringSources = selectedMonitoringSources
        agentAggregator = AgentStateAggregator(activeSources: selectedMonitoringSources)

        codexMicro = CodexMicroNativeShimController()
        let ccamSource = CcamMonitorSource()
        let codeIslandSource = CodeIslandMonitorSource()
        let nativeSource = NativeHookMonitor()
        let microSource = BufferedMonitorSourceDriver(id: AgentObservationSource.codexMicro.rawValue)
        ccamMonitorSource = ccamSource
        codeIslandMonitorSource = codeIslandSource
        nativeHookMonitor = nativeSource
        codexMicroMonitorDriver = microSource
        monitorRegistry = MonitorRegistry(
            drivers: [nativeSource, microSource, ccamSource, codeIslandSource]
        )
        agentCommandRouter = AgentCommandRouter(controllers: [
            CodexMicroAgentController(controller: codexMicro),
        ])
        let helperURL = Bundle.main.bundleURL
            .appending(path: "Contents/Helpers/nuphy-hook-bridge")
        integrationInstaller = IntegrationInstaller(helperPath: helperURL.path)
        refreshNativeHookInstallations()
        codexMicro.onStatusChanged = { [weak self] status in
            self?.codexMicroStatus = status
            if !status.isRunning {
                self?.brightnessControl.resetCodexScale()
            }
            NotificationCenter.default.post(
                name: .nuphyMicroCodexLaunchStatusDidChange,
                object: nil
            )
        }
        codexMicro.onSnapshotChanged = { [weak self] snapshot, isReplay in
            self?.handleCodexMicroSnapshot(snapshot, isReplay: isReplay)
        }
        codexMicro.onKeyBrightnessChanged = { [weak self] percent in
            self?.setCodexBrightnessPercent(percent)
        }
        codexMicro.updateDeviceStatus(
            batteryPercent: enhancedBatteryPercent,
            isCharging: enhancedBatteryIsCharging
        )
        codexMicroReplayAvailable = codexMicro.hasReplayFixture
        startEnhancedKeyboardObservers()
        startKeyboardConnectionObserver()
        startKeyboardAgentKeyObserver()
        startKeyboardEnhancedAcknowledgmentObserver()
        startKeyboardBatteryObserver()
        startKeyboardAgentWireTransmissionObserver()
        startKeyboardDiagnosticObserver()
        startKeyboardDiagnosticSymbolObserver()
        startMonitorRegistry()
        startAgentAggregationTicker()
        startSystemWakeMonitor()
    }

    /// Check Input Monitoring once the application has finished launching.
    ///
    /// `IOHIDRequestAccess` presents the system consent UI only while access is
    /// still undecided. A user who has already denied access is instead shown
    /// the in-app button that opens System Settings, avoiding a prompt loop on
    /// every launch.
    func checkHIDAccessOnLaunch() {
        hidAccessState = NuPhyHIDTransport.accessState
        if hidAccessState == .unknown {
            _ = NuPhyHIDTransport.requestAccess()
            hidAccessState = NuPhyHIDTransport.accessState
        }
        refreshConnectionForCurrentAccess()
    }

    /// Re-evaluate authorization after the app returns from the macOS consent
    /// prompt or System Settings.
    func refreshHIDAccessAfterActivation() {
        hidAccessState = NuPhyHIDTransport.accessState
        refreshConnectionForCurrentAccess()
    }

    private func handleCodexMicroSnapshot(
        _ snapshot: CodexMicroSnapshot?,
        isReplay: Bool
    ) {
        recordDiagnosticSource(snapshot, isReplay: isReplay)
        if let snapshot,
           codexMicroShouldPreserveAssignedSnapshot(
               previous: codexMicroSnapshot,
               previousIsReplay: codexMicroSnapshotIsReplay,
               incoming: snapshot,
               isReplay: isReplay
           ) {
            hidLogger.info(
                "Preserving assigned Codex Micro snapshot across an empty remapping window"
            )
            return
        }

        codexMicroSnapshotIsReplay = isReplay
        codexMicroSnapshot = snapshot
        if snapshot != nil {
            codexMicroReplayAvailable = true
        }
        if let snapshot {
            let observations = CodexMicroAdapter.adapt(snapshot)
            Task { await codexMicroMonitorDriver.publish(observations) }
            agentAggregator.ingestSnapshot(
                source: .codexMicro,
                observations: observations
            )
            debugAgentObservations(observations)
        }
        rebuildCanonicalAgentSnapshot()
        if canonicalAgentSnapshot == nil && bluetoothV3BootID == nil {
            clearEnhancedLightingIfNeeded()
        } else {
            sendEnhancedSnapshotIfPossible()
        }
    }

    func refreshConnection() {
        hidAccessState = NuPhyHIDTransport.accessState
        refreshConnectionForCurrentAccess()
    }

    func moveMonitoringSource(
        _ source: MonitoringSourcePriorityItem,
        onto target: MonitoringSourcePriorityItem
    ) {
        var order = monitoringSourcePriority
        guard source != target,
              let sourceIndex = order.firstIndex(of: source),
              let targetIndex = order.firstIndex(of: target) else { return }
        order.remove(at: sourceIndex)
        order.insert(source, at: min(targetIndex, order.count))
        applyMonitoringSourcePriority(order)
    }

    func refreshNativeHookInstallations() {
        nativeHookInstallations = Dictionary(uniqueKeysWithValues: AgentProvider.allCases.map {
            ($0, integrationInstaller.isInstalled($0))
        })
    }

    func setNativeHookInstalled(_ installed: Bool, for provider: AgentProvider) {
        guard nativeHookOperationProvider == nil else { return }
        nativeHookOperationProvider = provider
        nativeHookConfigurationMessage = nil
        defer {
            nativeHookOperationProvider = nil
            refreshNativeHookInstallations()
        }

        do {
            if installed {
                try integrationInstaller.install(provider)
            } else {
                try integrationInstaller.uninstall(provider)
            }
            NativeHookPreference.setEnabled(installed, for: provider)
            nativeHookConfigurationMessage = "\(Self.nativeHookProviderName(provider)) \(installed ? "installed" : "uninstalled")."
        } catch {
            nativeHookConfigurationMessage = error.localizedDescription
        }
    }

    private static func nativeHookProviderName(_ provider: AgentProvider) -> String {
        switch provider {
        case .codex: "Codex"
        case .claudeCode: "Claude Code"
        case .openCode: "OpenCode"
        case .grokBuild: "Grok Build"
        case .hermes: "Hermes"
        case .openClaw: "OpenClaw"
        case .antigravity: "Antigravity"
        }
    }

    private static func selectedMonitoringSources(
        for priority: [MonitoringSourcePriorityItem]
    ) -> [AgentProviderID: AgentObservationSource] {
        var result: [AgentProviderID: AgentObservationSource] = [:]
        for provider in [AgentProviderID.codex, .claudeCode] {
            result[provider] = priority.lazy.compactMap { $0.source(for: provider) }.first
        }
        return result
    }

    private func applyMonitoringSourcePriority(_ priority: [MonitoringSourcePriorityItem]) {
        monitoringSourcePriority = priority
        UserDefaults.standard.set(priority.map(\.rawValue), forKey: Self.monitoringSourcePriorityKey)
        let selected = Self.selectedMonitoringSources(for: priority)
        activeMonitoringSources = selected
        for (provider, source) in selected {
            agentAggregator.setActiveSource(source, for: provider)
            let key = provider == .codex
                ? Self.codexMonitoringSourceKey : Self.claudeMonitoringSourceKey
            UserDefaults.standard.set(source.rawValue, forKey: key)
        }
        rebuildCanonicalAgentSnapshot()
    }

    /// Opens/selects a task through its owning source without exposing source
    /// identifiers to the Agent Keys UI. Unsupported external sources remain
    /// read-only in the first release.
    func activateAgentTask(_ task: CanonicalAgentTask) {
        Task { [weak self] in
            guard let self else { return }
            do {
                try await agentCommandRouter.route(.select, to: task)
                agentAggregator.acknowledge(taskID: task.id)
                rebuildCanonicalAgentSnapshot()
            } catch AgentCommandRouterError.unsupported {
                integrationError = "This source does not support opening tasks yet."
            } catch {
                integrationError = "Could not open task: \(error.localizedDescription)"
            }
        }
    }

    private func refreshConnectionForCurrentAccess() {
        if hidAccessState != .granted {
            isConnected = false
            isDeliveryReady = false
            keyboardModel = nil
            keyboardError = nil
            return
        }

        Task {
            await keyboard.refresh()
        }
    }

    func requestHIDAccess() {
        _ = NuPhyHIDTransport.requestAccess()
        hidAccessState = NuPhyHIDTransport.accessState

        if hidAccessState == .granted {
            refreshConnectionForCurrentAccess()
        } else {
            openInputMonitoringSettings()
        }
    }

    func openInputMonitoringSettings() {
        guard let url = URL(
            string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ListenEvent"
        ) else { return }
        NSWorkspace.shared.open(url)
    }

    func toggleCodexMicroNativeShim() {
        Task {
            if codexMicroStatus.isRunning {
                await codexMicro.stop()
            } else {
                await codexMicro.start()
            }
        }
    }

    func launchCodex() {
        guard !codexMicroStatus.isRunning else { return }
        Task {
            await codexMicro.start()
        }
    }

    func replayLastCodexMicroSnapshot() {
        Task {
            do {
                try await codexMicro.replayRecordedSequence()
                // A replay deliberately drives many state transitions in a
                // short interval. Finish with one authoritative update so the
                // mock's final sample, rather than an intermediate delta, is
                // the stable state used by subsequent diagnostics.
                forceAuthoritativeEnhancedSnapshot()
            } catch {
                integrationError = "回放失败：\(error.localizedDescription)"
            }
        }
    }

    func beginCodexMicroReplayRecording() {
        Task {
            do {
                try await codexMicro.beginReplayRecording()
                codexMicroReplayRecording = true
                codexMicroReplayAvailable = true
                integrationError = nil
            } catch {
                integrationError = "录制失败：\(error.localizedDescription)"
            }
        }
    }

    func endCodexMicroReplayRecording() {
        codexMicro.endReplayRecording()
        codexMicroReplayRecording = false
    }

    func shutdown() {
        monitorRegistryTask?.cancel()
        agentAggregationTickTask?.cancel()
        Task { await monitorRegistry.stop() }
        disableEnhancedKeyboard(sendPacket: true, reason: .appShutdown)
        codexMicro.shutdownImmediately()
    }

    func setEnhancedKeyboardEnabled(_ enabled: Bool) {
        if enabled {
            enhancedKeyboardEnabled = true
            UserDefaults.standard.set(true, forKey: Self.enhancedEnabledKey)
            sendEnhancedSnapshotIfPossible()
        } else {
            disableEnhancedKeyboard(sendPacket: true, reason: .user)
        }
    }

    func setEnhancedSlotLightsEnabled(_ enabled: Bool) {
        enhancedSlotLightsEnabled = enabled
        UserDefaults.standard.set(enabled, forKey: Self.slotLightsKey)
        sendEnhancedSnapshotIfPossible()
    }

    func setEnhancedStatusBarEnabled(_ enabled: Bool) {
        enhancedStatusBarEnabled = enabled
        UserDefaults.standard.set(enabled, forKey: Self.statusBarKey)
        sendEnhancedSnapshotIfPossible()
    }

    func setEnhancedActiveKeyCount(_ count: Int) {
        enhancedActiveKeyCount = min(6, max(1, count))
        UserDefaults.standard.set(enhancedActiveKeyCount, forKey: Self.activeKeyCountKey)
        sendEnhancedSnapshotIfPossible()
    }

    func setAgentKeyBindings(_ bindings: [Int: KeyboardKeyBinding]) {
        let providers = bindings.reduce(into: [Int: AgentProviderID]()) { result, item in
            let physicalKey = item.key - 1
            guard (0..<PhysicalAgentKeySnapshot.keyCount).contains(physicalKey),
                  let provider = item.value.provider.providerID else { return }
            result[physicalKey] = provider
        }
        guard providers != agentKeyProviders else { return }
        agentKeyProviders = providers
        agentKeyManagedCount = providers.count
        rebuildCanonicalAgentSnapshot()
    }

    var agentKeySyncText: String {
        guard isConnected else { return "Keyboard disconnected" }
        guard enhancedKeyboardEnabled else { return "App preview · enhancement off" }
        if agentKeyProviders.keys.contains(where: { $0 >= agentKeySupportedCount }) {
            return "Firmware supports \(agentKeySupportedCount) of 10 keys"
        }
        return switch enhancedKeyboardStatus {
        case .active: "\(agentKeyManagedCount) keys synced"
        case .syncing, .probing: "Changes pending"
        case .failed: "Sync failed"
        case .incompatible: "Firmware incompatible"
        case .ready, .unavailable: "Keyboard connected"
        }
    }

    func setEnhancedBrightnessPercent(_ percent: Int) {
        enhancedBrightnessPercent = min(100, max(0, percent))
        brightnessControl.setUserPercent(enhancedBrightnessPercent)
        UserDefaults.standard.set(enhancedBrightnessPercent, forKey: Self.brightnessKey)
        sendEnhancedSnapshotIfPossible()
    }

    func setAgentWireCapability(_ capability: AgentWireCapability) {
        guard agentWireCapability != capability else { return }
        agentWireCapability = capability
        UserDefaults.standard.set(capability.rawValue, forKey: "agentWireCapability")
        Task { [weak self] in
            guard let self else { return }
            do {
                try await keyboard.setAgentWireCapability(capability)
                invalidateBluetoothDeliveryForHardNegotiation()
                sendEnhancedSnapshotIfPossible()
            } catch {
                keyboardError = error.localizedDescription
                hidLogger.error(
                    "Could not change Agent Wire mode: \(String(describing: error), privacy: .public)"
                )
            }
        }
    }

    private func setCodexBrightnessPercent(_ percent: Int) {
        brightnessControl.setCodexPercent(percent)
        sendEnhancedSnapshotIfPossible()
    }

    private func startKeyboardConnectionObserver() {
        keyboardConnectionTask = Task { [weak self] in
            guard let states = await self?.keyboard.connectionStates() else { return }
            for await state in states {
                guard !Task.isCancelled else { return }
                self?.handleKeyboardConnection(state)
            }
        }
    }

    private func startKeyboardAgentKeyObserver() {
        keyboardAgentKeyTask = Task { [weak self] in
            guard let keys = await self?.keyboard.agentKeys() else { return }
            for await slot in keys {
                guard !Task.isCancelled else { return }
                self?.handleBluetoothAgentKey(slot)
            }
        }
    }

    private func startKeyboardEnhancedAcknowledgmentObserver() {
        keyboardEnhancedAcknowledgmentTask = Task { [weak self] in
            guard let acknowledgments = await self?.keyboard.enhancedAcknowledgments() else { return }
            for await active in acknowledgments {
                guard !Task.isCancelled else { return }
                self?.handleBluetoothAcknowledgment(active: active)
            }
        }
    }

    private func startKeyboardBatteryObserver() {
        keyboardBatteryTask = Task { [weak self] in
            guard let states = await self?.keyboard.batteryStates() else { return }
            for await state in states {
                guard !Task.isCancelled else { return }
                self?.updateEnhancedBattery(state)
            }
        }
    }

    private func startKeyboardAgentWireTransmissionObserver() {
        keyboardAgentWireTransmissionTask = Task { [weak self] in
            guard let transmissions = await self?.keyboard.agentWireTransmissions() else { return }
            for await transmission in transmissions {
                guard !Task.isCancelled else { return }
                self?.recordDiagnosticTransmission(transmission)
            }
        }
    }

    private func startKeyboardDiagnosticObserver() {
        keyboardDiagnosticTask = Task { [weak self] in
            guard let events = await self?.keyboard.diagnosticEvents() else { return }
            for await event in events {
                guard !Task.isCancelled else { return }
                self?.handleDiagnosticEvent(event)
            }
        }
    }

    private func startKeyboardDiagnosticSymbolObserver() {
        keyboardDiagnosticSymbolTask = Task { [weak self] in
            guard let symbols = await self?.keyboard.diagnosticSymbols() else { return }
            for await symbol in symbols {
                guard !Task.isCancelled, let self else { return }
                let now = diagnosticMonotonicMs
                diagnosticTrace.append(DiagnosticEvent(
                    appSessionId: diagnosticTrace.appSessionId,
                    wallClock: Date(),
                    monotonicMs: now,
                    stage: .acknowledgment,
                    kind: .diagnosticSymbol,
                    logicalCodes: [symbol],
                    rawBytes: [symbol],
                    rawByteCount: 1,
                    wireCapability: diagnosticWireCapability
                ), nowMs: now)
            }
        }
    }

    private func startMonitorRegistry() {
        monitorRegistryTask = Task { [weak self] in
            guard let self else { return }
            await monitorRegistry.start()
            if let url = await codeIslandMonitorSource.webhookURL {
                codeIslandWebhookURL = url.absoluteString
            }
            for await batch in monitorRegistry.batches {
                guard !Task.isCancelled else { return }
                handleMonitorBatch(batch)
            }
        }
    }

    private func startAgentAggregationTicker() {
        agentAggregationTickTask = Task { [weak self] in
            while !Task.isCancelled {
                do {
                    try await Task.sleep(for: .seconds(5))
                } catch {
                    return
                }
                self?.rebuildCanonicalAgentSnapshot()
            }
        }
    }

    private func handleMonitorBatch(_ batch: MonitorObservationBatch) {
        let grouped = Dictionary(grouping: batch.observations, by: \.source)
        let expectedSources: [AgentObservationSource] = switch batch.driverID {
        case AgentObservationSource.nativeHooks.rawValue: [.nativeHooks]
        case AgentObservationSource.codexMicro.rawValue: [.codexMicro]
        case "ccam": [.ccamCodex, .ccamClaudeCode]
        case AgentObservationSource.codeIsland.rawValue: [.codeIsland]
        default: Array(grouped.keys)
        }
        for source in expectedSources {
            agentAggregator.ingestSnapshot(source: source, observations: grouped[source] ?? [])
        }
        debugAgentObservations(batch.observations)
        rebuildCanonicalAgentSnapshot()
    }

    private func rebuildCanonicalAgentSnapshot(now: Date = Date()) {
        let previous = canonicalAgentSnapshot
        let previousPhysical = physicalAgentKeySnapshot
        let previousTaskIDs = agentKeyTaskIDsByKey
        let previousTasks = agentTasks
        agentTasks = agentAggregator.tasks(now: now)
        agentAllocation = SlotAllocationEngine(
            configuration: agentKeyAllocationConfiguration
        ).allocate(
            sessions: agentTasks.map(\.unifiedSession),
            previous: agentAllocation
        )
        agentKeyTaskIDsByKey = Dictionary(uniqueKeysWithValues: agentAllocation.assigned.map {
            ($0.key + 1, $0.session.id.rawValue)
        })
        agentKeyOverflowCount = agentAllocation.overflowCount
        let selectedPhysicalKey = codexMicroSnapshot?.selectedSlot.flatMap { selectedSourceSlot in
            agentAllocation.assigned.first {
                $0.session.source == AgentObservationSource.codexMicro.rawValue
                    && $0.session.sourceSlot == selectedSourceSlot
            }?.key
        }
        physicalAgentKeySnapshot = try? agentAllocation.physicalAgentKeySnapshot(
            generation: 0,
            managedKeys: Set(agentKeyProviders.keys),
            selectedKey: selectedPhysicalKey
        )

        guard !agentAllocation.assigned.isEmpty else {
            canonicalAgentSnapshot = nil
            if (enhancedDeviceReady && usbLightingCapability.protocolVersion == LightingPacketV3.version) || bluetoothV3BootID != nil {
                if previousPhysical != physicalAgentKeySnapshot { sendEnhancedSnapshotIfPossible() }
            } else if previous != nil {
                clearEnhancedLightingIfNeeded()
            }
            return
        }
        let legacySlots = (0..<CodexMicroSnapshot.slotCount).map { key -> CodexMicroSlotState in
            guard let assignment = agentAllocation.slots[key] else { return .unassigned }
            return assignment.session.state.codexMicroSlotState
        }
        canonicalAgentSnapshot = try? CodexMicroSnapshot(
            generation: 0,
            slots: legacySlots,
            selectedSlot: selectedPhysicalKey.flatMap {
                $0 < CodexMicroSnapshot.slotCount && legacySlots[$0] != .unassigned ? $0 : nil
            }
        )
        if agentDebugEnabled, previousTasks != agentTasks {
            let summary = agentTasks.map {
                "\($0.id)=\($0.authoritativeSource.rawValue)/\($0.state.rawValue)"
            }.joined(separator: ",")
            hidLogger.debug("[aggregation] canonical tasks [\(summary, privacy: .private(mask: .hash))]")
        }
        if agentDebugEnabled, canonicalAgentSnapshot != previous {
            let states = canonicalAgentSnapshot?.slots.map { String(describing: $0) }
                .joined(separator: ",") ?? "released"
            hidLogger.debug("[bluetooth] canonical state changed [\(states, privacy: .public)]")
        }
        if canonicalAgentSnapshot != previous || previousPhysical != physicalAgentKeySnapshot ||
            previousTaskIDs != agentKeyTaskIDsByKey {
            sendEnhancedSnapshotIfPossible()
        }
    }

    private var agentKeyAllocationConfiguration: SlotAllocationConfiguration {
        let codexKeys = agentKeyProviders.keys.sorted().filter {
            agentKeyProviders[$0] == .codex
        }
        let partitions = [AgentProviderID.codex, .claudeCode].compactMap { provider in
            let keys = agentKeyProviders.keys.sorted().filter { agentKeyProviders[$0] == provider }
            return keys.isEmpty ? nil : SlotAllocationRule(keys: keys, provider: provider)
        }
        let fixedCodexSlots = codexKeys.prefix(CodexMicroSnapshot.slotCount).enumerated().map {
            sourceSlot, physicalKey in
            SlotAllocationRule(
                keys: [physicalKey],
                source: AgentObservationSource.codexMicro.rawValue,
                sourceSlot: sourceSlot
            )
        }
        return SlotAllocationConfiguration(
            mode: .partitioned,
            activeKeyCount: PhysicalAgentKeySnapshot.keyCount,
            partitions: partitions,
            fixed: fixedCodexSlots
        )
    }

    private var agentDebugEnabled: Bool {
        ProcessInfo.processInfo.environment["NUPHY_MICRO_AGENT_DEBUG"] == "1"
    }

    private func debugAgentObservations(_ observations: [UnifiedTaskObservation]) {
        guard agentDebugEnabled else { return }
        for observation in observations {
            hidLogger.debug(
                "[adapter] \(observation.source.rawValue, privacy: .public): \(observation.status.rawValue, privacy: .public) reason=\(String(describing: observation.reason), privacy: .public) confidence=\(observation.confidence, privacy: .public)"
            )
        }
    }

    func beginDiagnosticCapture() {
        guard canBeginDiagnosticCapture,
              let diagnosticTransport = enhancedDeliveryTransport else { return }
        let synchronizationSnapshot = codexMicroSnapshot
        let synchronizationFeatures = currentDiagnosticFeatures
        let captureId = UInt32.random(in: .min ... .max)
        diagnosticCaptureId = captureId
        diagnosticLastCaptureId = captureId
        diagnosticCapturedKeyboardProductName = keyboardModel
        diagnosticCapturedConnection = diagnosticTransport == .usb ? "usb" : "bluetooth"
        diagnosticCapturedFirmwareBuildId = diagnosticFirmwareBuildId
        diagnosticCapturedFirmwareBootId = diagnosticFirmwareBootId
        diagnosticCapturedSchema = diagnosticSchema
        diagnosticCapturedWireCapability = diagnosticWireCapability
        diagnosticCapturedSourceStates = nil
        diagnosticCapturedSourceGeneration = nil
        diagnosticCapturedSourceEvent = nil
        diagnosticActiveFaultInjection = diagnosticEngineeringFaultsEnabled
            ? diagnosticFaultInjection : .none
        diagnosticInjectedPipelineEvidence = nil
        diagnosticLatestStateProof = nil
        diagnosticLatestRenderProof = nil
        diagnosticVerdict = nil
        diagnosticCountersBefore = nil
        diagnosticCountersAfter = nil
        diagnosticObservedColor = nil
        diagnosticCapturedExpectedState = nil
        diagnosticRequestedSlot = nil
        let beginNonce = UInt8(captureId & 0x7F)
        // BEGIN returns a State Proof too. Require its nonce just like a slot
        // capture so delayed frames from a previous App/session cannot become
        // the current capture's firmware truth while the BLE barrier runs.
        diagnosticRequestedNonce = beginNonce
        diagnosticExportMessage = nil
        diagnosticCounterCapturePhase = .before
        diagnosticCounterPages.removeAll(keepingCapacity: true)
        diagnosticExpectedCounterPage = nil
        diagnosticExpectedCounterNonce = nil
        diagnosticCounterSeriesNonce = nil
        diagnosticCounterRetryCount = 0
        diagnosticCounterTimeoutTask?.cancel()
        diagnosticCounterTimeoutTask = nil
        diagnosticV2SessionPreserved = false
        diagnosticCaptureTimeoutTask?.cancel()
        diagnosticCaptureTimeoutTask = nil
        // Establish the capture identity before freezing S0/S1 so every
        // structured preflight event is provably part of this support package.
        // Raw symbols remain disabled until `anchorDiagnosticCapture` after
        // the complete before-counters snapshot.
        _ = diagnosticTrace.beginCapture(
            id: captureId,
            nowMs: diagnosticMonotonicMs,
            startsRawBytes: false
        )
        if let snapshot = codexMicroSnapshot {
            recordDiagnosticSource(snapshot)
            diagnosticCapturedSourceEvent = diagnosticTrace.events.last
            recordDiagnosticNormalized(snapshot, features: currentDiagnosticFeatures)
            diagnosticCapturedSourceStates = snapshot.slots.map(DiagnosticSourceSlotState.init)
            diagnosticCapturedSourceGeneration = snapshot.generation
            diagnosticCapturedExpectedState = diagnosticExpectedState
        }
        Task { [weak self] in
            guard let self else { return }
            do {
                if enhancedDeliveryTransport == .bluetooth,
                   let synchronizationSnapshot {
                    /* v2 is itself the authoritative six-state renderer. Keep
                     * it installed during diagnostics so State/Render Proof
                     * reflects the state that is actually on the LEDs. Legacy
                     * firmware still uses the old barrier and synchronization
                     * path below. */
                    diagnosticV2SessionPreserved =
                        bluetoothAgentWireV2Advertised && bluetoothAgentWireV2Armed
                    try await quiesceBluetoothDiagnostics()
                    if !diagnosticV2SessionPreserved {
                        let helloEpoch = diagnosticHelloEpoch
                        try await synchronizeBluetoothForDiagnostic(
                            synchronizationSnapshot,
                            features: synchronizationFeatures
                        )
                        try await waitForDiagnosticHello(
                            nonce: 0, after: helloEpoch, timeout: .seconds(12)
                        )
                    }
            }
                let txSequence = recordDiagnosticRequestPlan(wireNonce: beginNonce)
                try await sendDiagnosticRequest(
                    kind: .begin,
                    option: 0,
                    nonce: Int(beginNonce),
                    txSequence: txSequence
                )
                startEnhancedHeartbeat()
            } catch {
                if enhancedDeliveryTransport == .bluetooth {
                    /* The barrier may have installed a legacy Agent snapshot
                     * before BEGIN failed. Release that owner before the
                     * normal compact path resumes; otherwise a failed capture
                     * would leave a persistent terminal overlay behind. */
                    if !diagnosticV2SessionPreserved {
                        try? await keyboard.sendAgentControl(.release)
                        lastAgentWireSnapshot = nil
                        lastAgentWireMetadata = nil
                    }
                }
                diagnosticV2SessionPreserved = false
                diagnosticCounterCapturePhase = nil
                diagnosticCaptureId = nil
                diagnosticTrace.cancelCapture(id: captureId)
                diagnosticCaptureTimeoutTask?.cancel()
                diagnosticCaptureTimeoutTask = nil
                diagnosticVerdict = .init(
                    code: .hidTransport,
                    confidence: .high,
                    firstMismatch: "diagnosticBeginHIDWrite",
                    missingEvidence: ["firmwareStateProof", "renderProof", "counters"]
                )
                hidLogger.error(
                    "Could not begin diagnostic capture: \(String(describing: error), privacy: .public)"
                )
                if enhancedDeliveryTransport == .bluetooth {
                    sendEnhancedSnapshotIfPossible()
                    startEnhancedHeartbeat()
                }
            }
        }
    }

    /// A previous App can disappear while firmware is emitting a long BLE
    /// proof. Its 7-bit nonce may collide with the next process, so nonce
    /// filtering alone is not a session boundary. Firmware echoes each END
    /// nonce in a HELLO only after preempting the old queue. Requiring that
    /// exact acknowledgment makes a dropped END detectable and retryable.
    private func quiesceBluetoothDiagnostics() async throws {
        enhancedHeartbeatTask?.cancel()
        enhancedHeartbeatTask = nil
        if let transmission = enhancedBluetoothTransmissionTask {
            await transmission.value
        }
        for attempt in 0..<3 {
            diagnosticBarrierNonce = (diagnosticBarrierNonce &+ 1) & 0x7F
            if diagnosticBarrierNonce == 0 { diagnosticBarrierNonce = 1 }
            let nonce = diagnosticBarrierNonce
            let helloEpoch = diagnosticHelloEpoch
            let txSequence = recordDiagnosticRequestPlan(wireNonce: nonce)
            do {
                try await sendDiagnosticRequest(
                    kind: .end,
                    option: 0,
                    nonce: Int(nonce),
                    txSequence: txSequence
                )
                try await waitForDiagnosticHello(
                    nonce: nonce, after: helloEpoch, timeout: .seconds(10)
                )
                return
            } catch is CancellationError {
                throw CancellationError()
            } catch where attempt < 2 {
                continue
            } catch {
                throw DiagnosticCaptureError.bluetoothBarrierTimedOut
            }
        }
        throw DiagnosticCaptureError.bluetoothBarrierTimedOut
    }

    private func waitForDiagnosticHello(
        nonce: UInt8,
        after epoch: UInt64,
        timeout: Duration
    ) async throws {
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: timeout)
        while clock.now < deadline {
            if DiagnosticHelloBarrier.isSatisfied(
                expectedNonce: nonce,
                after: epoch,
                currentEpoch: diagnosticHelloEpoch,
                lastNonce: diagnosticLastHelloNonce
            ) { return }
            try await Task.sleep(for: .milliseconds(100))
        }
        throw DiagnosticCaptureError.bluetoothBarrierTimedOut
    }

    private func anchorDiagnosticCapture(_ captureId: UInt32) {
        guard diagnosticCaptureId == captureId else { return }
        let now = diagnosticMonotonicMs
        diagnosticTrace.anchorCapture(id: captureId, nowMs: now)
        diagnosticCaptureTimeoutTask?.cancel()
        diagnosticCaptureTimeoutTask = Task { [weak self] in
            do {
                try await Task.sleep(for: .seconds(60))
            } catch {
                return
            }
            guard let self, diagnosticCaptureId == captureId else { return }
            diagnosticCounterCapturePhase = .after
            diagnosticCounterPages.removeAll(keepingCapacity: true)
            requestDiagnosticCounterPage(0)
            diagnosticCaptureId = nil
            diagnosticCaptureTimeoutTask = nil
        }
    }

    /// Establishes a BLE evidence barrier before BEGIN. Metadata and state are
    /// separate Agent Wire messages, so a proof requested while an ordinary
    /// update is still queued can legitimately observe a mixed generation.
    /// Waiting for the App queue, then sending both authoritative messages in
    /// order, makes the first State Proof describe the frozen capture input.
    private func synchronizeBluetoothForDiagnostic(
        _ snapshot: CodexMicroSnapshot,
        features: LightingFeatureFlags
    ) async throws {
        if let transmission = enhancedBluetoothTransmissionTask {
            await transmission.value
        }
        guard enhancedDeliveryTransport == .bluetooth,
              bluetoothEnhancedAvailable else {
            throw NuPhyHIDError.deviceNotConnected
        }
        let selectedKey = snapshot.selectedSlot.flatMap {
            $0 < enhancedActiveKeyCount && snapshot.slots[$0] != .unassigned ? $0 : nil
        }
        let metadata = try AgentWireMetadata(
            activeKeyCount: enhancedActiveKeyCount,
            slotLights: features.contains(.slotLights),
            statusBar: features.contains(.statusBar),
            taskSwitching: features.contains(.taskSwitching),
            selectedKey: selectedKey
        )
        let metadataSequence = recordDiagnosticPlan(
            kind: .metadata,
            reason: .connectionRecovery,
            snapshot: snapshot
        )
        try await keyboard.sendAgentMetadata(metadata, txSequence: metadataSequence)
        let snapshotSequence = recordDiagnosticPlan(
            kind: .recoverySnapshot,
            reason: .connectionRecovery,
            snapshot: snapshot
        )
        try await keyboard.sendAgentRecoverySnapshot(
            agentWireStates(snapshot), txSequence: snapshotSequence
        )
        for (key, state) in snapshot.slots.enumerated() {
            let event: AgentWireEvent? = switch state {
            case .complete: .complete
            case .error: .error
            default: nil
            }
            guard let event else { continue }
            let eventSequence = recordDiagnosticPlan(
                kind: .event,
                reason: .connectionRecovery,
                snapshot: snapshot
            )
            try await keyboard.sendAgentRecoveryEvent(
                keyIndex: key,
                event: event,
                txSequence: eventSequence
            )
        }
        lastAgentWireMetadata = metadata
        lastAgentWireSnapshot = snapshot
    }

    private func forceAuthoritativeEnhancedSnapshot() {
        guard enhancedKeyboardEnabled else { return }
        if enhancedDeliveryTransport == .bluetooth {
            lastAgentWireSnapshot = nil
            lastAgentWireMetadata = nil
        }
        sendEnhancedSnapshotIfPossible()
    }

    func captureDiagnosticSlot(_ slot: Int) {
        guard diagnosticSupported,
              diagnosticCaptureId != nil,
              diagnosticCounterCapturePhase == nil,
              (0..<AgentDiagnosticState.keyCount).contains(slot) else { return }
        diagnosticNonce = (diagnosticNonce &+ 1) & 0x7F
        diagnosticRequestedSlot = slot
        diagnosticRequestedNonce = diagnosticNonce
        diagnosticLatestStateProof = nil
        diagnosticLatestRenderProof = nil
        diagnosticVerdict = nil
        diagnosticObservedColor = nil
        if let snapshot = codexMicroSnapshot {
            recordDiagnosticSource(snapshot)
            diagnosticCapturedSourceEvent = diagnosticTrace.events.last
            recordDiagnosticNormalized(snapshot, features: currentDiagnosticFeatures)
            diagnosticCapturedSourceStates = snapshot.slots.map(DiagnosticSourceSlotState.init)
            diagnosticCapturedSourceGeneration = snapshot.generation
            diagnosticCapturedExpectedState = diagnosticExpectedState
        } else {
            // S0 and S1 are one frozen evidence pair. If the source vanished
            // before slot capture, never compare a current proof with stale
            // source or expected state from an earlier point in the session.
            diagnosticCapturedSourceEvent = nil
            diagnosticCapturedSourceStates = nil
            diagnosticCapturedSourceGeneration = nil
            diagnosticCapturedExpectedState = nil
        }
        if let baseline = diagnosticCapturedExpectedState {
            diagnosticInjectedPipelineEvidence = DiagnosticInjectedPipelineEvidence.make(
                fault: diagnosticActiveFaultInjection,
                slot: slot,
                baseline: baseline
            )
        } else {
            diagnosticInjectedPipelineEvidence = nil
        }
        let nonce = diagnosticNonce
        let txSequence = recordDiagnosticRequestPlan(wireNonce: nonce)
        if diagnosticActiveFaultInjection == .hidWriteFailure {
            let now = diagnosticMonotonicMs
            diagnosticTrace.append(DiagnosticEvent(
                appSessionId: diagnosticTrace.appSessionId,
                txSequence: txSequence,
                wireNonce: nonce,
                wallClock: Date(),
                monotonicMs: now,
                stage: .send,
                kind: .failure,
                rawByteCount: 0,
                succeeded: false,
                durationMs: 0,
                errorCode: .reportFailed,
                wireCapability: diagnosticWireCapability
            ), nowMs: now)
            updateDiagnosticVerdict()
            return
        }
        Task { [weak self] in
            guard let self else { return }
            do {
                switch diagnosticActiveFaultInjection {
                case .firmwareRetainsExpiredEvent:
                    try await sendDiagnosticRequest(
                        kind: .retainExpiredEvent,
                        option: slot,
                        nonce: Int(nonce),
                        txSequence: recordDiagnosticRequestPlan(wireNonce: nonce)
                    )
                case .rendererWrongColor:
                    try await sendDiagnosticRequest(
                        kind: .rendererWrongColor,
                        option: slot,
                        nonce: Int(nonce),
                        txSequence: recordDiagnosticRequestPlan(wireNonce: nonce)
                    )
                case .safePhase:
                    guard enhancedDeliveryTransport == .bluetooth,
                          diagnosticWireCapability == .safe5Bit else {
                        throw AgentWireEncodingError.faultRequiresSafeCapability
                    }
                    try await keyboard.injectAgentWireFault(.safePhase)
                default:
                    break
                }
                try await sendDiagnosticRequest(
                    kind: .capture,
                    option: slot,
                    nonce: Int(nonce),
                    txSequence: txSequence
                )
            } catch {
                diagnosticVerdict = .init(
                    code: .hidTransport,
                    confidence: .high,
                    firstMismatch: "hidWrite",
                    missingEvidence: ["firmwareStateProof", "renderProof"]
                )
            }
        }
    }

    func setDiagnosticFaultInjection(_ fault: DiagnosticFaultInjection) {
        guard diagnosticEngineeringFaultsEnabled,
              diagnosticCaptureId == nil,
              !diagnosticCounterCaptureInProgress else { return }
        diagnosticFaultInjection = fault
        UserDefaults.standard.set(fault.rawValue, forKey: Self.diagnosticFaultInjectionKey)
    }

    func markDiagnosticObservedPurple() {
        guard let slot = diagnosticRequestedSlot else { return }
        diagnosticObservedColor = .flashingPurple
        recordDiagnosticObservation(
            slot: slot, rgb: nil, flashingPurple: true, factoryEffect: false
        )
        updateDiagnosticVerdict()
    }

    func markDiagnosticObservedFactoryEffect() {
        guard let render = diagnosticLatestRenderProof, render.owner == .factory else { return }
        diagnosticObservedColor = .factoryEffect
        recordDiagnosticObservation(
            slot: render.slot, rgb: nil, flashingPurple: false, factoryEffect: true
        )
        updateDiagnosticVerdict()
    }

    func markDiagnosticObservedAsRendered() {
        guard let render = diagnosticLatestRenderProof else { return }
        diagnosticObservedColor = .rgb(render.rgbAfterScale)
        recordDiagnosticObservation(
            slot: render.slot,
            rgb: [render.rgbAfterScale.red, render.rgbAfterScale.green, render.rgbAfterScale.blue],
            flashingPurple: false,
            factoryEffect: false
        )
        updateDiagnosticVerdict()
    }

    private func recordDiagnosticObservation(
        slot: Int,
        rgb: [UInt8]?,
        flashingPurple: Bool,
        factoryEffect: Bool
    ) {
        let now = diagnosticMonotonicMs
        diagnosticTrace.append(DiagnosticEvent(
            appSessionId: diagnosticTrace.appSessionId,
            captureId: diagnosticLastCaptureId,
            wallClock: Date(),
            monotonicMs: now,
            stage: .output,
            kind: .observedOutput,
            observedSlot: slot,
            observedRGB: rgb,
            observedFlashingPurple: flashingPurple,
            observedFactoryEffect: factoryEffect
        ), nowMs: now)
    }

    private func recordDiagnosticConnection(
        _ transport: DiagnosticConnectionTransport,
        connected: Bool,
        failed: Bool = false
    ) {
        let now = diagnosticMonotonicMs
        diagnosticTrace.append(DiagnosticEvent(
            appSessionId: diagnosticTrace.appSessionId,
            wallClock: Date(),
            monotonicMs: now,
            stage: .connection,
            kind: failed ? .failure : (connected ? .connected : .disconnected),
            succeeded: failed ? false : connected,
            errorCode: failed ? .deviceNotConnected : nil,
            connectionTransport: transport
        ), nowMs: now)
    }

    func exportDiagnosticSupportPackage() {
        let appVersion = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "unknown"
        let appBuild = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "unknown"
        let appCommit = Bundle.main.object(forInfoDictionaryKey: "CFBundleGitCommit") as? String ?? "unknown"
        let connection = switch enhancedDeliveryTransport {
        case .bluetooth: "bluetooth"
        case .usb: "usb"
        case nil: "disconnected"
        }
        let package = DiagnosticSupportPackage(
            manifest: .init(
                createdAt: Date(),
                appSessionId: diagnosticTrace.appSessionId,
                captureId: diagnosticLastCaptureId,
                appBuild: "\(appVersion) (\(appBuild), \(appCommit))",
                firmwareBuildId: diagnosticCapturedFirmwareBuildId ?? diagnosticFirmwareBuildId,
                firmwareBootId: diagnosticCapturedFirmwareBootId ?? diagnosticFirmwareBootId,
                keyboardProductName: diagnosticCapturedKeyboardProductName ?? keyboardModel,
                connection: diagnosticCapturedConnection ?? connection,
                wireCapability: diagnosticCapturedWireCapability ?? diagnosticWireCapability,
                diagnosticSchema: diagnosticCapturedSchema ?? diagnosticSchema,
                faultInjection: diagnosticActiveFaultInjection
            ),
            trace: diagnosticTrace,
            sourceState: diagnosticCapturedSourceEvent,
            expectedState: diagnosticCapturedExpectedState,
            firmwareState: diagnosticLatestStateProof,
            renderProof: diagnosticLatestRenderProof,
            countersBefore: diagnosticCountersBefore,
            countersAfter: diagnosticCountersAfter,
            faultInjectionSlot: diagnosticRequestedSlot,
            injectedPipelineEvidence: diagnosticInjectedPipelineEvidence,
            verdict: diagnosticVerdict,
            systemLog: DiagnosticSystemLog.capture()
        )
        let panel = NSSavePanel()
        panel.title = "Export Nuphy Micro Diagnostics"
        panel.nameFieldStringValue = package.suggestedDirectoryName
        panel.canCreateDirectories = true
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            try package.write(to: url)
            diagnosticExportMessage = "Exported \(package.suggestedDirectoryName)"
        } catch {
            diagnosticExportMessage = error.localizedDescription
        }
    }

    private func updateEnhancedBattery(_ state: NuPhyBatteryState) {
        enhancedBatteryPercent = state.percent
        enhancedBatteryIsCharging = state.isCharging
        if enhancedBluetoothActiveAckPending,
           bluetoothV3BootID == nil,
           enhancedKeyboardEnabled,
           enhancedDeliveryTransport == .bluetooth {
            enhancedBluetoothActiveAckPending = false
            enhancedBluetoothAckTimeoutTask?.cancel()
            enhancedBluetoothAckTimeoutTask = nil
            enhancedKeyboardStatus = .active
            hidLogger.info(
                "Bluetooth enhanced handshake verified by battery telemetry: percent=\(state.percent), charging=\(state.isCharging)"
            )
        }
        codexMicro.updateDeviceStatus(
            batteryPercent: state.percent,
            isCharging: state.isCharging
        )
    }

    private func startSystemWakeMonitor() {
        systemWakeMonitor = SystemWakeMonitor { [weak self] in
            self?.rebuildHIDSessionAfterWake()
        }
    }

    private func rebuildHIDSessionAfterWake() {
        isDeliveryReady = false
        let now = diagnosticMonotonicMs
        diagnosticTrace.append(DiagnosticEvent(
            appSessionId: diagnosticTrace.appSessionId,
            wallClock: Date(),
            monotonicMs: now,
            stage: .connection,
            kind: .systemWake,
            succeeded: true
        ), nowMs: now)
        hidLogger.info("Mac woke from sleep; rebuilding the NuPhy HID session")
        enhancedKeyboard.refresh()
        Task {
            await keyboard.rebuildSession()
        }
    }

    private func startEnhancedKeyboardObservers() {
        enhancedConnectionTask = Task { [weak self] in
            guard let self else { return }
            for await state in enhancedKeyboard.connectionStates {
                guard !Task.isCancelled else { return }
                handleEnhancedConnection(state)
            }
        }
        enhancedInputTask = Task { [weak self] in
            guard let self else { return }
            for await input in enhancedKeyboard.inputs {
                guard !Task.isCancelled else { return }
                handleEnhancedInput(input)
            }
        }
    }

    private func handleEnhancedConnection(_ state: EnhancedNuPhyConnectionState) {
        resetBluetoothV3()
        switch state {
        case .disconnected:
            recordDiagnosticConnection(.usb, connected: false)
            enhancedBluetoothActiveAckPending = false
            lastBluetoothConfiguration = nil
            lastBluetoothAgentWireV2Configuration = nil
            bluetoothAgentWireV2Advertised = true
            bluetoothAgentWireV2Armed = false
            bluetoothAgentWireV2SnapshotSynced = false
            bluetoothAgentWireV2PendingProofs.removeAll(keepingCapacity: true)
            bluetoothAgentWireV2ProofDeadline = -.infinity
            bluetoothAgentWireV2ProofFailureCount = 0
            bluetoothAgentWireV2ForceWakeNextSnapshot = false
            lastBluetoothLightingSnapshot = nil
            lastBluetoothLightingFeatures = []
            enhancedDeviceReady = false
            usbLightingCapability = .legacyV2
            usbLightingDelivery = USBLightingDeliveryState()
            agentKeySupportedCount = CodexMicroSnapshot.slotCount
            enhancedDisableGeneration = nil
            // Callback order can race with the BLE ready callback. Invalidate
            // unconditionally so even a USB-removal callback observed after
            // BLE selection forces one harmless authoritative BLE resend.
            lastAgentWireSnapshot = nil
            lastAgentWireMetadata = nil
            if enhancedDeliveryTransport == .usb {
                // The USB mirror and Agent Wire share firmware state, but the
                // App's BLE caches only describe what it last sent over BLE.
                // A USB epoch may have changed or expired that state, so the
                // next BLE handoff must resend metadata and an authoritative
                // snapshot instead of trusting stale cache equality.
                endActiveDiagnosticSession(clearCapability: true)
                enhancedActiveGeneration = nil
                enhancedDeliveryTransport = nil
                enhancedHeartbeatTask?.cancel()
                enhancedHeartbeatTask = nil
            }
            enhancedKeyboardStatus = bluetoothEnhancedAvailable ? .ready : .unavailable
            sendEnhancedSnapshotIfPossible()
        case .probing:
            enhancedDeviceReady = false
            usbLightingCapability = .legacyV2
            usbLightingDelivery = USBLightingDeliveryState()
            agentKeySupportedCount = CodexMicroSnapshot.slotCount
            enhancedKeyboardStatus = .probing
        case .connected(_, let lighting):
            recordDiagnosticConnection(.usb, connected: true)
            enhancedDeviceReady = true
            usbLightingCapability = lighting
            usbLightingDelivery = USBLightingDeliveryState()
            agentKeySupportedCount = lighting.keyCount
            lastBluetoothConfiguration = nil
            lastBluetoothAgentWireV2Configuration = nil
            bluetoothAgentWireV2Advertised = true
            bluetoothAgentWireV2Armed = false
            bluetoothAgentWireV2SnapshotSynced = false
            bluetoothAgentWireV2PendingProofs.removeAll(keepingCapacity: true)
            bluetoothAgentWireV2ProofDeadline = -.infinity
            bluetoothAgentWireV2ProofFailureCount = 0
            bluetoothAgentWireV2ForceWakeNextSnapshot = false
            lastBluetoothLightingSnapshot = nil
            lastBluetoothLightingFeatures = []
            // Entering USB invalidates the semantic meaning of cached BLE
            // delivery state. Clearing it here also covers USB -> BLE changes
            // where the Raw HID removal callback arrives after BLE is ready.
            lastAgentWireSnapshot = nil
            lastAgentWireMetadata = nil
            enhancedDeliveryTransport = nil
            enhancedHeartbeatTask?.cancel()
            enhancedHeartbeatTask = nil
            enhancedKeyboardStatus = .ready
            sendEnhancedSnapshotIfPossible()
        case .incompatible:
            recordDiagnosticConnection(.usb, connected: false, failed: true)
            enhancedDeviceReady = false
            usbLightingCapability = .legacyV2
            usbLightingDelivery = USBLightingDeliveryState()
            agentKeySupportedCount = CodexMicroSnapshot.slotCount
            lastBluetoothConfiguration = nil
            lastBluetoothAgentWireV2Configuration = nil
            bluetoothAgentWireV2Advertised = true
            bluetoothAgentWireV2Armed = false
            bluetoothAgentWireV2SnapshotSynced = false
            bluetoothAgentWireV2PendingProofs.removeAll(keepingCapacity: true)
            bluetoothAgentWireV2ProofDeadline = -.infinity
            lastBluetoothLightingSnapshot = nil
            lastBluetoothLightingFeatures = []
            enhancedActiveGeneration = nil
            enhancedDisableGeneration = nil
            enhancedHeartbeatTask?.cancel()
            enhancedHeartbeatTask = nil
            enhancedKeyboardStatus = .incompatible
        }
    }

    private func handleEnhancedInput(_ input: EnhancedHIDInput) {
        switch input {
        case .capability(let diagnostics, _, _):
            // Connection events carry the negotiated lighting capability.
            // Do not let a delayed input from a removed device restore it.
            if let diagnostics {
                diagnosticSupported = diagnostics.schema >= AgentDiagnosticState.schema
                diagnosticSchema = diagnostics.schema
                diagnosticWireCapability = diagnostics.capability
                diagnosticFirmwareBootId = diagnostics.firmwareBootId
                diagnosticFirmwareBuildId = diagnostics.firmwareBuildId
                recordDiagnosticInbound(
                    kind: .hello,
                    firmwareBootId: diagnostics.firmwareBootId,
                    capability: diagnostics.capability
                )
            }
        case .acknowledgment(let generation, let protocolVersion, let battery):
            if let battery { updateEnhancedBattery(battery) }
            if generation == enhancedDisableGeneration,
               protocolVersion == usbLightingCapability.protocolVersion {
                enhancedDisableGeneration = nil
                enhancedKeyboardStatus = enhancedDeviceReady ? .ready : .unavailable
            } else if enhancedKeyboardEnabled,
               enhancedDeliveryTransport == .usb,
               generation == enhancedActiveGeneration,
               usbLightingDelivery.acknowledge(
                   generation: generation,
                   protocolVersion: protocolVersion,
                   at: ProcessInfo.processInfo.systemUptime
               ) {
                enhancedKeyboardStatus = .active
            }
        case .agentKey(let slot, let generation):
            guard enhancedKeyboardEnabled,
                  enhancedDeliveryTransport == .usb,
                  slot < agentKeySupportedCount,
                  generation == enhancedActiveGeneration else { return }
            routeAgentSelection(at: slot)
        case .diagnostic(let event):
            handleDiagnosticEvent(event)
        }
    }

    private func handleBluetoothAgentKey(_ slot: Int) {
        guard bluetoothV3BootID == nil else { return }
        guard enhancedKeyboardEnabled,
              enhancedDeliveryTransport == .bluetooth,
              enhancedActiveGeneration != nil,
              (0..<PhysicalAgentKeySnapshot.keyCount).contains(slot) else { return }
        routeAgentSelection(at: slot)
    }

    private func routeAgentSelection(at key: Int) {
        guard agentAllocation.slots.indices.contains(key),
              let assignment = agentAllocation.slots[key],
              let task = agentTasks.first(where: { $0.id == assignment.session.id.rawValue }) else {
            return
        }
        Task { [weak self] in
            guard let self else { return }
            do {
                try await agentCommandRouter.route(.select, to: task)
                agentAggregator.acknowledge(taskID: task.id)
                rebuildCanonicalAgentSnapshot()
            } catch AgentCommandRouterError.unsupported {
                hidLogger.debug(
                    "No control source for canonical task \(task.id, privacy: .private(mask: .hash))"
                )
            } catch {
                enhancedKeyboardStatus = .failed(error.localizedDescription)
            }
        }
    }

    private func handleBluetoothAcknowledgment(active: Bool) {
        guard bluetoothV3BootID == nil else { return }
        if active {
            guard enhancedKeyboardEnabled,
                  enhancedDeliveryTransport == .bluetooth else { return }
            // A byte equal to the ACK usage can occur coincidentally in an
            // unrelated HID input report. The enhanced firmware always follows
            // a real active ACK with four battery digits, so keep syncing until
            // that complete sequence proves the handshake is genuine.
            enhancedBluetoothActiveAckPending = true
            hidLogger.info("Bluetooth enhanced active ACK observed; awaiting battery proof")
        } else if !enhancedKeyboardEnabled || enhancedActiveGeneration == nil {
            enhancedBluetoothActiveAckPending = false
            enhancedBluetoothAckTimeoutTask?.cancel()
            enhancedBluetoothAckTimeoutTask = nil
            enhancedKeyboardStatus = bluetoothEnhancedAvailable ? .ready : .unavailable
        }
    }

    private func sendEnhancedSnapshotIfPossible(allowZeroBrightness: Bool = false) {
        guard enhancedKeyboardEnabled else { return }
        let usesPhysicalV3 = (enhancedDeviceReady &&
            usbLightingCapability.protocolVersion == LightingPacketV3.version) ||
            (!enhancedDeviceReady && bluetoothV3BootID != nil)
        // A managed row with no current tasks is still a valid v3 snapshot.
        // It remains non-actionable, but records the user's sparse ownership.
        let emptyLegacy = usesPhysicalV3 ? try? CodexMicroSnapshot(
            generation: 0,
            slots: Array(repeating: .unassigned, count: CodexMicroSnapshot.slotCount)
        ) : nil
        guard let sourceSnapshot = canonicalAgentSnapshot ?? emptyLegacy else { return }
        let hasVisibleActivity = usesPhysicalV3
            ? physicalAgentKeySnapshot?.states.contains { $0 != .unassigned && $0 != .idle } == true
            : sourceSnapshot.slots.contains { $0 != .unassigned && $0 != .idle }
        if enhancedDeviceReady,
           brightnessControl.codexPercent == 0, !hasVisibleActivity,
           !allowZeroBrightness {
            enhancedZeroBrightnessTask?.cancel()
            enhancedZeroBrightnessTask = Task { [weak self] in
                do {
                    try await Task.sleep(for: .milliseconds(500))
                } catch {
                    return
                }
                guard let self else { return }
                enhancedZeroBrightnessTask = nil
                sendEnhancedSnapshotIfPossible(allowZeroBrightness: true)
            }
            return
        }
        enhancedZeroBrightnessTask?.cancel()
        enhancedZeroBrightnessTask = nil
        let generation = nextEnhancedGeneration()
        let visibleSlots = sourceSnapshot.slots.enumerated().map { index, state in
            index < enhancedActiveKeyCount ? state : .unassigned
        }
        let selectedSlot = sourceSnapshot.selectedSlot.flatMap {
            $0 < enhancedActiveKeyCount && sourceSnapshot.slots[$0] != .unassigned ? $0 : nil
        }
        guard let snapshot = try? CodexMicroSnapshot(
            generation: generation,
            slots: visibleSlots,
            selectedSlot: selectedSlot
        ) else { return }

        var features: LightingFeatureFlags = []
        if enhancedSlotLightsEnabled { features.insert(.slotLights) }
        if enhancedStatusBarEnabled { features.insert(.statusBar) }
        if enhancedSlotLightsEnabled {
            features.insert(.taskSwitching)
        }
        recordDiagnosticNormalized(snapshot, features: features)
        if enhancedDeviceReady {
            sendUSBEnhancedSnapshot(snapshot, features: features)
        } else if bluetoothEnhancedAvailable {
            sendBluetoothEnhancedSnapshot(snapshot, features: features)
        }
    }

    private func sendUSBEnhancedSnapshot(
        _ snapshot: CodexMicroSnapshot,
        features: LightingFeatureFlags
    ) {
        guard usbLightingCapability.protocolVersion < LightingPacketV3.version ||
              physicalAgentKeySnapshot != nil else { return }
        // Keep the desired generation and supervisor even if the very first
        // write fails. The next tick retries a full snapshot until ACK proves it.
        enhancedActiveGeneration = snapshot.generation
        usbLightingDelivery.sentSnapshot(
            generation: snapshot.generation,
            protocolVersion: usbLightingCapability.protocolVersion
        )
        enhancedDeliveryTransport = .usb
        enhancedKeyboardStatus = .syncing
        startEnhancedHeartbeat()
        do {
            if usbLightingCapability.protocolVersion >= LightingPacketV3.version {
                guard let physical = physicalAgentKeySnapshot else { return }
                let versioned = try PhysicalAgentKeySnapshot(
                    generation: snapshot.generation,
                    managedMask: physical.managedMask,
                    states: physical.states,
                    selectedKey: physical.selectedKey
                )
                try enhancedKeyboard.send(try LightingPacketV3.snapshot(
                    versioned,
                    features: features,
                    brightnessLevel: enhancedBrightnessLevel(for: physical)
                ))
            } else {
                let packet = try LightingPacketV2.snapshot(
                    snapshot,
                    features: features,
                    brightnessLevel: enhancedBrightnessLevel(for: snapshot),
                    activeKeyCount: enhancedActiveKeyCount,
                    triggerKeyPosition: nil
                )
                try enhancedKeyboard.send(packet)
            }
        } catch {
            enhancedKeyboardStatus = .failed(error.localizedDescription)
        }
    }

    private func resetBluetoothV3() {
        if bluetoothV3BootID != nil {
            // A new HID epoch must send HELLO before v2 traffic. The device
            // may still own the previous v3 generation after a soft rebuild.
            bluetoothAgentWireV2Armed = false
            lastBluetoothAgentWireV2Configuration = nil
            bluetoothAgentWireV2PendingProofs.removeAll()
        }
        bluetoothV3BootID = nil
        bluetoothV3BuildID = nil
        bluetoothV3Delivery = BluetoothV3DeliveryState()
        bluetoothV3Events = BluetoothAgentKeyEventV3Filter()
        if !enhancedDeviceReady { agentKeySupportedCount = CodexMicroSnapshot.slotCount }
    }

    private func sendBluetoothV3Update(_ update: PendingBluetoothEnhancedUpdate) async throws {
        guard bluetoothEnhancedAvailable, let physical = update.physicalSnapshot else { return }
        let recovery = bluetoothV3Delivery.takeRecovery(at: ProcessInfo.processInfo.systemUptime)
        if recovery == .renegotiate {
            hidLogger.error("BLE v3 proof repeatedly timed out; rediscovering firmware session")
            resetBluetoothV3()
            invalidateBluetoothV2CommitProof()
            // Retain this update (including an empty physical row) through the
            // normal bootstrap. HELLO will enqueue the latest ten-key state.
            try await sendBluetoothAgentWireV2Update(update)
            return
        }
        let snapshot = try PhysicalAgentKeySnapshot(generation: update.snapshot.generation,
            managedMask: physical.managedMask, states: physical.states, selectedKey: physical.selectedKey)
        let packet = try LightingPacketV3.snapshot(snapshot, features: update.features,
            brightnessLevel: update.brightnessLevel, leaseSeconds: AgentWireV3Encoder.leaseSeconds)
        bluetoothV3Delivery.sending(packet, at: ProcessInfo.processInfo.systemUptime)
        enhancedKeyboardStatus = .syncing
        startEnhancedHeartbeat()
        let txSequence = diagnosticTrace.nextTxSequence()
        let now = diagnosticMonotonicMs
        diagnosticTrace.append(DiagnosticEvent(appSessionId: diagnosticTrace.appSessionId,
            txSequence: txSequence, wallClock: Date(), monotonicMs: now, stage: .plan,
            kind: recovery == nil ? .snapshot : .recoverySnapshot,
            reason: recovery == nil ? .stateChanged : .connectionRecovery, sourceGeneration: packet.generation,
            expectedDigest: String(format: "%04X", AgentWireV3Encoder.digest(packet)),
            selectedKey: packet.selectedKey), nowMs: now)
        try await keyboard.sendAgentWireV3(packet, txSequence: txSequence)
    }

    private func sendBluetoothEnhancedSnapshot(
        _ snapshot: CodexMicroSnapshot,
        features: LightingFeatureFlags
    ) {
        // REGRESSION GUARD: Codex auto-dim briefly reports zero even when the
        // Bluetooth task row must remain visible. BLE therefore uses the
        // user's persistent level. USB separately floors active tasks in
        // enhancedBrightnessLevel(for:). Do not unify these two call sites
        // without re-running the brightness/visibility device matrix.
        let brightnessLevel = brightnessControl.userProtocolLevel
        let configuration = BluetoothEnhancedConfiguration(
            brightnessLevel: brightnessLevel
        )
        let revision = bluetoothUpdateRevisions.enqueue()
        if bluetoothV3BootID != nil { enhancedKeyboardStatus = .syncing }
        enhancedActiveGeneration = snapshot.generation
        enhancedDeliveryTransport = .bluetooth
        hidLogger.info(
            "Queueing Bluetooth enhanced snapshot: generation=\(snapshot.generation), revision=\(revision), features=0x\(String(features.rawValue, radix: 16), privacy: .public), brightnessLevel=\(brightnessLevel)"
        )
        queueBluetoothUpdate(.init(
            physicalSnapshot: physicalAgentKeySnapshot,
            revision: revision,
            snapshot: snapshot,
            features: features,
            brightnessLevel: brightnessLevel,
            configuration: configuration,
            activeKeyCount: enhancedActiveKeyCount
        ))
    }

    private func enhancedBrightnessLevel(for snapshot: CodexMicroSnapshot) -> UInt8 {
        let hasVisibleActivity = snapshot.slots.contains {
            $0 != .unassigned && $0 != .idle
        }
        return brightnessControl.protocolLevel(
            keepingActiveSlotsVisible: hasVisibleActivity
        )
    }

    private func enhancedBrightnessLevel(for snapshot: PhysicalAgentKeySnapshot) -> UInt8 {
        let hasVisibleActivity = snapshot.states.contains {
            $0 != .unassigned && $0 != .idle
        }
        return brightnessControl.protocolLevel(
            keepingActiveSlotsVisible: hasVisibleActivity
        )
    }

    private func queueBluetoothUpdate(_ update: PendingBluetoothEnhancedUpdate) {
        pendingBluetoothUpdate = update
        guard enhancedBluetoothTransmissionTask == nil else { return }
        enhancedBluetoothTransmissionTask = Task { [weak self] in
            guard let self else { return }
            defer { enhancedBluetoothTransmissionTask = nil }
            while let update = pendingBluetoothUpdate {
                pendingBluetoothUpdate = nil
                do {
                    if bluetoothV3BootID != nil {
                        try await sendBluetoothV3Update(update)
                        startEnhancedHeartbeat()
                        continue
                    }
                    let diagnosticCaptureActive = diagnosticCaptureId != nil ||
                        diagnosticCounterCapturePhase != nil
                    let diagnosticAgentPathActive = lastAgentWireSnapshot != nil &&
                        diagnosticCaptureActive
                    /* A diagnostic barrier may temporarily use the legacy
                     * Agent Wire on this same LED channel. The normal BLE
                     * path must release that overlay even when brightness and
                     * configuration are unchanged; otherwise the heartbeat
                     * supervisor would keep sending legacy traffic after the
                     * six-state snapshot becomes authoritative. Keep the
                     * overlay only while an evidence capture explicitly owns
                     * the legacy channel. */
                    if lastAgentWireSnapshot != nil && !diagnosticAgentPathActive {
                        try await keyboard.sendAgentControl(.release)
                        lastAgentWireSnapshot = nil
                        lastAgentWireMetadata = nil
                    }

                    if diagnosticCaptureActive {
                        /* Agent Wire and the compact BLE codec both consume
                         * the same LED register. During a proof capture the
                         * legacy path owns that channel; do not clock even a
                         * compact configuration frame into it. The latest
                         * configuration and six-state snapshot are replayed
                         * after END releases the diagnostic barrier. */
                        if diagnosticAgentPathActive {
                            let metadata = try AgentWireMetadata(
                                activeKeyCount: update.activeKeyCount,
                                slotLights: update.features.contains(.slotLights),
                                statusBar: update.features.contains(.statusBar),
                                taskSwitching: update.features.contains(.taskSwitching),
                                selectedKey: update.snapshot.selectedSlot.flatMap {
                                    $0 < update.activeKeyCount &&
                                        update.snapshot.slots[$0] != .unassigned ? $0 : nil
                                }
                            )
                            if metadata != lastAgentWireMetadata {
                                let txSequence = recordDiagnosticPlan(
                                    kind: .metadata,
                                    reason: .featureChanged,
                                    snapshot: update.snapshot
                                )
                                try await keyboard.sendAgentMetadata(
                                    metadata, txSequence: txSequence
                                )
                                lastAgentWireMetadata = metadata
                            }
                            try await sendAgentWireUpdate(update.snapshot)
                        }
                        startEnhancedHeartbeat()
                        continue
                    }

                    try await sendBluetoothAgentWireV2Update(update)
                    /* v2 is the sole Bluetooth production protocol. HELLO is
                     * sent immediately for every new App/HID epoch, so a stale
                     * owner from a process that died before RELEASE cannot
                     * deadlock capability discovery. */
                    startEnhancedHeartbeat()
                } catch {
                    enhancedKeyboardStatus = .failed(error.localizedDescription)
                    if !Task.isCancelled {
                        /* Preserve the newest update and invalidate any proof
                         * staged for a write that failed before reaching the
                         * receiver. The same transmission task retries it
                         * after a short backoff; this avoids a dead supervisor
                         * without spinning on a permanently broken HID path. */
                        bluetoothV2Recovery.beginSoftRecovery()
                        if bluetoothV3BootID != nil { resetBluetoothV3() }
                        // A newer desired mapping may have arrived during the
                        // failed await. Never replace it with this stale retry.
                        if pendingBluetoothUpdate == nil { pendingBluetoothUpdate = update }
                        try? await Task.sleep(for: .milliseconds(250))
                        if !bluetoothEnhancedAvailable { return }
                    } else {
                        pendingBluetoothUpdate = nil
                    }
                }
            }
        }
    }

    /// Sends the sole Bluetooth production protocol. A configuration is sent
    /// once per armed session; ordinary one-slot changes are a committed delta,
    /// while selected/reordered snapshots remain atomic across all six slots.
    private func sendBluetoothAgentWireV2Update(
        _ update: PendingBluetoothEnhancedUpdate
    ) async throws {
        guard bluetoothV3BootID == nil else { return }
        if !bluetoothAgentWireV2Armed {
            bluetoothV2Recovery.beginHardNegotiation()
            let helloSequence = recordDiagnosticPlan(
                kind: .hello,
                reason: .connectionRecovery,
                snapshot: update.snapshot
            )
            try await keyboard.sendAgentWireV2Hello(txSequence: helloSequence)
            bluetoothAgentWireV2Armed = true
            lastBluetoothAgentWireV2Configuration = nil
        }

        let configuration = try AgentWireV2Configuration(
            activeKeyCount: update.activeKeyCount,
            features: update.features,
            brightnessLevel: update.brightnessLevel
        )
        let previousConfiguration = lastBluetoothAgentWireV2Configuration
        let configurationChanged = configuration != previousConfiguration
        if configurationChanged {
            /* Firmware coalesces low-rate receipts. Keep only the newest
             * configuration expectation for the same reason snapshot proofs
             * are coalesced below. */
            bluetoothAgentWireV2PendingProofs.removeAll {
                $0.kind == AgentWireV2CommitKind.configuration
            }
            let proof = BluetoothV2CommitProof(
                kind: AgentWireV2CommitKind.configuration,
                digest: AgentWireV2Encoder.configurationDigest(configuration),
                minimumCommitSequence: diagnosticFirmwareCommitSequence,
                snapshot: nil
            )
            bluetoothAgentWireV2PendingProofs.append(proof)
            bluetoothAgentWireV2ProofDeadline =
                ProcessInfo.processInfo.systemUptime + Self.bluetoothV2ProofTimeout
            let configurationSequence = recordDiagnosticPlan(
                kind: .metadata,
                reason: .featureChanged,
                snapshot: update.snapshot
            )
            try await keyboard.sendAgentWireV2Configuration(
                activeKeyCount: configuration.activeKeyCount,
                features: configuration.features,
                brightnessLevel: configuration.brightnessLevel,
                txSequence: configurationSequence
            )
            lastBluetoothAgentWireV2Configuration = configuration
        }

        /* A newer snapshot may have arrived while the comparatively slow
         * configuration frame was in flight. Do not send an older state delta
         * or snapshot after it; the coalesced outer loop will immediately send
         * the newest revision with the same configuration ordering. */
        guard bluetoothUpdateRevisions.isCurrent(update.revision) else { return }
        /* BEGIN may establish the legacy diagnostic owner while the v2
         * configuration write is in flight. Respect that barrier before
         * clocking any state payload into the shared LED register. */
        guard diagnosticCaptureId == nil,
              diagnosticCounterCapturePhase == nil else { return }

        let previous = lastBluetoothLightingSnapshot
        let shouldSnapshot = agentWireV2NeedsSnapshot(
            previous: previous,
            current: update.snapshot,
            previousConfiguration: previousConfiguration,
            currentConfiguration: configuration,
            snapshotSynced: bluetoothAgentWireV2SnapshotSynced
        )

        if shouldSnapshot {
            /* REGRESSION GUARD: a receiver may commit several authoritative snapshots while
             * their low-rate descriptor receipts are draining. Only the
             * newest snapshot remains meaningful; retaining every superseded
             * proof would make a valid latest receipt look like a missing
             * receipt and force an unnecessary recovery. Configuration proofs
             * are coalesced at enqueue and are subsumed by a matching snapshot
             * receipt because that digest includes the complete configuration. */
            bluetoothAgentWireV2PendingProofs.removeAll {
                $0.kind == AgentWireV2CommitKind.snapshot
            }
            let proof = BluetoothV2CommitProof(
                kind: AgentWireV2CommitKind.snapshot,
                digest: AgentWireV2Encoder.stateDigest(
                    snapshot: update.snapshot, configuration: configuration
                ),
                minimumCommitSequence: diagnosticFirmwareCommitSequence,
                snapshot: update.snapshot
            )
            bluetoothAgentWireV2PendingProofs.append(proof)
            bluetoothAgentWireV2ProofDeadline =
                ProcessInfo.processInfo.systemUptime + Self.bluetoothV2ProofTimeout
            let forceWake = bluetoothAgentWireV2ForceWakeNextSnapshot
            bluetoothAgentWireV2ForceWakeNextSnapshot = false
            let snapshotSequence = recordDiagnosticPlan(
                kind: forceWake
                    ? .recoverySnapshot : .snapshot,
                reason: forceWake
                    ? .periodicRecovery : .initialSync,
                snapshot: update.snapshot
            )
            if forceWake {
                try await keyboard.sendAgentWireV2RecoverySnapshot(
                    update.snapshot, txSequence: snapshotSequence
                )
            } else {
                try await keyboard.sendAgentWireV2Snapshot(
                    update.snapshot, txSequence: snapshotSequence
                )
            }
        } else if let previous {
            for (slot, state) in update.snapshot.slots.enumerated()
            where state != previous.slots[slot] {
                let deltaSequence = recordDiagnosticPlan(
                    kind: .delta,
                    reason: .stateChanged,
                    snapshot: update.snapshot
                )
                try await keyboard.sendAgentWireV2Delta(
                    slot: slot, state: state, txSequence: deltaSequence
                )
            }
        }
        /* A SetReport succeeding is not a device-side commit. Snapshot
         * authority is set only by a matching firmware receipt (kind + digest
         * + a newer commit sequence); deltas remain intentionally ACK-free and
         * are corrected by an authoritative recovery after a real failure. */
        if shouldSnapshot {
            bluetoothAgentWireV2SnapshotSynced = false
        }
        lastBluetoothLightingSnapshot = update.snapshot
        lastBluetoothLightingFeatures = update.features
        lastBluetoothConfiguration = update.configuration
        hidLogger.info(
            "Sent Agent Wire v2 Bluetooth update: generation=\(update.snapshot.generation), snapshot=\(shouldSnapshot)"
        )
    }

    private func sendAgentWireUpdate(_ snapshot: CodexMicroSnapshot) async throws {
        let states = agentWireStates(snapshot)
        if let previous = lastAgentWireSnapshot {
            let previousStates = agentWireStates(previous)
            let requiresAuthoritativeSnapshot =
                agentWireNeedsAuthoritativeSnapshot(previous: previous, current: snapshot)
            if requiresAuthoritativeSnapshot {
                /* A lost working -> off delta leaves the firmware's old blue
                 * state behind. Complete/Error are persistent task states, so
                 * a slot move or terminal -> idle transition must also clear
                 * the old event even though both projected legacy states are
                 * off. Make terminal changes authoritative and bootstrap-safe;
                 * ordinary active-state changes continue to use deltas. */
                let txSequence = recordDiagnosticPlan(
                    kind: .recoverySnapshot,
                    reason: .terminalClear,
                    snapshot: snapshot
                )
                try await keyboard.sendAgentRecoverySnapshot(states, txSequence: txSequence)
                hidLogger.info(
                    "Sent authoritative Agent wire terminal snapshot: generation=\(snapshot.generation)"
                )
            } else {
                for key in states.indices where states[key] != previousStates[key] {
                    let txSequence = recordDiagnosticPlan(
                        kind: .delta,
                        reason: .stateChanged,
                        snapshot: snapshot
                    )
                    try await keyboard.sendAgentDelta(
                        keyIndex: key, state: states[key], txSequence: txSequence
                    )
                }
                hidLogger.info("Sent Agent wire delta update: generation=\(snapshot.generation)")
            }
            for key in snapshot.slots.indices where snapshot.slots[key] != previous.slots[key] {
                switch snapshot.slots[key] {
                case .complete:
                    hidLogger.info(
                        "Sending Agent completion event: key=\(key + 1), generation=\(snapshot.generation)"
                    )
                    let txSequence = recordDiagnosticPlan(
                        kind: .event,
                        reason: .transientEvent,
                        snapshot: snapshot
                    )
                    try await keyboard.sendAgentRecoveryEvent(
                        keyIndex: key, event: .complete, txSequence: txSequence
                    )
                case .error:
                    hidLogger.info(
                        "Sending Agent error event: key=\(key + 1), generation=\(snapshot.generation)"
                    )
                    let txSequence = recordDiagnosticPlan(
                        kind: .event,
                        reason: .transientEvent,
                        snapshot: snapshot
                    )
                    try await keyboard.sendAgentRecoveryEvent(
                        keyIndex: key, event: .error, txSequence: txSequence
                    )
                default:
                    break
                }
            }
        } else {
            let txSequence = recordDiagnosticPlan(
                kind: .snapshot, reason: .initialSync, snapshot: snapshot
            )
            try await keyboard.sendAgentSnapshot(states, txSequence: txSequence)
            for key in snapshot.slots.indices {
                if snapshot.slots[key] == .complete {
                    hidLogger.info(
                        "Sending initial Agent completion event: key=\(key + 1), generation=\(snapshot.generation)"
                    )
                    let eventSequence = recordDiagnosticPlan(
                        kind: .event,
                        reason: .transientEvent,
                        snapshot: snapshot
                    )
                    try await keyboard.sendAgentRecoveryEvent(
                        keyIndex: key, event: .complete, txSequence: eventSequence
                    )
                } else if snapshot.slots[key] == .error {
                    hidLogger.info(
                        "Sending initial Agent error event: key=\(key + 1), generation=\(snapshot.generation)"
                    )
                    let eventSequence = recordDiagnosticPlan(
                        kind: .event,
                        reason: .transientEvent,
                        snapshot: snapshot
                    )
                    try await keyboard.sendAgentRecoveryEvent(
                        keyIndex: key, event: .error, txSequence: eventSequence
                    )
                }
            }
            hidLogger.info("Sent atomic Agent wire snapshot: generation=\(snapshot.generation)")
        }
        lastAgentWireSnapshot = snapshot
    }

    private func agentWireStates(_ snapshot: CodexMicroSnapshot) -> [AgentWireState] {
        snapshot.slots.map { slot in
            switch slot {
            case .thinking: .working
            case .requiresInput: .waiting
            case .error: .attention
            default: .off
            }
        } + Array(repeating: .off, count: AgentWireEncoder.keyCount - snapshot.slots.count)
    }

    private func recordDiagnosticSource(
        _ snapshot: CodexMicroSnapshot?,
        isReplay: Bool? = nil
    ) {
        let now = diagnosticMonotonicMs
        let replay = isReplay ?? codexMicroSnapshotIsReplay
        diagnosticTrace.append(DiagnosticEvent(
            appSessionId: diagnosticTrace.appSessionId,
            wallClock: Date(),
            monotonicMs: now,
            stage: .source,
            kind: snapshot == nil ? .sourceCleared : .sourceSnapshot,
            reason: snapshot == nil ? .sourceDisconnected
                : (replay ? .replayFixture : .sourceChanged),
            sourceGeneration: snapshot?.generation,
            sourceStates: snapshot?.slots.map(DiagnosticSourceSlotState.init),
            selectedKey: snapshot?.selectedSlot
        ), nowMs: now)
    }

    private func recordDiagnosticNormalized(
        _ snapshot: CodexMicroSnapshot,
        features: LightingFeatureFlags
    ) {
        guard let expected = diagnosticState(snapshot, features: features) else { return }
        diagnosticExpectedState = expected
        let now = diagnosticMonotonicMs
        diagnosticTrace.append(DiagnosticEvent(
            appSessionId: diagnosticTrace.appSessionId,
            wallClock: Date(),
            monotonicMs: now,
            stage: .normalize,
            kind: .normalizedSnapshot,
            reason: .sourceChanged,
            sourceGeneration: snapshot.generation,
            expectedDigest: expected.stateDigestHex,
            states: expected.states,
            eventTypes: expected.events,
            activeKeyCount: expected.activeKeyCount,
            features: expected.features.rawValue,
            selectedKey: expected.selectedKey,
            wireCapability: expected.wireCapability
        ), nowMs: now)
    }

    private func recordDiagnosticPlan(
        kind: DiagnosticKind,
        reason: DiagnosticReason,
        snapshot: CodexMicroSnapshot
    ) -> UInt32 {
        let now = diagnosticMonotonicMs
        let sequence = diagnosticTrace.nextTxSequence()
        let features = currentDiagnosticFeatures
        let expected = diagnosticState(snapshot, features: features)
        diagnosticTrace.append(DiagnosticEvent(
            appSessionId: diagnosticTrace.appSessionId,
            txSequence: sequence,
            wallClock: Date(),
            monotonicMs: now,
            stage: .plan,
            kind: kind,
            reason: reason,
            sourceGeneration: snapshot.generation,
            expectedDigest: expected?.stateDigestHex,
            states: expected?.states,
            eventTypes: expected?.events,
            activeKeyCount: expected?.activeKeyCount,
            features: expected?.features.rawValue,
            selectedKey: expected?.selectedKey,
            wireCapability: expected?.wireCapability
        ), nowMs: now)
        return sequence
    }

    private func recordDiagnosticTransmission(_ transmission: AgentWireTransmission) {
        let now = diagnosticMonotonicMs
        let kind: DiagnosticKind = switch transmission.operation {
        case .snapshot: .snapshot
        case .recoverySnapshot: .recoverySnapshot
        case .delta: .delta
        case .event, .recoveryEvent: .event
        case .control: .heartbeat
        case .metadata: .metadata
        case .diagnosticRequest: .diagnosticRequest
        case .v2Hello: .hello
        case .v2Snapshot: .snapshot
        case .v2RecoverySnapshot: .recoverySnapshot
        case .v2Delta: .delta
        case .v2Configuration: .bluetoothConfiguration
        case .v2Control: .heartbeat
        case .v3Snapshot: .snapshot
        case .v3Heartbeat: .heartbeat
        case .v3Release: .release
        }
        let capability: AgentDiagnosticWireCapability = switch transmission.capability {
        case .full8Bit: .full8Bit
        case .safe5Bit: .safe5Bit
        }
        let errorCode = transmission.error.map { error -> DiagnosticErrorCode in
            switch error {
            case .permissionDenied: .permissionDenied
            case .managerOpenFailed: .managerOpenFailed
            case .deviceNotConnected: .deviceNotConnected
            case .reportFailed: .reportFailed
            case .encodingFailed: .encodingFailed
            case .unknown: .unknown
            }
        }
        diagnosticTrace.append(DiagnosticEvent(
            appSessionId: diagnosticTrace.appSessionId,
            txSequence: transmission.txSequence,
            wallClock: Date(),
            monotonicMs: now,
            stage: .encode,
            kind: kind,
            logicalCodes: transmission.logicalCodes,
            rawBytes: transmission.rawBytes,
            rawByteCount: transmission.rawBytes.count,
            wireCapability: capability
        ), nowMs: now)
        diagnosticTrace.append(DiagnosticEvent(
            appSessionId: diagnosticTrace.appSessionId,
            txSequence: transmission.txSequence,
            wallClock: Date(),
            monotonicMs: now,
            stage: .send,
            kind: transmission.succeeded ? kind : .failure,
            rawByteCount: transmission.rawBytes.count,
            succeeded: transmission.succeeded,
            durationMs: transmission.durationMs,
            errorCode: errorCode,
            wireCapability: capability
        ), nowMs: now)
    }

    private func recordDiagnosticRequestPlan(wireNonce: UInt8) -> UInt32 {
        let now = diagnosticMonotonicMs
        let sequence = diagnosticTrace.nextTxSequence()
        diagnosticTrace.append(DiagnosticEvent(
            appSessionId: diagnosticTrace.appSessionId,
            txSequence: sequence,
            wireNonce: wireNonce,
            wallClock: Date(),
            monotonicMs: now,
            stage: .plan,
            kind: .diagnosticRequest
        ), nowMs: now)
        return sequence
    }

    private func handleBluetoothV2CommitReceipt(_ receipt: AgentDiagnosticCommitReceipt) {
        guard receipt.kind == AgentWireV2CommitKind.configuration ||
              receipt.kind == AgentWireV2CommitKind.snapshot else {
            return
        }
        guard let index = bluetoothAgentWireV2PendingProofs.firstIndex(where: { proof in
            proof.kind == receipt.kind && proof.digest == receipt.stateDigest &&
                agentWireCommitSequenceIsNewer(
                    receipt.commitSequence, than: proof.minimumCommitSequence
                )
        }) else {
            hidLogger.info(
                "Ignoring unmatched Agent Wire v2 commit receipt: kind=\(receipt.kind), seq=\(receipt.commitSequence), digest=\(String(format: "%04X", receipt.stateDigest), privacy: .public)"
            )
            return
        }
        let proof = bluetoothAgentWireV2PendingProofs.remove(at: index)
        if proof.kind == AgentWireV2CommitKind.snapshot {
            /* The snapshot digest covers the installed configuration as well
             * as selection and all six slots. A matching committed snapshot
             * therefore also proves its prerequisite configuration, even if
             * that lower-priority receipt was coalesced by firmware. */
            if agentWireV2CommitReceiptSubsumesConfiguration(proof.kind) {
                bluetoothAgentWireV2PendingProofs.removeAll {
                    $0.kind == AgentWireV2CommitKind.configuration
                }
            }
            bluetoothAgentWireV2SnapshotSynced =
                !bluetoothAgentWireV2PendingProofs.contains {
                    $0.kind == AgentWireV2CommitKind.snapshot
                }
            if bluetoothAgentWireV2SnapshotSynced {
                enhancedKeyboardStatus = .active
                bluetoothAgentWireV2ProofFailureCount = 0
                bluetoothAgentWireV2ForceWakeNextSnapshot = false
                bluetoothV2Recovery.acceptLatestSnapshotReceipt()
            }
        }
        if bluetoothAgentWireV2PendingProofs.isEmpty {
            bluetoothAgentWireV2ProofDeadline = -.infinity
        }
        hidLogger.info(
            "Agent Wire v2 commit proof accepted: kind=\(receipt.kind), seq=\(receipt.commitSequence), digest=\(String(format: "%04X", receipt.stateDigest), privacy: .public)"
        )
        startEnhancedHeartbeat()
    }

    private func handleDiagnosticEvent(_ event: AgentDiagnosticDecodeEvent) {
        switch event {
        case .legacy:
            return
        case .rejected(let error):
            let code: DiagnosticErrorCode = switch error {
            case .invalidCRC: .diagnosticInvalidCRC
            case .timedOut: .diagnosticTimedOut
            case .interrupted: .diagnosticInterrupted
            default: .diagnosticInvalidFrame
            }
            let now = diagnosticMonotonicMs
            diagnosticTrace.append(DiagnosticEvent(
                appSessionId: diagnosticTrace.appSessionId,
                wallClock: Date(),
                monotonicMs: now,
                stage: .acknowledgment,
                kind: .failure,
                succeeded: false,
                errorCode: code
            ), nowMs: now)
            hidLogger.error(
                "Diagnostic response rejected: \(String(describing: error), privacy: .public)"
            )
        case .frame(let frame):
            do {
                switch frame.type {
                case .hello:
                    let hello = try AgentDiagnosticHello(frame: frame)
                    diagnosticHelloEpoch &+= 1
                    diagnosticLastHelloNonce = frame.nonce
                    diagnosticSupported = hello.schema >= AgentDiagnosticState.schema &&
                        hello.supportsDiagnostics
                    diagnosticSchema = hello.schema
                    diagnosticWireCapability = hello.capability
                    diagnosticFirmwareBootId = hello.firmwareBootId
                    diagnosticFirmwareBuildId = hello.firmwareBuildId
                    if enhancedDeliveryTransport == .bluetooth {
                        if hello.supportsAgentWireV3 && bluetoothEnhancedAvailable && !enhancedDeviceReady &&
                            diagnosticCaptureId == nil && diagnosticCounterCapturePhase == nil {
                            let changed = bluetoothV3BootID != hello.firmwareBootId || bluetoothV3BuildID != hello.firmwareBuildId
                            if changed {
                                resetBluetoothV3()
                                bluetoothV3BootID = hello.firmwareBootId
                                bluetoothV3BuildID = hello.firmwareBuildId
                                agentKeySupportedCount = 10
                                bluetoothAgentWireV2PendingProofs.removeAll()
                                bluetoothAgentWireV2SnapshotSynced = false
                                enhancedBluetoothAckTimeoutTask?.cancel()
                                enhancedBluetoothAckTimeoutTask = nil
                                sendEnhancedSnapshotIfPossible()
                            }
                            recordDiagnosticInbound(kind: .hello, wireNonce: frame.nonce,
                                firmwareBootId: hello.firmwareBootId, capability: hello.capability)
                            return
                        }
                        if bluetoothV3BootID != nil { resetBluetoothV3() }
                        let identity = BluetoothFirmwareIdentity(
                            bootId: hello.firmwareBootId,
                            buildId: hello.firmwareBuildId,
                            capability: hello.capability,
                            supportsAgentWireV2: hello.supportsAgentWireV2
                        )
                        let action = bluetoothV2Recovery.receiveHello(
                            identity: identity,
                            sessionArmed: bluetoothAgentWireV2Armed
                        )
                        bluetoothAgentWireV2Advertised = true
                        if hello.supportsAgentWireV2 && action == .hardNegotiate {
                            invalidateBluetoothV2CommitProof()
                            /* The compact snapshot that elicited this HELLO
                             * was the compatibility bootstrap. Re-send the
                             * current state through Agent Wire v2 now so the
                             * next ordinary slot transition is a delta rather
                             * than another multi-second compact frame. */
                            sendEnhancedSnapshotIfPossible()
                        } else if action == .capabilityEvidence {
                            hidLogger.info(
                                "Observed Agent Wire v2 capability HELLO: hidEpoch=\(self.bluetoothV2Recovery.hostHIDEpoch), helloCount=\(self.bluetoothV2Recovery.helloCount), coalescedCount=\(self.bluetoothV2Recovery.coalescedHelloCount), boot=\(hello.firmwareBootId), build=\(String(format: "%08X", hello.firmwareBuildId), privacy: .public)"
                            )
                        }
                    }
                    recordDiagnosticInbound(
                        kind: .hello,
                        wireNonce: frame.nonce,
                        firmwareBootId: hello.firmwareBootId,
                        capability: hello.capability
                    )
                case .commitReceipt:
                    let receipt = try AgentDiagnosticCommitReceipt(frame: frame)
                    diagnosticFirmwareCommitSequence = receipt.commitSequence
                    diagnosticFirmwareDigest = String(format: "%04X", receipt.stateDigest)
                    if enhancedDeliveryTransport == .bluetooth {
                        if bluetoothV3BootID != nil {
                            if bluetoothV3Delivery.acknowledge(receipt, at: ProcessInfo.processInfo.systemUptime),
                               bluetoothV3Delivery.packet?.generation == enhancedActiveGeneration {
                                enhancedKeyboardStatus = .active
                            }
                        } else { handleBluetoothV2CommitReceipt(receipt) }
                    }
                    recordDiagnosticInbound(
                        kind: .commitReceipt,
                        wireNonce: frame.nonce,
                        commitSequence: receipt.commitSequence,
                        actualDigest: receipt.stateDigest
                    )
                case .stateProof:
                    if let requestedNonce = diagnosticRequestedNonce,
                       frame.nonce != requestedNonce { return }
                    let proof = try AgentDiagnosticStateProof(frame: frame)
                    diagnosticLatestStateProof = proof
                    diagnosticFirmwareCommitSequence = proof.commitSequence
                    diagnosticFirmwareDigest = proof.v2StateDigest.map {
                        String(format: "%04X", $0)
                    } ?? proof.state.stateDigestHex
                    recordDiagnosticInbound(
                        kind: .stateProof,
                        wireNonce: frame.nonce,
                        commitSequence: proof.commitSequence,
                        actualDigest: proof.state.stateDigest,
                        capability: proof.state.wireCapability
                    )
                    updateDiagnosticVerdict()
                    if diagnosticCounterCapturePhase == .before,
                       diagnosticExpectedCounterPage == nil,
                       diagnosticCountersBefore == nil {
                        requestDiagnosticCounterPage(0)
                    }
                case .renderProof:
                    if let requestedNonce = diagnosticRequestedNonce,
                       frame.nonce != requestedNonce { return }
                    diagnosticLatestRenderProof = try AgentDiagnosticRenderProof(frame: frame)
                    recordDiagnosticInbound(kind: .renderProof, wireNonce: frame.nonce)
                    updateDiagnosticVerdict()
                case .counters:
                    let page = try AgentDiagnosticCounterPage(frame: frame)
                    recordDiagnosticInbound(kind: .counters, wireNonce: frame.nonce)
                    handleDiagnosticCounterPage(page)
                case .agentKeyV3:
                    guard enhancedKeyboardEnabled, enhancedDeliveryTransport == .bluetooth,
                          bluetoothEnhancedAvailable, let boot = bluetoothV3BootID else { return }
                    let keyEvent = try BluetoothAgentKeyEventV3(frame: frame)
                    guard keyEvent.generation == enhancedActiveGeneration else { return }
                    if bluetoothV3Events.accept(keyEvent, negotiated: true, firmwareBootID: boot,
                        provenSnapshot: bluetoothV3Delivery.provenSnapshot(at: ProcessInfo.processInfo.systemUptime),
                        taskSwitching: bluetoothV3Delivery.packet?.features.contains(.taskSwitching) == true) {
                        routeAgentSelection(at: keyEvent.key)
                    }
                case .traceChunk:
                    return
                }
            } catch {
                hidLogger.error(
                    "Diagnostic payload rejected: \(String(describing: error), privacy: .public)"
                )
            }
        }
    }

    private func recordDiagnosticInbound(
        kind: DiagnosticKind,
        wireNonce: UInt8? = nil,
        firmwareBootId: UInt16? = nil,
        commitSequence: UInt32? = nil,
        actualDigest: UInt16? = nil,
        capability: AgentDiagnosticWireCapability? = nil
    ) {
        let now = diagnosticMonotonicMs
        diagnosticTrace.append(DiagnosticEvent(
            appSessionId: diagnosticTrace.appSessionId,
            wireNonce: wireNonce,
            wallClock: Date(),
            monotonicMs: now,
            stage: .acknowledgment,
            kind: kind,
            wireCapability: capability,
            firmwareBootId: firmwareBootId,
            firmwareCommitSequence: commitSequence,
            actualDigest: actualDigest.map { String(format: "%04X", $0) }
        ), nowMs: now)
    }

    private func updateDiagnosticVerdict() {
        guard let slot = diagnosticRequestedSlot else { return }
        let evidence = DiagnosticPipelineEvidenceBuilder.build(
            trace: diagnosticTrace,
            captureId: diagnosticLastCaptureId,
            injected: diagnosticInjectedPipelineEvidence,
            normalized: diagnosticCapturedExpectedState,
            firmware: diagnosticLatestStateProof,
            render: diagnosticLatestRenderProof,
            countersBefore: diagnosticCountersBefore,
            countersAfter: diagnosticCountersAfter,
            observed: diagnosticObservedColor
        )
        diagnosticVerdict = DiagnosticVerdictEngine.evaluate(slot: slot, evidence: evidence)
    }

    private func sendDiagnosticRequest(
        kind: AgentDiagnosticRequestKind,
        option: Int,
        nonce: Int,
        txSequence: UInt32?
    ) async throws {
        switch enhancedDeliveryTransport {
        case .usb:
            try enhancedKeyboard.sendAgentDiagnosticRequest(
                kind: kind, option: option, nonce: nonce
            )
        case .bluetooth:
            try await keyboard.sendAgentDiagnosticRequest(
                kind: kind, option: option, nonce: nonce, txSequence: txSequence
            )
        case nil:
            throw EnhancedNuPhyHIDError.deviceNotConnected
        }
    }

    private func requestDiagnosticCounterPage(_ page: UInt8, retry: Bool = false) {
        guard diagnosticSupported, page <= diagnosticCounterPageLimit else { return }
        diagnosticExpectedCounterPage = page
        if page == 0 && !retry {
            diagnosticNonce = (diagnosticNonce &+ 1) & 0x7F
            diagnosticCounterSeriesNonce = diagnosticNonce
        }
        guard let nonce = diagnosticCounterSeriesNonce else { return }
        diagnosticExpectedCounterNonce = nonce
        let txSequence = recordDiagnosticRequestPlan(wireNonce: nonce)
        Task { [weak self] in
            guard let self else { return }
            do {
                try await sendDiagnosticRequest(
                    kind: .counters,
                    option: Int(page),
                    nonce: Int(nonce),
                    txSequence: txSequence
                )
            } catch {
                diagnosticExpectedCounterPage = nil
                diagnosticExpectedCounterNonce = nil
                hidLogger.error(
                    "Could not request diagnostic counters page \(page): \(String(describing: error), privacy: .public)"
                )
            }
        }
        diagnosticCounterTimeoutTask?.cancel()
        diagnosticCounterTimeoutTask = Task { [weak self] in
            do {
                try await Task.sleep(for: Self.diagnosticCounterPageTimeout)
            } catch {
                return
            }
            guard let self,
                  diagnosticExpectedCounterPage == page,
                  diagnosticExpectedCounterNonce == nonce else { return }
            if diagnosticCounterRetryCount < 2 {
                diagnosticCounterRetryCount += 1
                requestDiagnosticCounterPage(page, retry: true)
            } else {
                diagnosticCounterCapturePhase = nil
                diagnosticExpectedCounterPage = nil
                diagnosticExpectedCounterNonce = nil
                diagnosticCounterSeriesNonce = nil
                diagnosticCounterPages.removeAll(keepingCapacity: true)
                if diagnosticRequestedSlot != nil, diagnosticVerdict == nil {
                    diagnosticVerdict = .init(
                        code: .insufficientEvidence,
                        confidence: .low,
                        firstMismatch: "counterTimeout",
                        missingEvidence: ["completeCounterSnapshot"]
                    )
                }
            }
        }
    }

    private func handleDiagnosticCounterPage(_ page: AgentDiagnosticCounterPage) {
        guard page.page == diagnosticExpectedCounterPage,
              page.nonce == diagnosticExpectedCounterNonce else {
            hidLogger.error(
                "Ignoring out-of-order diagnostic counters page=\(page.page) expected=\(String(describing: self.diagnosticExpectedCounterPage), privacy: .public)"
            )
            return
        }
        diagnosticCounterPages[page.page] = page
        diagnosticCounterTimeoutTask?.cancel()
        diagnosticCounterTimeoutTask = nil
        diagnosticCounterRetryCount = 0
        diagnosticExpectedCounterPage = nil
        diagnosticExpectedCounterNonce = nil
        if page.page < diagnosticCounterPageLimit {
            requestDiagnosticCounterPage(page.page + 1)
            return
        }
        let completedPhase = diagnosticCounterCapturePhase
        do {
            let counters = try AgentDiagnosticCounters(pages: diagnosticCounterPages)
            switch diagnosticCounterCapturePhase {
            case .before: diagnosticCountersBefore = counters
            case .after: diagnosticCountersAfter = counters
            case nil: break
            }
        } catch {
            hidLogger.error(
                "Could not assemble diagnostic counters: \(String(describing: error), privacy: .public)"
            )
        }
        // Parser attribution depends on the before/after classified reject
        // delta. Re-evaluate as soon as the final page completes; otherwise
        // the UI and exported verdict remain stuck at the earlier proof-only
        // result even though the support package contains decisive counters.
        updateDiagnosticVerdict()
        diagnosticCounterSeriesNonce = nil
        diagnosticCounterPages.removeAll(keepingCapacity: true)
        if completedPhase == .before,
           let captureId = diagnosticCaptureId,
           let beginNonce = diagnosticRequestedNonce {
            let txSequence = recordDiagnosticRequestPlan(wireNonce: beginNonce)
            Task { [weak self] in
                guard let self else { return }
                do {
                    try await sendDiagnosticRequest(
                        kind: .begin,
                        option: 0,
                        nonce: Int(beginNonce),
                        txSequence: txSequence
                    )
                    guard diagnosticCaptureId == captureId else { return }
                    diagnosticCounterCapturePhase = nil
                    anchorDiagnosticCapture(captureId)
                } catch {
                    diagnosticCounterCapturePhase = nil
                    diagnosticCaptureId = nil
                    diagnosticTrace.cancelCapture(id: captureId)
                    diagnosticVerdict = .init(
                        code: .hidTransport,
                        confidence: .high,
                        firstMismatch: "diagnosticWindowBeginHIDWrite",
                        missingEvidence: ["renderProof", "countersAfter"]
                    )
                    hidLogger.error(
                        "Could not arm diagnostic evidence window: \(String(describing: error), privacy: .public)"
                    )
                }
            }
        } else {
            diagnosticCounterCapturePhase = nil
        }
        if completedPhase == .after {
            let nonce = Int(diagnosticNonce & 0x7F)
            Task { [weak self] in
                guard let self else { return }
                try? await self.sendDiagnosticRequest(
                    kind: .end, option: 0, nonce: nonce, txSequence: nil
                )
                guard enhancedDeliveryTransport == .bluetooth else { return }
                /* END switches the firmware out of diagnostic mode. Release
                 * only a legacy diagnostic owner, but never trust the old v2
                 * armed/synced cache after a minute-long evidence window: a
                 * delayed or lost heartbeat may already have expired firmware
                 * authority. Re-arm with a proof-gated HELLO/config/snapshot so
                 * App and firmware cannot disagree about takeover ownership. */
                if !diagnosticV2SessionPreserved {
                    try? await keyboard.sendAgentControl(.release)
                    lastAgentWireSnapshot = nil
                    lastAgentWireMetadata = nil
                }
                diagnosticV2SessionPreserved = false
                if bluetoothAgentWireV2Advertised {
                    invalidateBluetoothV2CommitProof()
                    queueBluetoothV2Recovery()
                } else {
                    sendEnhancedSnapshotIfPossible()
                }
                startEnhancedHeartbeat()
            }
        }
    }

    private func endActiveDiagnosticSession(clearCapability: Bool) {
        diagnosticCaptureId = nil
        diagnosticCaptureTimeoutTask?.cancel()
        diagnosticCaptureTimeoutTask = nil
        diagnosticCounterCapturePhase = nil
        diagnosticCounterPages.removeAll(keepingCapacity: true)
        diagnosticExpectedCounterPage = nil
        diagnosticExpectedCounterNonce = nil
        diagnosticCounterSeriesNonce = nil
        diagnosticCounterRetryCount = 0
        diagnosticCounterTimeoutTask?.cancel()
        diagnosticCounterTimeoutTask = nil
        if clearCapability {
            diagnosticSupported = false
            diagnosticSchema = nil
            diagnosticWireCapability = nil
            diagnosticFirmwareBootId = nil
            diagnosticFirmwareBuildId = nil
        }
    }

    private func diagnosticState(
        _ snapshot: CodexMicroSnapshot,
        features: LightingFeatureFlags
    ) -> AgentDiagnosticState? {
        let states = agentWireStates(snapshot).map { state in
            AgentDiagnosticSlotState(rawValue: state.rawValue) ?? .off
        }
        let sourceEvents: [AgentDiagnosticEventType?] = snapshot.slots.map { state in
            switch state {
            case .complete: .complete
            case .error: .error
            default: nil
            }
        }
        let events = sourceEvents + Array(
            repeating: nil,
            count: AgentDiagnosticState.keyCount - sourceEvents.count
        )
        var diagnosticFeatures: AgentDiagnosticFeatureFlags = []
        if features.contains(.slotLights) { diagnosticFeatures.insert(.slotLights) }
        if features.contains(.statusBar) { diagnosticFeatures.insert(.statusBar) }
        if features.contains(.taskSwitching) { diagnosticFeatures.insert(.taskSwitching) }
        let capability: AgentDiagnosticWireCapability
        if enhancedDeliveryTransport == .usb ||
            (enhancedDeliveryTransport == nil && enhancedDeviceReady) {
            capability = .auto
        } else {
            capability = switch NuPhyHIDTransport.configuredAgentWireCapability {
            case .full8Bit: .full8Bit
            case .safe5Bit: .safe5Bit
            }
        }
        return try? AgentDiagnosticState(
            states: states,
            activeKeyCount: enhancedActiveKeyCount,
            features: diagnosticFeatures,
            selectedKey: snapshot.selectedSlot.flatMap {
                $0 < enhancedActiveKeyCount && snapshot.slots[$0] != .unassigned ? $0 : nil
            },
            events: events,
            synced: true,
            wireCapability: capability
        )
    }

    private var currentDiagnosticFeatures: LightingFeatureFlags {
        var features: LightingFeatureFlags = []
        if enhancedSlotLightsEnabled { features.insert(.slotLights) }
        if enhancedStatusBarEnabled { features.insert(.statusBar) }
        if enhancedSlotLightsEnabled { features.insert(.taskSwitching) }
        return features
    }

    private var diagnosticMonotonicMs: UInt64 {
        UInt64(ProcessInfo.processInfo.systemUptime * 1_000)
    }

    private func clearEnhancedLightingIfNeeded() {
        enhancedZeroBrightnessTask?.cancel()
        enhancedZeroBrightnessTask = nil
        enhancedHeartbeatTask?.cancel()
        enhancedHeartbeatTask = nil
        guard enhancedKeyboardEnabled, enhancedActiveGeneration != nil else {
            enhancedActiveGeneration = nil
            return
        }
        if enhancedDeliveryTransport == .usb, enhancedDeviceReady {
            let generation = nextEnhancedGeneration()
            if usbLightingCapability.protocolVersion >= LightingPacketV3.version {
                if let packet = try? LightingPacketV3.disable(generation: generation) {
                    try? enhancedKeyboard.send(packet)
                }
            } else if let packet = try? LightingPacketV2.disable(generation: generation) {
                try? enhancedKeyboard.send(packet)
            }
        } else if enhancedDeliveryTransport == .bluetooth, bluetoothEnhancedAvailable {
            sendBluetoothDisable()
        }
        enhancedActiveGeneration = nil
        enhancedKeyboardStatus = .ready
    }

    private func startBluetoothAcknowledgmentTimeout() {
        enhancedBluetoothAckTimeoutTask?.cancel()
        enhancedBluetoothAckTimeoutTask = Task { [weak self] in
            do {
                // A configuration, metadata, snapshot and the firmware's
                // keyboard-input proof all share the relatively slow BLE
                // path. The first proof may only arrive after a recovery
                // snapshot, so a two-second deadline reports compatible
                // firmware as incompatible before it can answer.
                try await Task.sleep(for: .seconds(35))
            } catch {
                return
            }
            guard let self else { return }
            let action = BluetoothHandshakeTimeoutAction.resolve(
                enhancedEnabled: enhancedKeyboardEnabled,
                bluetoothTransportActive: enhancedDeliveryTransport == .bluetooth,
                status: enhancedKeyboardStatus
            )
            guard action == .rebuildHIDSession else { return }
            enhancedBluetoothAckTimeoutTask = nil
            enhancedBluetoothActiveAckPending = false
            enhancedHeartbeatTask?.cancel()
            enhancedHeartbeatTask = nil
            pendingBluetoothUpdate = nil
            enhancedBluetoothTransmissionTask?.cancel()
            enhancedBluetoothTransmissionTask = nil
            isDeliveryReady = false
            invalidateBluetoothDeliveryForHardNegotiation()
            enhancedKeyboardStatus = .syncing
            hidLogger.error(
                "Bluetooth enhanced handshake produced no firmware proof; rebuilding the HID session before replay"
            )
            await keyboard.rebuildSession()
        }
    }

    private func bluetoothV2CommitProofHasExpired() -> Bool {
        !bluetoothAgentWireV2PendingProofs.isEmpty &&
            ProcessInfo.processInfo.systemUptime >= bluetoothAgentWireV2ProofDeadline
    }

    /// Drop only the host-side v2 negotiation/commit state. The latest desired
    /// snapshot is retained so the next queue pass can replay a fresh HELLO,
    /// configuration, and authoritative snapshot instead of falling back to a
    /// legacy frame that could paint stale LEDs.
    private func invalidateBluetoothV2CommitProof() {
        bluetoothV2Recovery.beginHardNegotiation()
        bluetoothAgentWireV2Armed = false
        bluetoothAgentWireV2SnapshotSynced = false
        lastBluetoothAgentWireV2Configuration = nil
        bluetoothAgentWireV2PendingProofs.removeAll(keepingCapacity: true)
        bluetoothAgentWireV2ProofDeadline = -.infinity
        bluetoothAgentWireV2ProofFailureCount = 0
        bluetoothAgentWireV2ForceWakeNextSnapshot = false
        enhancedKeyboardStatus = .syncing
    }

    /// Retry the latest authoritative state without discarding the negotiated
    /// session. The firmware may already have committed it; keeping HELLO out
    /// of the soft path preserves both its rendered state and animation phase.
    private func prepareBluetoothV2SnapshotRetry(forceWake: Bool) {
        bluetoothAgentWireV2SnapshotSynced = false
        bluetoothAgentWireV2PendingProofs.removeAll {
            $0.kind == AgentWireV2CommitKind.snapshot
        }
        if bluetoothAgentWireV2PendingProofs.isEmpty {
            bluetoothAgentWireV2ProofDeadline = -.infinity
        }
        bluetoothAgentWireV2ForceWakeNextSnapshot = forceWake
        enhancedKeyboardStatus = .syncing
    }

    private func queueBluetoothV2Recovery() {
        guard bluetoothAgentWireV2Advertised,
              let snapshot = lastBluetoothLightingSnapshot,
              enhancedKeyboardEnabled,
              enhancedDeliveryTransport == .bluetooth else { return }
        let brightnessLevel = lastBluetoothAgentWireV2Configuration?.brightnessLevel
            ?? brightnessControl.userProtocolLevel
        let configuration = BluetoothEnhancedConfiguration(brightnessLevel: brightnessLevel)
        let revision = bluetoothUpdateRevisions.enqueue()
        enhancedActiveGeneration = snapshot.generation
        queueBluetoothUpdate(.init(
            revision: revision,
            snapshot: snapshot,
            features: lastBluetoothLightingFeatures,
            brightnessLevel: brightnessLevel,
            configuration: configuration,
            activeKeyCount: enhancedActiveKeyCount
        ))
    }

    private func startEnhancedHeartbeat() {
        /* State-only generation updates can arrive more frequently than the
         * BLE heartbeat interval. Restarting the task for every update starves
         * the heartbeat forever and lets the firmware's five-second takeover
         * lease expire even though the App is active. */
        guard enhancedHeartbeatTask == nil else { return }
        enhancedHeartbeatSupervisorGeneration &+= 1
        let supervisorGeneration = enhancedHeartbeatSupervisorGeneration
        enhancedHeartbeatTask = Task { [weak self] in
            defer {
                if let self,
                   self.enhancedHeartbeatSupervisorGeneration == supervisorGeneration {
                    self.enhancedHeartbeatTask = nil
                }
            }
            var recoveryPolicy = AgentHeartbeatRecoveryPolicy()
            while !Task.isCancelled {
                guard let self, enhancedKeyboardEnabled,
                      let transport = enhancedDeliveryTransport else { return }
                do {
                    try await Task.sleep(for: .seconds(transport == .usb ? 2 : 3))
                } catch {
                    return
                }
                guard enhancedKeyboardEnabled,
                      let generation = enhancedActiveGeneration,
                      transport == enhancedDeliveryTransport else { return }
                do {
                    switch transport {
                    case .usb:
                        guard enhancedDeviceReady else { return }
                        if usbLightingDelivery.needsSnapshot(at: ProcessInfo.processInfo.systemUptime) {
                            sendEnhancedSnapshotIfPossible(allowZeroBrightness: true)
                            continue
                        }
                        if usbLightingCapability.protocolVersion >= LightingPacketV3.version {
                            try enhancedKeyboard.send(try LightingPacketV3.heartbeat(
                                generation: generation
                            ))
                        } else {
                            try enhancedKeyboard.send(try LightingPacketV2.heartbeat(
                                generation: generation
                            ))
                        }
                    case .bluetooth:
                        /* The HID transport can briefly enter recovering while
                         * rebuilding the same Bluetooth session. Keep the
                         * supervisor alive; the ready callback will replay the
                         * snapshot and this loop will resume lease renewal. */
                        guard bluetoothEnhancedAvailable else {
                            recoveryPolicy.recordFailure()
                            continue
                        }
                        if bluetoothV3BootID != nil {
                            if enhancedBluetoothTransmissionTask != nil || pendingBluetoothUpdate != nil { continue }
                            if bluetoothV3Delivery.needsRecovery(at: ProcessInfo.processInfo.systemUptime) {
                                sendEnhancedSnapshotIfPossible()
                            } else if let packet = bluetoothV3Delivery.packet {
                                try await keyboard.sendAgentWireV3(try LightingPacketV3.heartbeat(
                                    generation: packet.generation, leaseSeconds: AgentWireV3Encoder.leaseSeconds))
                            }
                            continue
                        }
                        // v2's heartbeat is a small Agent Wire frame. Recover
                        // its full snapshot before the firmware TTL.
                        let stateUpdateInFlight = enhancedBluetoothTransmissionTask != nil ||
                            pendingBluetoothUpdate != nil
                        if bluetoothAgentWireV2Advertised,
                           bluetoothV2CommitProofHasExpired(),
                           !stateUpdateInFlight {
                            let action = bluetoothV2ProofRecoveryAction(
                                failureCount: bluetoothAgentWireV2ProofFailureCount
                            )
                            bluetoothAgentWireV2ProofFailureCount += 1
                            switch action {
                            case .snapshot:
                                hidLogger.error(
                                    "Agent Wire v2 commit proof timed out; retrying snapshot without renegotiation"
                                )
                                prepareBluetoothV2SnapshotRetry(forceWake: false)
                            case .wakeAndSnapshot:
                                hidLogger.error(
                                    "Agent Wire v2 commit proof timed out again; waking parser and retrying snapshot"
                                )
                                prepareBluetoothV2SnapshotRetry(forceWake: true)
                            case .renegotiate:
                                hidLogger.error(
                                    "Agent Wire v2 commit proof repeatedly timed out; renegotiating session"
                                )
                                invalidateBluetoothV2CommitProof()
                            }
                            queueBluetoothV2Recovery()
                            continue
                        }
                        let requiresRecovery = bluetoothAgentWireV2Advertised
                            ? recoveryPolicy.takeRecoveryIfRequired()
                            : recoveryPolicy.nextSendRequiresRecovery(
                                periodicInterval: enhancedKeyboardStatus == .syncing ? 3 : 10
                            )
                        let diagnosticCaptureActive = diagnosticCaptureId != nil ||
                            diagnosticCounterCapturePhase != nil
                        if BluetoothDiagnosticHeartbeatPolicy.shouldSendV2Heartbeat(
                            diagnosticCaptureActive: diagnosticCaptureActive,
                            diagnosticV2SessionPreserved: diagnosticV2SessionPreserved,
                            v2Advertised: bluetoothAgentWireV2Advertised,
                            v2Armed: bluetoothAgentWireV2Armed,
                            hasSnapshot: lastBluetoothLightingSnapshot != nil
                        ) {
                            if requiresRecovery && !stateUpdateInFlight {
                                /* Transport failure is a soft epoch. Preserve
                                 * armed/configuration state and claim its sole
                                 * LONG WAKE + latest authoritative snapshot. */
                                if bluetoothV2Recovery.claimSoftReplay() {
                                    prepareBluetoothV2SnapshotRetry(forceWake: true)
                                    sendEnhancedSnapshotIfPossible()
                                    continue
                                }
                            } else {
                                try await keyboard.sendAgentWireV2Control(.heartbeat)
                                hidLogger.info("Sent Agent Wire v2 heartbeat")
                            }
                        } else if let agentSnapshot = lastAgentWireSnapshot,
                           diagnosticCaptureActive {
                            if requiresRecovery && !stateUpdateInFlight {
                                try await keyboard.sendAgentRecoverySnapshot(
                                    agentWireStates(agentSnapshot)
                                )
                                /* A recovery snapshot intentionally clears the
                                 * legacy event overlay. Replay persistent
                                 * terminal states so diagnostic sessions (and
                                 * older Agent Wire peers) do not lose Complete
                                 * during periodic correction. */
                                for (key, state) in agentSnapshot.slots.enumerated()
                                where state == .complete || state == .error {
                                    try await keyboard.sendAgentRecoveryEvent(
                                        keyIndex: key,
                                        event: state == .complete ? .complete : .error
                                    )
                                }
                                hidLogger.info("Sent periodic Agent wire recovery snapshot")
                            } else {
                                try await keyboard.sendAgentControl(.heartbeat)
                                hidLogger.info("Sent Agent wire heartbeat")
                            }
                        } else if lastAgentWireSnapshot != nil {
                            /* A failed/expired diagnostic session can leave
                             * the App cache behind even though its capture
                             * flag is gone. Release that legacy diagnostic
                             * owner, then re-arm the sole v2 production path. */
                            try await keyboard.sendAgentControl(.release)
                            lastAgentWireSnapshot = nil
                            lastAgentWireMetadata = nil
                            if !stateUpdateInFlight {
                                invalidateBluetoothV2CommitProof()
                                queueBluetoothV2Recovery()
                            }
                        } else if diagnosticCaptureActive {
                            /* The BLE diagnostic barrier is still being
                             * established. Do not clock a compact marker into
                             * the same register before the Agent owner is
                             * installed. */
                            hidLogger.info("Skipped Bluetooth heartbeat while diagnostic barrier is active")
                        } else if !stateUpdateInFlight,
                                  lastBluetoothLightingSnapshot != nil,
                                  enhancedDeliveryTransport == .bluetooth {
                            invalidateBluetoothV2CommitProof()
                            queueBluetoothV2Recovery()
                        }
                    }
                } catch {
                    /* One transient SetReport failure must not permanently
                     * kill the lease supervisor. Retry on the next cadence and
                     * make that retry a LONG WAKE + full snapshot so it can
                     * recover even if the firmware already returned to slow
                     * polling or lost an earlier semantic packet. */
                    recoveryPolicy.recordFailure()
                    if bluetoothV3BootID != nil { bluetoothV3Delivery.requireRecovery() }
                    bluetoothV2Recovery.beginSoftRecovery()
                    enhancedKeyboardStatus = .failed(error.localizedDescription)
                    hidLogger.error(
                        "Enhanced heartbeat failed; scheduling authoritative soft recovery: epoch=\(self.bluetoothV2Recovery.hostHIDEpoch), error=\(error.localizedDescription, privacy: .public)"
                    )
                }
            }
        }
    }

    private func disableEnhancedKeyboard(
        sendPacket: Bool,
        reason: EnhancedKeyboardDisableReason
    ) {
        enhancedZeroBrightnessTask?.cancel()
        enhancedZeroBrightnessTask = nil
        enhancedHeartbeatTask?.cancel()
        enhancedHeartbeatTask = nil
        pendingBluetoothUpdate = nil
        enhancedBluetoothAckTimeoutTask?.cancel()
        enhancedBluetoothAckTimeoutTask = nil
        enhancedBluetoothActiveAckPending = false
        enhancedBluetoothTransmissionTask?.cancel()
        enhancedBluetoothTransmissionTask = nil
        if sendPacket, enhancedDeliveryTransport == .usb, enhancedDeviceReady {
            let generation = nextEnhancedGeneration()
            do {
                if usbLightingCapability.protocolVersion >= LightingPacketV3.version {
                    try enhancedKeyboard.send(try LightingPacketV3.disable(generation: generation))
                } else {
                    try enhancedKeyboard.send(try LightingPacketV2.disable(generation: generation))
                }
                enhancedDisableGeneration = generation
                enhancedKeyboardStatus = .syncing
            } catch {
                enhancedKeyboardStatus = .failed(error.localizedDescription)
            }
        } else if sendPacket, enhancedDeliveryTransport == .bluetooth,
                  bluetoothEnhancedAvailable {
            sendBluetoothDisable()
        }
        enhancedActiveGeneration = nil
        enhancedDeliveryTransport = nil
        lastBluetoothConfiguration = nil
        lastBluetoothAgentWireV2Configuration = nil
        bluetoothAgentWireV2Advertised = true
        bluetoothAgentWireV2Armed = false
        bluetoothAgentWireV2SnapshotSynced = false
        lastBluetoothLightingSnapshot = nil
        lastBluetoothLightingFeatures = []
        bluetoothAgentWireV2PendingProofs.removeAll(keepingCapacity: true)
        bluetoothAgentWireV2ProofDeadline = -.infinity
        bluetoothAgentWireV2ProofFailureCount = 0
        bluetoothAgentWireV2ForceWakeNextSnapshot = false
        lastAgentWireSnapshot = nil
        lastAgentWireMetadata = nil
        enhancedKeyboardEnabled = false
        if reason.persistsDisabledPreference {
            UserDefaults.standard.set(false, forKey: Self.enhancedEnabledKey)
        }
        if enhancedDisableGeneration == nil {
            enhancedKeyboardStatus = enhancedDeviceReady || bluetoothEnhancedAvailable
                ? .ready : .unavailable
        }
    }

    private func nextEnhancedGeneration() -> UInt32 {
        enhancedGeneration &+= 1
        return enhancedGeneration
    }

    /// Explicit hard escalation only. Ordinary HID rebuilding must use the
    /// soft epoch above and preserve firmware ownership/configuration/proofs.
    private func invalidateBluetoothDeliveryForHardNegotiation() {
        guard enhancedDeliveryTransport == .bluetooth else { return }
        bluetoothV2Recovery.beginHardNegotiation()
        lastBluetoothConfiguration = nil
        lastBluetoothAgentWireV2Configuration = nil
        bluetoothAgentWireV2Advertised = true
        bluetoothAgentWireV2Armed = false
        bluetoothAgentWireV2SnapshotSynced = false
        lastBluetoothLightingSnapshot = nil
        lastBluetoothLightingFeatures = []
        bluetoothAgentWireV2PendingProofs.removeAll(keepingCapacity: true)
        bluetoothAgentWireV2ProofDeadline = -.infinity
        bluetoothAgentWireV2ProofFailureCount = 0
        bluetoothAgentWireV2ForceWakeNextSnapshot = false
        lastAgentWireSnapshot = nil
        lastAgentWireMetadata = nil
        enhancedBluetoothActiveAckPending = false
        enhancedBluetoothAckTimeoutTask?.cancel()
        enhancedBluetoothAckTimeoutTask = nil
    }

    private var bluetoothEnhancedAvailable: Bool {
        isConnected && isDeliveryReady &&
            (keyboardModel?.localizedCaseInsensitiveContains("Air60 V2") ?? false)
    }

    private func sendBluetoothDisable() {
        pendingBluetoothUpdate = nil
        let useV3 = bluetoothV3BootID != nil
        let releaseGeneration = nextEnhancedGeneration()
        bluetoothV3Delivery = BluetoothV3DeliveryState()
        enhancedKeyboardStatus = .syncing
        /* Release using the negotiated protocol; legacy cleanup stays v2-only. */
        bluetoothAgentWireV2Advertised = true
        bluetoothAgentWireV2Armed = false
        bluetoothAgentWireV2SnapshotSynced = false
        lastBluetoothAgentWireV2Configuration = nil
        bluetoothAgentWireV2PendingProofs.removeAll(keepingCapacity: true)
        bluetoothAgentWireV2ProofDeadline = -.infinity
        bluetoothAgentWireV2ProofFailureCount = 0
        bluetoothAgentWireV2ForceWakeNextSnapshot = false
        lastBluetoothLightingSnapshot = nil
        lastBluetoothLightingFeatures = []
        lastAgentWireSnapshot = nil
        lastAgentWireMetadata = nil
        Task { [weak self] in
            guard let self else { return }
            do {
                if useV3 {
                    try await keyboard.sendAgentWireV3(try LightingPacketV3.disable(generation: releaseGeneration))
                    enhancedKeyboardStatus = bluetoothEnhancedAvailable ? .ready : .unavailable
                    return
                }
                try await keyboard.sendAgentWireV2Control(.release)
                /* Also clear a legacy diagnostic owner, if an interrupted
                 * evidence capture left one behind. */
                try? await keyboard.sendAgentControl(.release)
                try await keyboard.send(.idle)
                if enhancedKeyboardStatus == .syncing {
                    enhancedKeyboardStatus = bluetoothEnhancedAvailable ? .ready : .unavailable
                }
            } catch {
                enhancedKeyboardStatus = .failed(error.localizedDescription)
            }
        }
    }

    private func handleKeyboardConnection(_ state: NuPhyHIDConnectionState) {
        switch state {
        case .connected(_, .ready): break
        default: resetBluetoothV3()
        }
        hidAccessState = NuPhyHIDTransport.accessState
        switch state {
        case .disconnected:
            recordDiagnosticConnection(.bluetooth, connected: false)
            if enhancedDeliveryTransport != .usb {
                endActiveDiagnosticSession(clearCapability: true)
            }
            if enhancedDeliveryTransport == .bluetooth {
                bluetoothV2Recovery.beginSoftRecovery()
            }
            enhancedBluetoothActiveAckPending = false
            isConnected = false
            isDeliveryReady = false
            keyboardModel = nil
            keyboardError = NuPhyHIDError.deviceNotConnected.localizedDescription
            if enhancedDeliveryTransport == .bluetooth {
                enhancedKeyboardStatus = enhancedDeviceReady ? .ready : .unavailable
            }

        case .connected(let productName, .recovering(let error)):
            keyboardModel = productName
            isConnected = true
            isDeliveryReady = false
            keyboardError = error.localizedDescription
            if enhancedDeliveryTransport == .bluetooth {
                bluetoothV2Recovery.beginSoftRecovery()
            }

        case .connected(let productName, .rebuilding):
            keyboardModel = productName
            isConnected = true
            isDeliveryReady = false
            keyboardError = nil
            if enhancedDeliveryTransport == .bluetooth {
                bluetoothV2Recovery.beginSoftRecovery()
            }

        case .connected(let productName, .ready):
            recordDiagnosticConnection(.bluetooth, connected: true)
            let shouldReplayState = !isDeliveryReady
            keyboardModel = productName
            isConnected = true
            isDeliveryReady = true
            keyboardError = nil
            if shouldReplayState {
                if enhancedDeliveryTransport == .bluetooth,
                   bluetoothV2Recovery.claimSoftReplay() {
                    prepareBluetoothV2SnapshotRetry(forceWake: true)
                    hidLogger.info(
                        "NuPhy Bluetooth HID recovery ready: epoch=\(self.bluetoothV2Recovery.hostHIDEpoch), type=soft, replayCount=\(self.bluetoothV2Recovery.softReplayCount)"
                    )
                } else {
                    hidLogger.info("NuPhy Bluetooth keyboard HID session is ready")
                }
            }
            sendEnhancedSnapshotIfPossible()
            if shouldReplayState && enhancedKeyboardEnabled && !enhancedDeviceReady && canonicalAgentSnapshot == nil {
                enhancedDeliveryTransport = .bluetooth
                Task { [weak self] in try? await self?.keyboard.sendAgentWireV2Hello() }
            }

        case .unavailable(let error):
            recordDiagnosticConnection(.bluetooth, connected: false, failed: true)
            if enhancedDeliveryTransport == .bluetooth {
                bluetoothV2Recovery.beginSoftRecovery()
            }
            isConnected = false
            isDeliveryReady = false
            keyboardModel = nil
            keyboardError = error == .permissionDenied ? nil : error.localizedDescription
        }
    }

}

struct AgentCommandDeliveryState {
    private var lastDeliveredCommand: AgentLightCommand?
    private var canAttemptDelivery = true

    func shouldSend(_ command: AgentLightCommand) -> Bool {
        canAttemptDelivery && command != lastDeliveredCommand
    }

    mutating func markDelivered(_ command: AgentLightCommand) {
        lastDeliveredCommand = command
        canAttemptDelivery = true
    }

    mutating func markFailed() {
        lastDeliveredCommand = nil
        canAttemptDelivery = false
    }

    mutating func connectionRestored() {
        lastDeliveredCommand = nil
        canAttemptDelivery = true
    }
}

struct AgentDeliveryActivity {
    private(set) var isSending = false
    private var refreshPending = false

    mutating func begin() -> Bool {
        guard !isSending else { return false }
        isSending = true
        return true
    }

    mutating func requestRefresh() {
        if isSending {
            refreshPending = true
        }
    }

    mutating func finish() -> Bool {
        let shouldRefresh = refreshPending
        isSending = false
        refreshPending = false
        return shouldRefresh
    }
}
