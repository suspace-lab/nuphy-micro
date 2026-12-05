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

/// Codex Micro can briefly publish an empty six-slot window while rebuilding
/// its task-to-key mapping. `unassigned` carries the meaning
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

    /// State delivery uses a commit-proof gate and should not
    /// replay a full snapshot on a healthy periodic heartbeat. Recovery is
    /// requested only after an actual transport failure or proof timeout.
    mutating func takeRecoveryIfRequired() -> Bool {
        guard recoveryRequired else { return false }
        recoveryRequired = false
        successfulHeartbeats = 0
        return true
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

    func adoptedProviders(in activeSources: [AgentProviderID: AgentObservationSource]) -> [AgentProviderID] {
        [AgentProviderID.codex, .claudeCode].filter { provider in
            guard let compatibleSource = source(for: provider) else { return false }
            return activeSources[provider] == compatibleSource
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
    private(set) var completionAutoClearSeconds = CompletionAutoClearPreference.load()
    private(set) var customTaskBindings = CustomTaskBindingPreference.load()
    private(set) var hookTaskAllocationStrategy = HookTaskAllocationPreference.load()
    var agentKeyOverflowCount = 0
    var agentKeyManagedCount = PhysicalAgentKeySnapshot.keyCount
    /// The UI always models ten physical keys. This value is negotiated per
    /// V3 firmware session. Discovery has no supported input keys.
    var agentKeySupportedCount = 0
    var activeMonitoringSources: [AgentProviderID: AgentObservationSource] = [:]
    var sourceLastObservationAt: [AgentObservationSource: Date] = [:]
    var monitoringSourcePriority = MonitoringSourcePriorityItem.allCases
    var nativeHookInstallations: [AgentProvider: Bool] = [:]
    var nativeHookOperationProvider: AgentProvider?
    var nativeHookConfigurationMessage: String?
    var nativeHookTriggers: [NativeHookTriggerRecord] = []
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
    var physicalDiagnosticCaptureActive = false
    var physicalDiagnosticCapture: PhysicalDiagnosticCapture?
    @ObservationIgnored private var physicalDiagnosticExpected: [UInt8]?
    @ObservationIgnored private var physicalDiagnosticRequestedAt = Date()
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
        if bluetoothV3BootID != nil { return bluetoothV3Responsive && diagnosticSupported && !physicalDiagnosticCaptureActive && bluetoothEnhancedAvailable }
        // Diagnostic schema v1 cannot express v3's sparse managed mask.
        // Do not present its legacy projection as a complete ten-key proof.
        if enhancedDeliveryTransport == .usb,
           usbLightingCapability.protocolVersion == LightingPacketV3.version { return usbLightingCapability.physicalDiagnostics && !physicalDiagnosticCaptureActive && enhancedDeviceReady }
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
    @ObservationIgnored private var keyboardBatteryTask: Task<Void, Never>?
    @ObservationIgnored private var keyboardAgentWireTransmissionTask: Task<Void, Never>?
    @ObservationIgnored private var keyboardDiagnosticTask: Task<Void, Never>?
    @ObservationIgnored private var keyboardDiagnosticSymbolTask: Task<Void, Never>?
    @ObservationIgnored private var nativeHookTriggerTask: Task<Void, Never>?
    @ObservationIgnored private var ccamAvailabilityTask: Task<Void, Never>?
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
    /// Ten-key V3 requires a validated capability
    /// HELLO and is never probed by sending new payloads to an old parser.
    @ObservationIgnored private var bluetoothV3Responsive = false
    @ObservationIgnored private var bluetoothV3Resume: (boot: UInt16, build: UInt32, delivery: BluetoothV3DeliveryState, events: BluetoothAgentKeyEventV3Filter)?
    @ObservationIgnored private var bluetoothV3ForceRefresh = false
    @ObservationIgnored private var physicalMappingIdentity: [Int: String]?
    @ObservationIgnored private var physicalMappingMask: UInt16 = 0
    @ObservationIgnored private var physicalMappingSwitching = false
    @ObservationIgnored private var physicalMappingGeneration: UInt32 = 0
    @ObservationIgnored private var bluetoothV3UseOriginalDiscovery = false
    @ObservationIgnored private var bluetoothV3LastDiscovery: TimeInterval = -.infinity
    @ObservationIgnored private var bluetoothV3BootID: UInt16?
    @ObservationIgnored private var bluetoothV3BuildID: UInt32?
    @ObservationIgnored private var bluetoothV3Delivery = BluetoothV3DeliveryState()
    @ObservationIgnored private var bluetoothV3Events = BluetoothAgentKeyEventV3Filter()
    @ObservationIgnored private var enhancedHeartbeatSupervisorGeneration: UInt64 = 0
    /// BLE uses the versioned compact six-slot snapshot as its authoritative
    /// state channel. Keep the last committed payload so periodic recovery can
    /// resend it with a fresh sequence number after a lost frame or reconnect.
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
    @ObservationIgnored private var usbLightingCapability: EnhancedLightingCapability = .v3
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

    private var diagnosticCounterPageLimit: UInt8 { 4 }

    private static let enhancedEnabledKey = "enhancedKeyboardEnabled"
    private static let slotLightsKey = "enhancedSlotLightsEnabled"
    private static let statusBarKey = "enhancedStatusBarEnabled"
    private static let activeKeyCountKey = "enhancedActiveKeyCount"
    private static let brightnessKey = "enhancedBrightnessPercent"
    private static let diagnosticEngineeringFaultsEnabledKey = "diagnosticEngineeringFaultsEnabled"
    private static let diagnosticFaultInjectionKey = "diagnosticFaultInjection"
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
        agentAggregator = AgentStateAggregator(sourcePriorities: Self.monitoringSourceOrders(for: sourcePriority))
        agentAggregator.setSourceAvailable(false, source: .codexMicro)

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
            LocalTaskFocusController(),
        ])
        let helperURL = Bundle.main.bundleURL
            .appending(path: "Contents/Helpers/nuphy-hook-bridge")
        integrationInstaller = IntegrationInstaller(helperPath: helperURL.path)
        refreshNativeHookInstallations()
        codexMicro.onStatusChanged = { [weak self] status in
            self?.codexMicroStatus = status
            self?.agentAggregator.setSourceAvailable(
                status == .connected || self?.codexMicroSnapshotIsReplay == true, source: .codexMicro
            )
            self?.rebuildCanonicalAgentSnapshot()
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
        agentAggregator.setSourceAvailable(snapshot != nil, source: .codexMicro)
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

    func clearNativeHookTriggers() {
        Task { [nativeHookMonitor] in await nativeHookMonitor.clearTriggerHistory() }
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

    static func monitoringSourceOrders(
        for priority: [MonitoringSourcePriorityItem]
    ) -> [AgentProviderID: [AgentObservationSource]] {
        Dictionary(uniqueKeysWithValues: [AgentProviderID.codex, .claudeCode].map { provider in
            (provider, priority.compactMap { $0.source(for: provider) })
        })
    }

    private func applyMonitoringSourcePriority(_ priority: [MonitoringSourcePriorityItem]) {
        monitoringSourcePriority = priority
        UserDefaults.standard.set(priority.map(\.rawValue), forKey: Self.monitoringSourcePriorityKey)
        agentAggregator.setSourcePriorities(Self.monitoringSourceOrders(for: priority))
        rebuildCanonicalAgentSnapshot()
    }

    /// Opens/selects a task through its owning source without exposing source
    /// identifiers to the Agent Keys UI. Unsupported external sources remain
    /// read-only in the first release.
    func activateAgentTask(_ task: CanonicalAgentTask) {
        integrationError = nil
        Task { [weak self] in
            guard let self else { return }
            do {
                try await agentCommandRouter.route(.select, to: task)
                agentAggregator.acknowledge(taskID: task.id)
                rebuildCanonicalAgentSnapshot()
            } catch AgentCommandRouterError.unsupported {
                integrationError = uiText("任务缺少终端定位信息，请产生一次新的 Hook 事件后重试。", "The task has no destination. Retry after a new Hook event.")
            } catch {
                integrationError = uiText("无法打开任务：", "Could not open task: ") + error.localizedDescription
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
        ccamAvailabilityTask?.cancel()
        nativeHookTriggerTask?.cancel()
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
        agentKeyManagedCount = currentManagedAgentKeys.count
        rebuildCanonicalAgentSnapshot()
    }

    var agentKeySyncText: String {
        guard isConnected else { return "Keyboard disconnected" }
        guard enhancedKeyboardEnabled else { return "App preview · enhancement off" }
        if currentManagedAgentKeys.contains(where: { $0 >= agentKeySupportedCount }) {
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
        nativeHookTriggerTask = Task { [weak self, nativeHookMonitor] in
            for await records in nativeHookMonitor.triggerSnapshots {
                guard !Task.isCancelled else { return }
                self?.nativeHookTriggers = records
            }
        }
        ccamAvailabilityTask = Task { [weak self, ccamMonitorSource] in
            for await status in ccamMonitorSource.statuses {
                guard !Task.isCancelled, let self else { return }
                for source in [AgentObservationSource.ccamCodex, .ccamClaudeCode] {
                    agentAggregator.setSourceAvailable(status == .available, source: source)
                }
                rebuildCanonicalAgentSnapshot()
            }
        }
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
                    try await Task.sleep(for: .seconds(1))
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
        agentTasks = agentAggregator.tasks(now: now, completionAutoClearAfter: Double(completionAutoClearSeconds))
        activeMonitoringSources = agentAggregator.activeSources
        sourceLastObservationAt = agentAggregator.latestObservationTimes
        agentAllocation = SlotAllocationEngine(
            configuration: agentKeyAllocationConfiguration
        ).allocate(
            sessions: agentTasks.map(\.unifiedSession),
            previous: agentAllocation,
            hookStrategy: hookTaskAllocationStrategy == .custom ? nil : hookTaskAllocationStrategy,
            unreadTaskIDs: Set(agentTasks.filter(\.unread).map { SourceSessionID(rawValue: $0.id) })
        )
        agentKeyManagedCount = currentManagedAgentKeys.count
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
            managedKeys: currentManagedAgentKeys,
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

    func setCompletionAutoClearSeconds(_ seconds: Int) {
        completionAutoClearSeconds = CompletionAutoClearPreference.clamp(seconds)
        CompletionAutoClearPreference.save(completionAutoClearSeconds)
        rebuildCanonicalAgentSnapshot()
    }

    func setHookTaskAllocationStrategy(_ strategy: HookTaskAllocationStrategy) {
        guard strategy != hookTaskAllocationStrategy else { return }
        hookTaskAllocationStrategy = strategy
        HookTaskAllocationPreference.save(strategy)
        rebuildCanonicalAgentSnapshot()
    }

    var currentManagedAgentKeys: Set<Int> {
        hookTaskAllocationStrategy == .custom
            ? Set(customTaskBindings.keys.map { $0 - 1 }) : Set(agentKeyProviders.keys)
    }

    func setCustomTaskBinding(_ taskID: String?, forKey key: Int) {
        guard (1...10).contains(key) else { return }
        var bindings = customTaskBindings
        if let taskID {
            guard agentTasks.contains(where: { $0.id == taskID }) else { return }
            // A task owns one key. Moving it clears its previous position.
            bindings = bindings.filter { $0.value != taskID }
            bindings[key] = taskID
        } else {
            bindings.removeValue(forKey: key)
        }
        guard bindings != customTaskBindings else { return }
        customTaskBindings = bindings
        CustomTaskBindingPreference.save(bindings)
        rebuildCanonicalAgentSnapshot()
    }

    private var agentKeyAllocationConfiguration: SlotAllocationConfiguration {
        if hookTaskAllocationStrategy == .custom {
            return .customTaskKeys(Dictionary(uniqueKeysWithValues: customTaskBindings.map {
                ($0.key - 1, SourceSessionID(rawValue: $0.value))
            }), supportedKeyCount: agentKeySupportedCount)
        }
        return .physicalKeys(providers: agentKeyProviders, supportedKeyCount: agentKeySupportedCount)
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
        if bluetoothV3Responsive || (enhancedDeliveryTransport == .usb && usbLightingCapability.physicalDiagnostics) {
            guard canBeginDiagnosticCapture else { return }
            physicalDiagnosticCaptureActive = true
            physicalDiagnosticCapture = nil
            diagnosticCapturedFirmwareBuildId = diagnosticFirmwareBuildId
            diagnosticCapturedFirmwareBootId = diagnosticFirmwareBootId
            diagnosticCapturedConnection = enhancedDeliveryTransport == .usb ? "usb" : "bluetooth"
            diagnosticCaptureTimeoutTask?.cancel()
            diagnosticCaptureTimeoutTask = Task { [weak self] in
                try? await Task.sleep(for: .seconds(60))
                guard !Task.isCancelled else { return }
                self?.physicalDiagnosticCaptureActive = false
            }
            captureDiagnosticSlot(0)
            return
        }
        guard canBeginDiagnosticCapture,
              let diagnosticTransport = enhancedDeliveryTransport else { return }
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
                if enhancedDeliveryTransport == .bluetooth {
                    try await quiesceBluetoothDiagnostics()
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


    private func forceAuthoritativeEnhancedSnapshot() {
        guard enhancedKeyboardEnabled else { return }
        if enhancedDeliveryTransport == .bluetooth {
        }
        sendEnhancedSnapshotIfPossible()
    }

    func captureDiagnosticSlot(_ slot: Int) {
        if physicalDiagnosticCaptureActive {
            guard (0..<10).contains(slot) else { return }
            diagnosticNonce = (diagnosticNonce &+ 1) & 0x7F
            diagnosticRequestedNonce = diagnosticNonce
            diagnosticRequestedSlot = slot
            physicalDiagnosticRequestedAt = Date()
            physicalDiagnosticCapture = nil
            if enhancedDeliveryTransport == .bluetooth {
                physicalDiagnosticExpected = bluetoothV3Delivery.packet?.encode()
            } else if let physical = physicalAgentKeySnapshot, let generation = enhancedActiveGeneration {
                let snapshot = try? PhysicalAgentKeySnapshot(generation: generation, managedMask: physical.managedMask,
                    states: physical.states, selectedKey: physical.selectedKey)
                physicalDiagnosticExpected = snapshot.flatMap { try? LightingPacketV3.snapshot($0,
                    features: currentDiagnosticFeatures, brightnessLevel: enhancedBrightnessLevel(for: physical)).encode() }
            } else { physicalDiagnosticExpected = nil }
            let nonce = diagnosticNonce
            Task { [weak self] in
                guard let self else { return }
                do {
                    if enhancedDeliveryTransport == .usb {
                        try enhancedKeyboard.sendAgentDiagnosticRequest(kind: .physicalCapture, option: slot, nonce: Int(nonce))
                    } else { try await keyboard.queryPhysicalV3(nonce: nonce, key: UInt8(slot)) }
                } catch { diagnosticExportMessage = error.localizedDescription }
            }
            return
        }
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
        if let physicalDiagnosticCapture {
            let panel = NSSavePanel()
            panel.nameFieldStringValue = "NuphyMicro-physical-proof.json"
            guard panel.runModal() == .OK, let url = panel.url else { return }
            do {
                let encoder = JSONEncoder()
                encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
                encoder.dateEncodingStrategy = .iso8601
                try encoder.encode(physicalDiagnosticCapture).write(to: url, options: .atomic)
                diagnosticExportMessage = url.lastPathComponent
            } catch { diagnosticExportMessage = error.localizedDescription }
            return
        }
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
            enhancedDeviceReady = false
            usbLightingCapability = .v3
            usbLightingDelivery = USBLightingDeliveryState()
            agentKeySupportedCount = 0
            enhancedDisableGeneration = nil
            // Callback order can race with the BLE ready callback. Invalidate
            // unconditionally so even a USB-removal callback observed after
            // BLE selection forces one harmless authoritative BLE resend.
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
            rebuildCanonicalAgentSnapshot()
            sendEnhancedSnapshotIfPossible()
        case .probing:
            enhancedDeviceReady = false
            usbLightingCapability = .v3
            usbLightingDelivery = USBLightingDeliveryState()
            agentKeySupportedCount = 0
            enhancedKeyboardStatus = .probing
        case .connected(_, let lighting):
            recordDiagnosticConnection(.usb, connected: true)
            enhancedDeviceReady = true
            usbLightingCapability = lighting
            usbLightingDelivery = USBLightingDeliveryState()
            agentKeySupportedCount = lighting.keyCount
            rebuildCanonicalAgentSnapshot()
            // Entering USB invalidates the semantic meaning of cached BLE
            // delivery state. Clearing it here also covers USB -> BLE changes
            // where the Raw HID removal callback arrives after BLE is ready.
            enhancedDeliveryTransport = nil
            enhancedHeartbeatTask?.cancel()
            enhancedHeartbeatTask = nil
            enhancedKeyboardStatus = .ready
            sendEnhancedSnapshotIfPossible()
        case .incompatible:
            recordDiagnosticConnection(.usb, connected: false, failed: true)
            enhancedDeviceReady = false
            usbLightingCapability = .v3
            usbLightingDelivery = USBLightingDeliveryState()
            agentKeySupportedCount = 0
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

    private func routeAgentSelection(at key: Int) {
        guard (0..<agentKeySupportedCount).contains(key),
              agentAllocation.slots.indices.contains(key),
              let assignment = agentAllocation.slots[key],
              let task = agentTasks.first(where: { $0.id == assignment.session.id.rawValue }) else {
            return
        }
        activateAgentTask(task)
    }

    private func sendEnhancedSnapshotIfPossible(allowZeroBrightness: Bool = false) {
        guard enhancedKeyboardEnabled else { return }
        if !enhancedDeviceReady, bluetoothEnhancedAvailable, bluetoothV3BootID == nil {
            enhancedDeliveryTransport = .bluetooth
            enhancedKeyboardStatus = .probing
            startEnhancedHeartbeat()
            requestBluetoothV3Discovery()
            return
        }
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
        let generation: UInt32
        if bluetoothV3Responsive, let physical = physicalAgentKeySnapshot {
            if physicalMappingIdentity != agentKeyTaskIDsByKey || physicalMappingMask != physical.managedMask ||
                physicalMappingSwitching != enhancedSlotLightsEnabled {
                physicalMappingGeneration = nextEnhancedGeneration()
                physicalMappingIdentity = agentKeyTaskIDsByKey
                physicalMappingMask = physical.managedMask
                physicalMappingSwitching = enhancedSlotLightsEnabled
            }
            generation = physicalMappingGeneration
        } else { generation = nextEnhancedGeneration() }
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
        guard physicalAgentKeySnapshot != nil else { return }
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

            }
        } catch {
            enhancedKeyboardStatus = .failed(error.localizedDescription)
        }
    }

    private func requestBluetoothV3Discovery() {
        let now = ProcessInfo.processInfo.systemUptime
        guard enhancedKeyboardEnabled, bluetoothEnhancedAvailable, !enhancedDeviceReady,
              bluetoothV3BootID == nil, now - bluetoothV3LastDiscovery >= 3 else { return }
        bluetoothV3LastDiscovery = now
        let useOriginalOpcode = bluetoothV3UseOriginalDiscovery
        bluetoothV3UseOriginalDiscovery.toggle()
        Task { [weak self] in
            guard let self else { return }
            do { try await keyboard.sendAgentWireV3Hello(useOriginalOpcode: useOriginalOpcode) }
            catch { enhancedKeyboardStatus = .failed(error.localizedDescription) }
        }
    }

    private func resetBluetoothV3(preservingMapping: Bool = false) {
        if preservingMapping, bluetoothV3Responsive, let boot = bluetoothV3BootID, let build = bluetoothV3BuildID {
            bluetoothV3Resume = (boot, build, bluetoothV3Delivery, bluetoothV3Events)
        } else if !preservingMapping {
            physicalDiagnosticCaptureActive = false
            bluetoothV3Resume = nil
            physicalMappingIdentity = nil
        }
        bluetoothV3Responsive = false
        bluetoothV3LastDiscovery = -.infinity
        bluetoothV3UseOriginalDiscovery = false
        bluetoothV3BootID = nil
        bluetoothV3BuildID = nil
        bluetoothV3Delivery = BluetoothV3DeliveryState()
        bluetoothV3Events = BluetoothAgentKeyEventV3Filter()
        if !enhancedDeviceReady && bluetoothV3Resume == nil { agentKeySupportedCount = 0 }
    }

    private func sendBluetoothV3Update(_ update: PendingBluetoothEnhancedUpdate) async throws {
        guard bluetoothEnhancedAvailable, let physical = update.physicalSnapshot else { return }
        let recovery = bluetoothV3Delivery.takeRecovery(at: ProcessInfo.processInfo.systemUptime)
        if recovery == .renegotiate {
            hidLogger.error("BLE v3 proof repeatedly timed out; rediscovering firmware session")
            resetBluetoothV3()
            requestBluetoothV3Discovery()
            return
        }
        let snapshot = try PhysicalAgentKeySnapshot(generation: update.snapshot.generation,
            managedMask: physical.managedMask, states: physical.states, selectedKey: physical.selectedKey)
        let packet = try LightingPacketV3.snapshot(snapshot, features: update.features,
            brightnessLevel: update.brightnessLevel, leaseSeconds: AgentWireV3Encoder.leaseSeconds)
        let previousPacket = bluetoothV3Delivery.packet
        if bluetoothV3Responsive, previousPacket == packet, recovery == nil, !bluetoothV3ForceRefresh {
            if bluetoothV3Delivery.proofAt != nil { enhancedKeyboardStatus = .active }
            return
        }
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
        if bluetoothV3Responsive {
            if previousPacket == nil { try await keyboard.queryPhysicalV3(nonce: 0, key: 63) }
            try await keyboard.sendAgentWireV3Update(packet, previous: previousPacket,
                revision: bluetoothV3Delivery.revision,
                forceRefresh: recovery != nil || bluetoothV3ForceRefresh, txSequence: txSequence)
            bluetoothV3ForceRefresh = false
        } else { try await keyboard.sendAgentWireV3(packet, txSequence: txSequence) }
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
                    enhancedKeyboardStatus = .syncing
                    requestBluetoothV3Discovery()
                    startEnhancedHeartbeat()
                } catch {
                    enhancedKeyboardStatus = .failed(error.localizedDescription)
                    if !Task.isCancelled {
                        /* Preserve the newest update and invalidate any proof
                         * staged for a write that failed before reaching the
                         * receiver. The same transmission task retries it
                         * after a short backoff; this avoids a dead supervisor
                         * without spinning on a permanently broken HID path. */
                        if bluetoothV3BootID != nil { resetBluetoothV3(preservingMapping: true) }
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
        case .v3Hello: .hello
        case .v3Delta: .delta
        case .v3Refresh: .recoverySnapshot
        case .v3Query: .stateProof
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
                        if hello.supportsAgentWireV3 && bluetoothEnhancedAvailable && !enhancedDeviceReady {
                            let changed = bluetoothV3BootID != hello.firmwareBootId || bluetoothV3BuildID != hello.firmwareBuildId || bluetoothV3Responsive != hello.supportsResponsiveV3
                            if changed {
                                let resume = bluetoothV3Resume
                                resetBluetoothV3(preservingMapping: resume != nil)
                                bluetoothV3Responsive = hello.supportsResponsiveV3
                                if let resume, resume.boot == hello.firmwareBootId,
                                   resume.build == hello.firmwareBuildId, hello.supportsResponsiveV3 {
                                    bluetoothV3Delivery = resume.delivery
                                    bluetoothV3Events = resume.events
                                    bluetoothV3ForceRefresh = true
                                } else { physicalMappingIdentity = nil }
                                bluetoothV3Resume = nil
                                bluetoothV3BootID = hello.firmwareBootId
                                bluetoothV3BuildID = hello.firmwareBuildId
                                agentKeySupportedCount = 10
                                enhancedBluetoothAckTimeoutTask?.cancel()
                                enhancedBluetoothAckTimeoutTask = nil
                                rebuildCanonicalAgentSnapshot()
                                sendEnhancedSnapshotIfPossible()
                            }
                            recordDiagnosticInbound(kind: .hello, wireNonce: frame.nonce,
                                firmwareBootId: hello.firmwareBootId, capability: hello.capability)
                            return
                        }
                        if bluetoothV3BootID != nil || bluetoothV3Resume != nil {
                            resetBluetoothV3()
                            rebuildCanonicalAgentSnapshot()
                        }
                        enhancedKeyboardStatus = .unavailable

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
                        }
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
                case .physicalProof:
                    guard physicalDiagnosticCaptureActive, frame.nonce == diagnosticRequestedNonce,
                          diagnosticCapturedFirmwareBootId == diagnosticFirmwareBootId,
                          diagnosticCapturedFirmwareBuildId == diagnosticFirmwareBuildId else { return }
                    let proof = try PhysicalDiagnosticProof(frame: frame)
                    guard proof.key == diagnosticRequestedSlot else { return }
                    physicalDiagnosticCapture = PhysicalDiagnosticCapture(requestedAt: physicalDiagnosticRequestedAt,
                        receivedAt: Date(), transport: diagnosticCapturedConnection ?? "unknown",
                        firmwareBootID: diagnosticCapturedFirmwareBootId, firmwareBuildID: diagnosticCapturedFirmwareBuildId,
                        expectedPacket: physicalDiagnosticExpected, wireFrame: frame.bytes, actualPacket: proof.packet.encode(),
                        revision: proof.revision, active: proof.active, key: proof.key, enhancementRGB: proof.rgb)
                case .agentKeyV3:
                    guard enhancedKeyboardEnabled, enhancedDeliveryTransport == .bluetooth,
                          bluetoothEnhancedAvailable, let boot = bluetoothV3BootID else { return }
                    let keyEvent = try BluetoothAgentKeyEventV3(frame: frame)
                    hidLogger.notice("BLE v3 Agent Key received: key=\(keyEvent.key), generation=\(keyEvent.generation), boot=\(keyEvent.firmwareBootID)")
                    guard keyEvent.generation == enhancedActiveGeneration else {
                        hidLogger.notice("BLE v3 Agent Key rejected: mapping generation mismatch")
                        return
                    }
                    if bluetoothV3Events.accept(keyEvent, negotiated: true, firmwareBootID: boot,
                        provenSnapshot: bluetoothV3Delivery.provenSnapshot(at: ProcessInfo.processInfo.systemUptime),
                        taskSwitching: bluetoothV3Delivery.packet?.features.contains(.taskSwitching) == true) {
                        hidLogger.notice("BLE v3 Agent Key accepted; routing task")
                        routeAgentSelection(at: keyEvent.key)
                    } else {
                        hidLogger.notice("BLE v3 Agent Key rejected: binding proof, sequence, boot or takeover gate")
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
                bluetoothV3Delivery.requireRecovery()
                sendEnhancedSnapshotIfPossible()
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
            var discoveryTicks = 0
            while !Task.isCancelled {
                guard let self, enhancedKeyboardEnabled,
                      let transport = enhancedDeliveryTransport else { return }
                do {
                    try await Task.sleep(for: .seconds(transport == .usb ? 2 : 3))
                } catch {
                    return
                }
                guard enhancedKeyboardEnabled,
                      transport == enhancedDeliveryTransport else { return }
                do {
                    switch transport {
                    case .usb:
                        guard let generation = enhancedActiveGeneration else { continue }
                        guard enhancedDeviceReady else { return }
                        if usbLightingDelivery.needsSnapshot(at: ProcessInfo.processInfo.systemUptime) {
                            sendEnhancedSnapshotIfPossible(allowZeroBrightness: true)
                            continue
                        }
                        if usbLightingCapability.protocolVersion >= LightingPacketV3.version {
                            try enhancedKeyboard.send(try LightingPacketV3.heartbeat(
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
                        // Discovery carries no state and never takes over keys.
                        discoveryTicks += 1
                        if discoveryTicks >= 4, enhancedBluetoothTransmissionTask == nil,
                           pendingBluetoothUpdate == nil {
                            discoveryTicks = 0
                            requestBluetoothV3Discovery()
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
                    enhancedKeyboardStatus = .failed(error.localizedDescription)
                    hidLogger.error("V3 heartbeat failed; waiting for recovery")
                }
            }
        }
    }

    private func disableEnhancedKeyboard(
        sendPacket: Bool,
        reason: EnhancedKeyboardDisableReason
    ) {
        physicalDiagnosticCaptureActive = false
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
        enhancedBluetoothActiveAckPending = false
        enhancedBluetoothAckTimeoutTask?.cancel()
        enhancedBluetoothAckTimeoutTask = nil
    }

    private var bluetoothEnhancedAvailable: Bool {
        isConnected && isDeliveryReady &&
            (keyboardModel?.localizedCaseInsensitiveContains("Air60 V2") ?? false)
    }

    private func sendBluetoothDisable() {
        physicalMappingIdentity = nil
        pendingBluetoothUpdate = nil
        let useV3 = bluetoothV3BootID != nil
        let releaseGeneration = nextEnhancedGeneration()
        bluetoothV3Delivery = BluetoothV3DeliveryState()
        enhancedKeyboardStatus = .syncing
        // Release only a negotiated V3 session.
        Task { [weak self] in
            guard let self else { return }
            do {
                if useV3 {
                    try await keyboard.sendAgentWireV3(try LightingPacketV3.disable(generation: releaseGeneration))
                    enhancedKeyboardStatus = bluetoothEnhancedAvailable ? .ready : .unavailable
                    return
                }
                enhancedKeyboardStatus = .unavailable
            } catch {
                enhancedKeyboardStatus = .failed(error.localizedDescription)
            }
        }
    }

    private func handleKeyboardConnection(_ state: NuPhyHIDConnectionState) {
        switch state {
        case .connected(_, .ready): break
        case .connected(_, .recovering), .connected(_, .rebuilding): resetBluetoothV3(preservingMapping: true)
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
            }

        case .connected(let productName, .rebuilding):
            keyboardModel = productName
            isConnected = true
            isDeliveryReady = false
            keyboardError = nil
            if enhancedDeliveryTransport == .bluetooth {
            }

        case .connected(let productName, .ready):
            recordDiagnosticConnection(.bluetooth, connected: true)
            let shouldReplayState = !isDeliveryReady
            keyboardModel = productName
            isConnected = true
            isDeliveryReady = true
            keyboardError = nil
            if shouldReplayState { bluetoothV3Delivery.requireRecovery() }
            rebuildCanonicalAgentSnapshot()
            sendEnhancedSnapshotIfPossible()
            if shouldReplayState && enhancedKeyboardEnabled && !enhancedDeviceReady && canonicalAgentSnapshot == nil {
                enhancedDeliveryTransport = .bluetooth
                requestBluetoothV3Discovery()
                startEnhancedHeartbeat()
            }

        case .unavailable(let error):
            recordDiagnosticConnection(.bluetooth, connected: false, failed: true)
            if enhancedDeliveryTransport == .bluetooth {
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
