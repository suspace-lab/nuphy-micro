import AgentLightCore
import CoreGraphics
import Foundation
import IOKit.hid
import IOKit.hidsystem
import OSLog

private let bluetoothHIDLogger = Logger(subsystem: "com.qiaosu.NuphyMicro", category: "BluetoothHID")

public enum NuPhyHIDAccessState: Equatable, Sendable {
    case granted
    case denied
    case unknown
}

public enum NuPhyHIDError: LocalizedError, CustomStringConvertible, Equatable, Sendable {
    case permissionDenied
    case managerOpenFailed(IOReturn)
    case deviceNotConnected
    case reportFailed(IOReturn)

    public var description: String {
        switch self {
        case .permissionDenied: return "keyboard HID access has not been granted"
        case .managerOpenFailed(let status): return "could not open the HID manager (\(hex(status)))"
        case .deviceNotConnected: return "no compatible NuPhy Bluetooth keyboard is connected"
        case .reportFailed(let status): return "sending a keyboard report failed (\(hex(status)))"
        }
    }

    public var errorDescription: String? {
        switch self {
        case .permissionDenied: return "需要允许 Nuphy Micro 访问键盘 HID 接口"
        case .managerOpenFailed: return "无法访问 macOS HID 设备管理器"
        case .deviceNotConnected: return "未找到已连接的 Nuphy Micro 兼容 NuPhy 键盘"
        case .reportFailed: return "无法向 NuPhy 键盘发送灯光状态"
        }
    }

    private func hex(_ status: IOReturn) -> String {
        "0x" + String(UInt32(bitPattern: status), radix: 16)
    }
}

public enum NuPhyHIDDeliveryState: Equatable, Sendable {
    case ready
    case rebuilding
    case recovering(NuPhyHIDError)
}

public enum NuPhyHIDConnectionState: Equatable, Sendable {
    case disconnected
    case connected(productName: String, delivery: NuPhyHIDDeliveryState)
    case unavailable(NuPhyHIDError)
}

public enum AgentWireTransmissionOperation: String, Equatable, Sendable {
    case snapshot
    case recoverySnapshot
    case delta
    case event
    case recoveryEvent
    case control
    case metadata
    case diagnosticRequest
    case v2Hello
    case v2Snapshot
    case v2RecoverySnapshot
    case v2Delta
    case v2Configuration
    case v2Control
    case v3Snapshot
    case v3Heartbeat
    case v3Release
}

public enum AgentWireTransmissionError: String, Equatable, Sendable {
    case permissionDenied
    case managerOpenFailed
    case deviceNotConnected
    case reportFailed
    case encodingFailed
    case unknown
}

public struct AgentWireTransmission: Equatable, Sendable {
    public let txSequence: UInt32?
    public let operation: AgentWireTransmissionOperation
    public let capability: AgentWireCapability
    public let logicalCodes: [UInt8]
    public let rawBytes: [UInt8]
    public let reacquired: Bool
    public let succeeded: Bool
    public let durationMs: UInt64
    public let error: AgentWireTransmissionError?
}

public final class NuPhyHIDTransport: @unchecked Sendable {
    static var deviceMatchingProperties: [String: Any] {
        [
            kIOHIDTransportKey as String: "Bluetooth Low Energy",
            kIOHIDDeviceUsagePageKey as String: 1,
            kIOHIDDeviceUsageKey as String: 6,
        ]
    }

    public let connectionStates: AsyncStream<NuPhyHIDConnectionState>
    public let agentKeys: AsyncStream<Int>
    public let enhancedAcknowledgments: AsyncStream<Bool>
    public let batteryStates: AsyncStream<NuPhyBatteryState>
    public let diagnosticEvents: AsyncStream<AgentDiagnosticDecodeEvent>
    /// Raw 3-bit symbols carried only by the firmware-reserved diagnostic
    /// usage range. Ordinary keyboard usages are never published here.
    public let diagnosticSymbols: AsyncStream<UInt8>
    public let agentWireTransmissions: AsyncStream<AgentWireTransmission>

    private let queue = DispatchQueue(label: "com.qiaosu.NuphyMicro.HID")
    private let stateContinuation: AsyncStream<NuPhyHIDConnectionState>.Continuation
    private let agentKeyContinuation: AsyncStream<Int>.Continuation
    private let enhancedAcknowledgmentContinuation: AsyncStream<Bool>.Continuation
    private let batteryStateContinuation: AsyncStream<NuPhyBatteryState>.Continuation
    private let diagnosticEventContinuation: AsyncStream<AgentDiagnosticDecodeEvent>.Continuation
    private let diagnosticSymbolContinuation: AsyncStream<UInt8>.Continuation
    private let agentWireTransmissionContinuation: AsyncStream<AgentWireTransmission>.Continuation
    private var manager: IOHIDManager?
    private var activeSessionID: UUID?
    private var cancellingSessionID: UUID?
    private var currentDevice: IOHIDDevice?
    private var inputMonitor: HIDInputReportMonitor?
    private var pressedAgentSlots: Set<Int> = []
    private var agentKeyDebouncer = BluetoothAgentKeyDebouncer()
    private var chordDecoder = BluetoothAgentKeyChordDecoder()
    private var v3SessionGate = AgentWireV3SessionGate()
    private var pressedAcknowledgment: Bool?
    private var batteryTelemetryDecoder = BluetoothBatteryTelemetryDecoder()
    private var diagnosticFrameDecoder = AgentDiagnosticFrameDecoder()
    private var recoveryProductName: String?
    private var currentState: NuPhyHIDConnectionState?
    private var reconnectBackoff = HIDReconnectBackoff()
    private var restartWorkItem: DispatchWorkItem?
    private var pendingRestartDelay: TimeInterval?
    private var isStopped = false
    private var agentWireEncoder = AgentWireEncoder(
        capability: NuPhyHIDTransport.configuredAgentWireCapability
    )
    private var agentWireWarmConfidenceDeadline: TimeInterval = -.infinity
    private var lastAgentWireLogical: UInt8?

    private static let agentWireLongWakeHold: TimeInterval = 0.450
    private static let agentWireWakeGuard: TimeInterval = 0.050
    /* The receiver keeps its fast sampler for 6 seconds and the v2 supervisor
     * sends a heartbeat every 3 seconds. Refresh this deadline after every
     * successful packet, rather than only after LONG WAKE, so healthy v2
     * traffic does not reacquire the 450 ms wake on every heartbeat. */
    private static let agentWireWarmConfidence: TimeInterval = 5.000
    private static let agentWireFullSymbolInterval: TimeInterval = 0.030
    // A SAFE symbol must span more than two 25 ms firmware polls. The previous
    // 30 ms hold had only 5 ms of scheduling margin and real BLE/nRF jitter
    // could drop one symbol in an otherwise valid atomic snapshot.
    private static let agentWireSafeSymbolInterval: TimeInterval = 0.060
    static let diagnosticRequestSymbolInterval: TimeInterval = 0.060

    public static var configuredAgentWireCapability: AgentWireCapability {
        resolveAgentWireCapability(
            environmentValue: ProcessInfo.processInfo.environment["NUPHYMICRO_AGENT_WIRE_MODE"],
            storedValue: UserDefaults.standard.string(forKey: "agentWireCapability")
        )
    }

    static func resolveAgentWireCapability(
        environmentValue: String?,
        storedValue: String?
    ) -> AgentWireCapability {
        let configured = environmentValue ?? storedValue
        guard let configured else { return .full8Bit }
        return configured.localizedCaseInsensitiveContains("safe")
            ? .safe5Bit : .full8Bit
    }

    public init() {
        let stream = AsyncStream<NuPhyHIDConnectionState>.makeStream(
            bufferingPolicy: .bufferingNewest(1)
        )
        connectionStates = stream.stream
        stateContinuation = stream.continuation
        let agentKeyStream = AsyncStream<Int>.makeStream(
            bufferingPolicy: .bufferingNewest(8)
        )
        agentKeys = agentKeyStream.stream
        agentKeyContinuation = agentKeyStream.continuation
        let acknowledgments = AsyncStream<Bool>.makeStream(
            bufferingPolicy: .bufferingNewest(4)
        )
        enhancedAcknowledgments = acknowledgments.stream
        enhancedAcknowledgmentContinuation = acknowledgments.continuation
        let batteryStates = AsyncStream<NuPhyBatteryState>.makeStream(
            bufferingPolicy: .bufferingNewest(2)
        )
        self.batteryStates = batteryStates.stream
        batteryStateContinuation = batteryStates.continuation
        let diagnostics = AsyncStream<AgentDiagnosticDecodeEvent>.makeStream(
            bufferingPolicy: .bufferingNewest(32)
        )
        diagnosticEvents = diagnostics.stream
        diagnosticEventContinuation = diagnostics.continuation
        let symbols = AsyncStream<UInt8>.makeStream(
            bufferingPolicy: .bufferingNewest(512)
        )
        diagnosticSymbols = symbols.stream
        diagnosticSymbolContinuation = symbols.continuation
        let transmissions = AsyncStream<AgentWireTransmission>.makeStream(
            bufferingPolicy: .bufferingNewest(64)
        )
        agentWireTransmissions = transmissions.stream
        agentWireTransmissionContinuation = transmissions.continuation
        queue.sync { startManager() }
    }

    deinit {
        stateContinuation.finish()
        agentKeyContinuation.finish()
        enhancedAcknowledgmentContinuation.finish()
        batteryStateContinuation.finish()
        diagnosticEventContinuation.finish()
        diagnosticSymbolContinuation.finish()
        agentWireTransmissionContinuation.finish()
        queue.sync {
            isStopped = true
            restartWorkItem?.cancel()
            restartWorkItem = nil
            pendingRestartDelay = nil
            clearInputMonitor()
            cancelManager()
        }
    }

    public static var accessState: NuPhyHIDAccessState {
        switch IOHIDCheckAccess(kIOHIDRequestTypeListenEvent) {
        case kIOHIDAccessTypeGranted: return .granted
        case kIOHIDAccessTypeDenied: return .denied
        default: return .unknown
        }
    }

    @discardableResult
    public static func requestAccess() -> Bool {
        IOHIDRequestAccess(kIOHIDRequestTypeListenEvent)
    }

    static func isCompatible(
        productName: String?,
        transport: String?,
        maxOutputReportSize: Int?
    ) -> Bool {
        guard let productName,
              productName.range(of: "NuPhy", options: [.anchored, .caseInsensitive]) != nil,
              transport == "Bluetooth Low Energy",
              let maxOutputReportSize,
              maxOutputReportSize >= 2 else { return false }
        return true
    }

    public func refresh() {
        queue.async { [weak self] in
            self?.refreshManager()
        }
    }

    public func rebuildSession() {
        queue.async { [weak self] in
            self?.rebuildManagerSession()
        }
    }

    /// Switch wire encodings between packets. The cross-process transmission
    /// lock prevents a mode change from splitting an in-flight frame.
    public func setAgentWireCapability(_ capability: AgentWireCapability) throws {
        try AgentLightTransmissionLock().withLock {
            queue.sync {
                guard agentWireEncoder.capability != capability else { return }
                agentWireEncoder = AgentWireEncoder(capability: capability)
                resetAgentWireLinkConfidence()
            }
        }
    }

    public func describe() throws -> String {
        try queue.sync {
            guard let device = currentDevice else {
                throw NuPhyHIDError.deviceNotConnected
            }
            let name = productName(of: device) ?? "NuPhy keyboard"
            let transport = transport(of: device) ?? "unknown"
            let maxOutput = maxOutputReportSize(of: device)
            return [
                "Device: \(name)",
                "Transport: \(transport)",
                "Output report: 1",
                "Max output report size: \(maxOutput.map(String.init) ?? "unknown") bytes",
            ].joined(separator: "\n")
        }
    }

    public func send(_ command: AgentLightCommand) throws {
        try AgentLightTransmissionLock().withLock {
            let capsLockOn = CGEventSource.flagsState(.combinedSessionState).contains(.maskAlphaShift)
            let mask = DirectStatusEncoder.encode(command, capsLockOn: capsLockOn)

            try queue.sync {
                guard Self.accessState == .granted else {
                    refreshManager()
                    throw NuPhyHIDError.permissionDenied
                }
                guard let currentDevice else {
                    throw NuPhyHIDError.deviceNotConnected
                }

                do {
                    try setOutputReport(mask, on: currentDevice)
                    reconnectBackoff.reset()
                } catch let error as NuPhyHIDError {
                    recoverFromReportFailure(error, productName: productName(of: currentDevice))
                    throw error
                }
            }
        }
    }

    public func sendBluetoothLighting(_ frame: BluetoothLightingFrame?) throws {
        try AgentLightTransmissionLock().withLock {
            let capsLockOn = CGEventSource.flagsState(.combinedSessionState).contains(.maskAlphaShift)
            for symbol in BluetoothLEDWireCodec.wakeSymbols {
                try sendBluetoothSymbol(symbol, capsLockOn: capsLockOn)
                Thread.sleep(forTimeInterval: BluetoothLEDWireTiming.wakeInterval)
            }
            for symbol in BluetoothLEDWireCodec.markerSymbols {
                try sendBluetoothSymbol(symbol, capsLockOn: capsLockOn)
                Thread.sleep(forTimeInterval: BluetoothLEDWireTiming.markerInterval)
            }
            if let frame {
                let symbols = BluetoothLEDWireCodec.dataSymbols(frame.encode())
                for (index, symbol) in symbols.enumerated() {
                    try sendBluetoothSymbol(symbol, capsLockOn: capsLockOn)
                    if index != symbols.indices.last {
                        Thread.sleep(forTimeInterval: BluetoothLEDWireTiming.dataInterval)
                    }
                }
            }
        }
    }

    public func sendAgentSnapshot(_ states: [AgentWireState], txSequence: UInt32? = nil) throws {
        try sendAgentWire(operation: .snapshot, txSequence: txSequence) { encoder, caps in
            try encoder.encodeSnapshot(states, capsLockOn: caps)
        }
    }

    public func sendAgentRecoverySnapshot(_ states: [AgentWireState], txSequence: UInt32? = nil) throws {
        try sendAgentWire(
            operation: .recoverySnapshot, txSequence: txSequence, forceReacquire: true
        ) { encoder, caps in
            try encoder.encodeSnapshot(states, capsLockOn: caps)
        }
    }

    public func sendAgentDelta(
        keyIndex: Int,
        state: AgentWireState,
        txSequence: UInt32? = nil
    ) throws {
        try sendAgentWire(operation: .delta, txSequence: txSequence) { encoder, caps in
            try encoder.encodeDelta(keyIndex: keyIndex, state: state, capsLockOn: caps)
        }
    }

    public func sendAgentEvent(
        keyIndex: Int,
        event: AgentWireEvent,
        txSequence: UInt32? = nil
    ) throws {
        try sendAgentWire(operation: .event, txSequence: txSequence) { encoder, caps in
            try encoder.encodeEvent(keyIndex: keyIndex, event: event, capsLockOn: caps)
        }
    }

    /// Transient completion/error indications must be independently
    /// bootstrap-safe. Their single semantic byte may arrive well after the
    /// state already became idle, so do not rely on a previous packet's warm
    /// polling window.
    public func sendAgentRecoveryEvent(
        keyIndex: Int,
        event: AgentWireEvent,
        txSequence: UInt32? = nil
    ) throws {
        try sendAgentWire(
            operation: .recoveryEvent, txSequence: txSequence, forceReacquire: true
        ) { encoder, caps in
            try encoder.encodeEvent(keyIndex: keyIndex, event: event, capsLockOn: caps)
        }
    }

    public func sendAgentControl(_ control: AgentWireControl, txSequence: UInt32? = nil) throws {
        try sendAgentWire(operation: .control, txSequence: txSequence) { encoder, caps in
            encoder.encodeControl(control, capsLockOn: caps)
        }
    }

    public func sendAgentMetadata(_ metadata: AgentWireMetadata, txSequence: UInt32? = nil) throws {
        try sendAgentWire(operation: .metadata, txSequence: txSequence) { encoder, caps in
            encoder.encodeMetadata(metadata, capsLockOn: caps)
        }
    }

    // MARK: Agent Wire v2

    public func sendAgentWireV3(_ packet: LightingPacketV3, txSequence: UInt32? = nil) throws {
        let operation: AgentWireTransmissionOperation = packet.kind == .snapshot ? .v3Snapshot :
            (packet.kind == .heartbeat ? .v3Heartbeat : .v3Release)
        try sendAgentWire(operation: operation, txSequence: txSequence) { encoder, caps in
            try encoder.encodeLogicalCodes(AgentWireV3Encoder.encode(packet), capsLockOn: caps,
                                           insertFullTransitionSpacers: true)
        }
    }

    /// Arms the versioned six-state channel. The enhanced firmware advertises
    /// support in its diagnostic HELLO before the App calls this method; an
    /// older firmware therefore remains on the compact BLE compatibility path
    /// and never receives arbitrary v2 payload logicals.
    public func sendAgentWireV2Hello(txSequence: UInt32? = nil) throws {
        try sendAgentWire(operation: .v2Hello, txSequence: txSequence) { encoder, caps in
            try encoder.encodeLogicalCodes(
                AgentWireV2Encoder.encodeHello(), capsLockOn: caps,
                insertFullTransitionSpacers: true
            )
        }
    }

    public func sendAgentWireV2Snapshot(
        _ snapshot: CodexMicroSnapshot,
        txSequence: UInt32? = nil
    ) throws {
        try sendAgentWire(operation: .v2Snapshot, txSequence: txSequence) { encoder, caps in
            try encoder.encodeLogicalCodes(
                AgentWireV2Encoder.encodeSnapshot(snapshot), capsLockOn: caps,
                insertFullTransitionSpacers: true
            )
        }
    }

    public func sendAgentWireV2RecoverySnapshot(
        _ snapshot: CodexMicroSnapshot,
        txSequence: UInt32? = nil
    ) throws {
        try sendAgentWire(
            operation: .v2RecoverySnapshot,
            txSequence: txSequence,
            forceReacquire: true
        ) { encoder, caps in
            try encoder.encodeLogicalCodes(
                AgentWireV2Encoder.encodeSnapshot(snapshot), capsLockOn: caps,
                insertFullTransitionSpacers: true
            )
        }
    }

    public func sendAgentWireV2Delta(
        slot: Int,
        state: CodexMicroSlotState,
        txSequence: UInt32? = nil
    ) throws {
        try sendAgentWire(operation: .v2Delta, txSequence: txSequence) { encoder, caps in
            try encoder.encodeLogicalCodes(
                AgentWireV2Encoder.encodeDelta(slot: slot, state: state), capsLockOn: caps,
                insertFullTransitionSpacers: true
            )
        }
    }

    public func sendAgentWireV2Configuration(
        activeKeyCount: Int,
        features: LightingFeatureFlags,
        brightnessLevel: UInt8,
        txSequence: UInt32? = nil
    ) throws {
        try sendAgentWire(operation: .v2Configuration, txSequence: txSequence) { encoder, caps in
            try encoder.encodeLogicalCodes(
                AgentWireV2Encoder.encodeConfiguration(
                    activeKeyCount: activeKeyCount,
                    features: features,
                    brightnessLevel: brightnessLevel
                ),
                capsLockOn: caps,
                insertFullTransitionSpacers: true
            )
        }
    }

    public func sendAgentWireV2Control(
        _ control: AgentWireV2FrameKind,
        txSequence: UInt32? = nil
    ) throws {
        let logicals: [UInt8]
        switch control {
        case .hello: logicals = AgentWireV2Encoder.encodeHello()
        case .release: logicals = AgentWireV2Encoder.encodeRelease()
        case .heartbeat: logicals = AgentWireV2Encoder.encodeHeartbeat()
        case .snapshot, .delta, .configuration:
            logicals = []
        }
        guard !logicals.isEmpty else {
            throw AgentWireEncodingError.invalidLogical(control.rawValue)
        }
        try sendAgentWire(operation: .v2Control, txSequence: txSequence) { encoder, caps in
            try encoder.encodeLogicalCodes(
                logicals,
                capsLockOn: caps,
                insertFullTransitionSpacers: true
            )
        }
    }

    public func sendAgentDiagnosticRequest(
        kind: AgentDiagnosticRequestKind,
        option: Int,
        nonce: Int,
        txSequence: UInt32? = nil
    ) throws {
        // A real FULL capture showed the final 30 ms nonce level being missed;
        // the next heartbeat (logical 80) then completed the request and the
        // firmware correctly returned a proof with nonce 80 instead of 3.
        // Diagnostic requests are rare and latency-insensitive, so hold every
        // logical for 60 ms just like the bounded fault injector.
        try sendAgentWire(
            operation: .diagnosticRequest,
            txSequence: txSequence,
            symbolIntervalOverride: Self.diagnosticRequestSymbolInterval
        ) { encoder, caps in
            try encoder.encodeDiagnosticRequest(
                kind: kind, option: option, nonce: nonce, capsLockOn: caps
            )
        }
    }

    /// Engineering-only, bounded fault injection used by the P4 diagnostic
    /// matrix. It can corrupt only reserved Agent Wire messages and never
    /// accepts arbitrary HID bytes or ordinary keyboard reports.
    public func injectAgentWireFault(_ fault: AgentWireFaultInjection) throws {
        if fault == .metadataMissing {
            // Keep RELEASE and the following metadata-less snapshot inside
            // one cross-process transmission lock. Otherwise the running App
            // can insert its normal metadata between these two packets and
            // the test no longer represents the requested missing-metadata
            // fault.
            try sendAgentWire(
                operation: .snapshot,
                forceReacquire: true,
                symbolIntervalOverride: Self.agentWireSafeSymbolInterval
            ) { encoder, caps in
                let release = encoder.encodeControl(.release, capsLockOn: caps)
                let snapshot = try encoder.encodeSnapshot(
                    Array(repeating: .off, count: AgentWireEncoder.keyCount),
                    capsLockOn: caps
                )
                return release + snapshot
            }
            return
        }
        try sendAgentWire(
            operation: .snapshot,
            forceReacquire: true,
            symbolIntervalOverride: Self.agentWireSafeSymbolInterval
        ) { encoder, caps in
            let packet: [UInt8]
            if fault == .safePhase {
                packet = encoder.encodeControl(.heartbeat, capsLockOn: caps)
            } else {
                packet = try encoder.encodeSnapshot(
                    Array(repeating: .off, count: AgentWireEncoder.keyCount),
                    capsLockOn: caps
                )
            }
            return try Self.agentWireFaultPacket(
                fault, packet: packet, capability: encoder.capability
            )
        }
    }

    static func agentWireFaultPacket(
        _ fault: AgentWireFaultInjection,
        packet: [UInt8],
        capability: AgentWireCapability
    ) throws -> [UInt8] {
        var packet = packet
        switch fault {
        case .snapshotCRC:
            let crcBit = capability == .full8Bit ? 0 : 4
            guard packet.indices.contains(crcBit) else {
                throw AgentWireEncodingError.invalidSnapshotCount(packet.count)
            }
            packet[crcBit] ^= 0x01
        case .snapshotOrder:
            let groupSize = capability == .full8Bit ? 1 : 5
            let first = groupSize
            let second = groupSize * 2
            guard packet.count >= groupSize * 3 else {
                throw AgentWireEncodingError.invalidSnapshotCount(packet.count)
            }
            let firstFragment = Array(packet[first..<(first + groupSize)])
            packet.replaceSubrange(first..<(first + groupSize), with: packet[second..<(second + groupSize)])
            packet.replaceSubrange(second..<(second + groupSize), with: firstFragment)
        case .safePhase:
            guard capability == .safe5Bit else {
                throw AgentWireEncodingError.faultRequiresSafeCapability
            }
            guard packet.count >= 2 else {
                throw AgentWireEncodingError.invalidSnapshotCount(packet.count)
            }
            // The first two SAFE symbols are sync payload 7 with alternating
            // phase. Keep the first phase but change one data bit so firmware
            // observes a new raw level with an invalid same-phase transition.
            packet[1] = packet[0] ^ 0x01
        case .metadataMissing:
            break
        }
        return packet
    }

    /// Writes the RF-analysis probe vector without protocol encoding. QMK logs
    /// the corresponding raw UART values through `nuphybar_rf_led_observed`.
    public func sendRawChannelProbe() throws {
        let values: [UInt8] = [0x00, 0x01, 0x02, 0x04, 0x08,
                               0x10, 0x20, 0x40, 0x80, 0xff]
        try AgentLightTransmissionLock().withLock {
            for value in values {
                try sendRawOutputByte(value)
                bluetoothHIDLogger.info("Agent wire probe sent_raw=0x\(String(value, radix: 16), privacy: .public)")
                Thread.sleep(forTimeInterval: 0.250)
            }
        }
    }

    private func sendAgentWire(
        operation: AgentWireTransmissionOperation,
        txSequence: UInt32? = nil,
        forceReacquire: Bool = false,
        symbolIntervalOverride: TimeInterval? = nil,
        _ encode: (inout AgentWireEncoder, Bool) throws -> [UInt8]
    ) throws {
        let started = ProcessInfo.processInfo.systemUptime
        let capability = queue.sync { agentWireEncoder.capability }
        let isV3 = operation == .v3Snapshot || operation == .v3Heartbeat || operation == .v3Release
        let v3Token = queue.sync { v3SessionGate.token }
        var recordedBytes: [UInt8] = []
        var logicalCodes: [UInt8] = []
        var reacquired = false
        do {
            if isV3 && v3Token == nil { throw NuPhyHIDError.reportFailed(kIOReturnNotReady) }
            try AgentLightTransmissionLock().withLock {
            let caps = CGEventSource.flagsState(.combinedSessionState).contains(.maskAlphaShift)
            var packet: [UInt8] = try queue.sync {
                return try encode(&agentWireEncoder, caps)
            }
            let now = ProcessInfo.processInfo.systemUptime
            let confidenceExpired = queue.sync { now >= agentWireWarmConfidenceDeadline }
            let shouldReacquire = forceReacquire || confidenceExpired
            reacquired = shouldReacquire
            if shouldReacquire {
                let reason = forceReacquire ? "forced-recovery" : "warm-confidence-expired"
                bluetoothHIDLogger.info(
                    "Agent wire long WAKE begin operation=\(operation.rawValue, privacy: .public) reason=\(reason, privacy: .public)"
                )
                let wake = AgentWireEncoder.wakeWireByte(capsLockOn: caps)
                recordedBytes.append(wake)
                try sendRawOutputByte(wake, v3Token: isV3 ? v3Token : nil)
                Thread.sleep(forTimeInterval: Self.agentWireLongWakeHold)
                // The WAKE byte remains asserted during this guard. Firmware
                // qualifies it by duration, resets any half packet, and enters
                // fast polling before the first ordinary symbol arrives.
                Thread.sleep(forTimeInterval: Self.agentWireWakeGuard)
                queue.sync {
                    agentWireWarmConfidenceDeadline =
                        ProcessInfo.processInfo.systemUptime + Self.agentWireWarmConfidence
                    lastAgentWireLogical = nil
                }
                bluetoothHIDLogger.info(
                    "Agent wire long WAKE end operation=\(operation.rawValue, privacy: .public) holdMs=450 guardMs=50"
                )
            }
            if agentWireEncoder.capability == .full8Bit {
                packet = Self.fullPacketEnsuringTransition(
                    packet,
                    previousLogical: queue.sync { lastAgentWireLogical },
                    afterLongWake: shouldReacquire,
                    capsLockOn: caps
                )
            }
            logicalCodes = Self.agentWireLogicalCodes(packet, capability: capability)
            recordedBytes += packet
            let holdIntervals = Self.agentWireHoldIntervals(
                packetCount: packet.count,
                capability: capability,
                override: symbolIntervalOverride
            )
            for (byte, holdInterval) in zip(packet, holdIntervals) {
                try sendRawOutputByte(byte, v3Token: isV3 ? v3Token : nil)
                // A report write only changes the nRF register. Keep every
                // logical level, including the final one, asserted long enough
                // for the STM32 poller to observe it before another operation
                // (usually a heartbeat) can replace the register value.
                Thread.sleep(forTimeInterval: holdInterval)
            }
            queue.sync {
                if agentWireEncoder.capability == .full8Bit, let last = packet.last {
                    lastAgentWireLogical = AgentWireEncoder.logicalFromFullWireByte(last)
                }
                /* A successful SetReport has now clocked a complete logical
                 * packet. It is safe to keep the next packet on the warm fast
                 * sampler; failed writes never extend this lease. */
                agentWireWarmConfidenceDeadline =
                    ProcessInfo.processInfo.systemUptime + Self.agentWireWarmConfidence
            }
            bluetoothHIDLogger.info(
                "Agent wire packet sent operation=\(operation.rawValue, privacy: .public) writes=\(packet.count) reacquired=\(shouldReacquire)"
            )
            }
            publishAgentWireTransmission(
                txSequence: txSequence, operation: operation, capability: capability,
                logicalCodes: logicalCodes, rawBytes: recordedBytes,
                reacquired: reacquired, succeeded: true, started: started, error: nil
            )
        } catch {
            publishAgentWireTransmission(
                txSequence: txSequence, operation: operation, capability: capability,
                logicalCodes: logicalCodes, rawBytes: recordedBytes,
                reacquired: reacquired, succeeded: false, started: started,
                error: Self.transmissionError(error)
            )
            throw error
        }
    }

    static func agentWireHoldIntervals(
        packetCount: Int,
        capability: AgentWireCapability,
        override: TimeInterval? = nil
    ) -> [TimeInterval] {
        guard packetCount > 0 else { return [] }
        let interval = override ?? (
            capability == .safe5Bit
                ? Self.agentWireSafeSymbolInterval
                : Self.agentWireFullSymbolInterval
        )
        return Array(repeating: interval, count: packetCount)
    }

    /// FULL logical 87 maps to the same raw LED byte as LONG WAKE. After a
    /// reacquire hold, sending 87 directly would leave the register unchanged
    /// and firmware would continue treating it as WAKE. A harmless heartbeat
    /// forces a level transition first. The same spacer also prevents ordinary
    /// consecutive FULL packets from losing an identical boundary symbol.
    static func fullPacketEnsuringTransition(
        _ packet: [UInt8],
        previousLogical: UInt8?,
        afterLongWake: Bool,
        capsLockOn: Bool
    ) -> [UInt8] {
        guard let firstRaw = packet.first else { return packet }
        let first = AgentWireEncoder.logicalFromFullWireByte(firstRaw)
        guard afterLongWake || previousLogical == first else { return packet }
        let spacer: UInt8 = first == 83 ? 84 : 83
        return [AgentWireEncoder.fullWireByte(logical: spacer, capsLockOn: capsLockOn)] + packet
    }

    private func publishAgentWireTransmission(
        txSequence: UInt32?,
        operation: AgentWireTransmissionOperation,
        capability: AgentWireCapability,
        logicalCodes: [UInt8],
        rawBytes: [UInt8],
        reacquired: Bool,
        succeeded: Bool,
        started: TimeInterval,
        error: AgentWireTransmissionError?
    ) {
        let elapsed = max(0, ProcessInfo.processInfo.systemUptime - started)
        agentWireTransmissionContinuation.yield(.init(
            txSequence: txSequence,
            operation: operation,
            capability: capability,
            logicalCodes: logicalCodes,
            rawBytes: rawBytes,
            reacquired: reacquired,
            succeeded: succeeded,
            durationMs: UInt64(elapsed * 1_000),
            error: error
        ))
    }

    static func agentWireLogicalCodes(
        _ rawBytes: [UInt8],
        capability: AgentWireCapability
    ) -> [UInt8] {
        switch capability {
        case .full8Bit:
            return rawBytes.map(AgentWireEncoder.logicalFromFullWireByte)
        case .safe5Bit:
            var result: [UInt8] = []
            for start in stride(from: 0, to: rawBytes.count, by: 5) {
                guard start + 4 < rawBytes.count else { break }
                let symbols = rawBytes[start...(start + 4)].map {
                    AgentWireEncoder.safeSymbolFromWireByte($0) & 7
                }
                guard symbols[0] == 7, symbols[1] == 7 else { continue }
                result.append((symbols[2] << 4) | (symbols[3] << 1) | symbols[4])
            }
            return result
        }
    }

    private static func transmissionError(_ error: Error) -> AgentWireTransmissionError {
        guard let error = error as? NuPhyHIDError else {
            return error is AgentWireEncodingError ? .encodingFailed : .unknown
        }
        return switch error {
        case .permissionDenied: .permissionDenied
        case .managerOpenFailed: .managerOpenFailed
        case .deviceNotConnected: .deviceNotConnected
        case .reportFailed: .reportFailed
        }
    }

    private func sendRawOutputByte(_ byte: UInt8, v3Token: UInt64? = nil) throws {
        try queue.sync {
            if let v3Token, !v3SessionGate.allows(v3Token) {
                throw NuPhyHIDError.reportFailed(kIOReturnNotReady)
            }
            guard Self.accessState == .granted else { throw NuPhyHIDError.permissionDenied }
            guard let currentDevice else { throw NuPhyHIDError.deviceNotConnected }
            do {
                try setOutputReport(byte, on: currentDevice)
                bluetoothHIDLogger.debug(
                    "Agent wire IOHID SetReport success raw=0x\(String(byte, radix: 16), privacy: .public)"
                )
            } catch let error as NuPhyHIDError {
                /* Agent Wire v2 uses this raw path instead of the compact BLE
                 * encoder. Treat a failed level write as a session failure too
                 * so the connection observer invalidates caches and replays a
                 * fresh HELLO/config/snapshot after the HID session rebuild. */
                recoverFromReportFailure(error, productName: productName(of: currentDevice))
                throw error
            }
        }
    }

    /// Keep the inter-symbol delay off the HID callback queue. Firmware ACK and
    /// battery reports can arrive while a multi-second BLE frame is still being
    /// clocked; blocking this queue would postpone those callbacks until after
    /// the host-side compatibility timeout.
    private func sendBluetoothSymbol(_ symbol: UInt8, capsLockOn: Bool) throws {
        try queue.sync {
            guard Self.accessState == .granted else {
                refreshManager()
                throw NuPhyHIDError.permissionDenied
            }
            guard let currentDevice else { throw NuPhyHIDError.deviceNotConnected }
            do {
                try setOutputReport(
                    BluetoothLEDWireCodec.ledMask(symbol: symbol, capsLockOn: capsLockOn),
                    on: currentDevice
                )
                reconnectBackoff.reset()
            } catch let error as NuPhyHIDError {
                recoverFromReportFailure(error, productName: productName(of: currentDevice))
                throw error
            }
        }
    }

    private func startManager() {
        guard !isStopped, manager == nil, cancellingSessionID == nil else { return }
        guard Self.accessState == .granted else {
            publish(.unavailable(.permissionDenied))
            return
        }

        let manager = IOHIDManagerCreate(kCFAllocatorDefault, IOOptionBits(kIOHIDOptionsTypeNone))
        IOHIDManagerSetDeviceMatching(manager, Self.deviceMatchingProperties as CFDictionary)
        let status = IOHIDManagerOpen(manager, IOOptionBits(kIOHIDOptionsTypeNone))
        guard status == kIOReturnSuccess else {
            publish(.unavailable(.managerOpenFailed(status)))
            scheduleManagerStart(after: reconnectBackoff.nextDelay())
            return
        }

        let sessionID = UUID()
        let context = ManagerCallbackContext(owner: self, manager: manager, sessionID: sessionID)
        let contextPointer = Unmanaged.passUnretained(context).toOpaque()
        IOHIDManagerRegisterDeviceMatchingCallback(
            manager,
            Self.deviceMatchedCallback,
            contextPointer
        )
        IOHIDManagerRegisterDeviceRemovalCallback(
            manager,
            Self.deviceRemovedCallback,
            contextPointer
        )
        IOHIDManagerSetDispatchQueue(manager, queue)
        IOHIDManagerSetCancelHandler(manager) { [context] in
            _ = IOHIDManagerClose(context.manager, IOOptionBits(kIOHIDOptionsTypeNone))
            context.owner?.managerDidCancel(sessionID: context.sessionID)
        }

        self.manager = manager
        activeSessionID = sessionID
        IOHIDManagerActivate(manager)
        selectConnectedDevice(from: manager, sessionID: sessionID)
    }

    private func refreshManager() {
        guard Self.accessState == .granted else {
            recoveryProductName = nil
            currentDevice = nil
            resetAgentWireLinkConfidence()
            reconnectBackoff.reset()
            pendingRestartDelay = nil
            restartWorkItem?.cancel()
            restartWorkItem = nil
            cancelManager()
            publish(.unavailable(.permissionDenied))
            return
        }

        reconnectBackoff.reset()
        if cancellingSessionID != nil {
            pendingRestartDelay = 0
        } else if let manager, let activeSessionID {
            selectConnectedDevice(from: manager, sessionID: activeSessionID)
        } else {
            restartWorkItem?.cancel()
            restartWorkItem = nil
            startManager()
        }
    }

    private func rebuildManagerSession() {
        guard !isStopped else { return }
        guard Self.accessState == .granted else {
            refreshManager()
            return
        }

        restartWorkItem?.cancel()
        restartWorkItem = nil
        reconnectBackoff.reset()

        let connectedProductName = currentDevice.flatMap { productName(of: $0) }
        if let productName = connectedProductName ?? recoveryProductName {
            currentDevice = nil
            resetAgentWireLinkConfidence()
            recoveryProductName = productName
            publish(.connected(productName: productName, delivery: .rebuilding))
        }

        if cancellingSessionID != nil {
            pendingRestartDelay = 0
            return
        } else if manager != nil {
            pendingRestartDelay = 0
            cancelManager()
        } else {
            pendingRestartDelay = nil
            startManager()
        }
    }

    private func selectConnectedDevice(from manager: IOHIDManager, sessionID: UUID) {
        guard activeSessionID == sessionID else { return }
        guard let devices = IOHIDManagerCopyDevices(manager) as? Set<IOHIDDevice>,
              let device = devices.first(where: isCompatible) else {
            currentDevice = nil
            resetAgentWireLinkConfidence()
            recoveryProductName = nil
            publish(.disconnected)
            return
        }
        handleMatchedDevice(device, sessionID: sessionID)
    }

    private func handleMatchedDevice(_ device: IOHIDDevice, sessionID: UUID) {
        guard activeSessionID == sessionID, isCompatible(device) else { return }
        if let currentDevice, CFEqual(currentDevice, device) { return }

        let wasRecovering = recoveryProductName != nil
        currentDevice = device
        resetAgentWireLinkConfidence()
        guard startInputMonitor(device) else {
            let error = NuPhyHIDError.managerOpenFailed(kIOReturnNotOpen)
            bluetoothHIDLogger.error(
                "NuPhy input report monitor could not open; rebuilding HID session"
            )
            recoverFromReportFailure(error, productName: productName(of: device))
            return
        }
        recoveryProductName = nil
        if !wasRecovering {
            reconnectBackoff.reset()
        }
        publish(.connected(
            productName: productName(of: device) ?? "NuPhy 键盘",
            delivery: .ready
        ))
    }

    private func handleRemovedDevice(_ device: IOHIDDevice, sessionID: UUID) {
        guard activeSessionID == sessionID,
              let currentDevice,
              CFEqual(currentDevice, device) else { return }
        self.currentDevice = nil
        resetAgentWireLinkConfidence()
        clearInputMonitor()
        recoveryProductName = nil
        reconnectBackoff.reset()
        publish(.disconnected)
    }

    private func recoverFromReportFailure(_ error: NuPhyHIDError, productName: String?) {
        let productName = productName ?? "NuPhy 键盘"
        recoveryProductName = productName
        currentDevice = nil
        resetAgentWireLinkConfidence()
        publish(.connected(
            productName: productName,
            delivery: .recovering(error)
        ))
        pendingRestartDelay = reconnectBackoff.nextDelay()
        cancelManager()
    }

    private func resetAgentWireLinkConfidence() {
        agentWireWarmConfidenceDeadline = -.infinity
        lastAgentWireLogical = nil
    }

    private func cancelManager() {
        guard let manager, let activeSessionID else { return }
        self.manager = nil
        self.activeSessionID = nil
        cancellingSessionID = activeSessionID
        IOHIDManagerCancel(manager)
    }

    private func managerDidCancel(sessionID: UUID) {
        guard cancellingSessionID == sessionID else { return }
        cancellingSessionID = nil
        clearInputMonitor()
        guard let delay = pendingRestartDelay, !isStopped else { return }
        pendingRestartDelay = nil
        scheduleManagerStart(after: delay)
    }

    private func scheduleManagerStart(after delay: TimeInterval) {
        guard !isStopped else { return }
        restartWorkItem?.cancel()
        let workItem = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.restartWorkItem = nil
            self.startManager()
        }
        restartWorkItem = workItem
        queue.asyncAfter(deadline: .now() + delay, execute: workItem)
    }

    private func publish(_ state: NuPhyHIDConnectionState) {
        guard state != currentState else { return }
        currentState = state
        stateContinuation.yield(state)
    }

    private func isCompatible(_ device: IOHIDDevice) -> Bool {
        Self.isCompatible(
            productName: productName(of: device),
            transport: transport(of: device),
            maxOutputReportSize: maxOutputReportSize(of: device)
        )
    }

    private func productName(of device: IOHIDDevice) -> String? {
        IOHIDDeviceGetProperty(device, kIOHIDProductKey as CFString) as? String
    }

    private func transport(of device: IOHIDDevice) -> String? {
        IOHIDDeviceGetProperty(device, kIOHIDTransportKey as CFString) as? String
    }

    private func maxOutputReportSize(of device: IOHIDDevice) -> Int? {
        IOHIDDeviceGetProperty(device, kIOHIDMaxOutputReportSizeKey as CFString)
            .flatMap { $0 as? NSNumber }?.intValue
    }

    private func maxInputReportSize(of device: IOHIDDevice) -> Int? {
        IOHIDDeviceGetProperty(device, kIOHIDMaxInputReportSizeKey as CFString)
            .flatMap { $0 as? NSNumber }?.intValue
    }

    @discardableResult
    private func startInputMonitor(_ device: IOHIDDevice) -> Bool {
        clearInputMonitor()
        let size = max(8, min(maxInputReportSize(of: device) ?? 8, 512))
        inputMonitor = HIDInputReportMonitor.start(
            sourceDevice: device,
            queue: queue,
            bufferSize: size
        ) { [weak self] bytes in
            self?.handleInputReport(bytes)
        }
        return inputMonitor != nil
    }

    private func clearInputMonitor() {
        inputMonitor?.cancel()
        inputMonitor = nil
        pressedAgentSlots.removeAll()
        agentKeyDebouncer = BluetoothAgentKeyDebouncer()
        chordDecoder = BluetoothAgentKeyChordDecoder()
        v3SessionGate.reset()
        pressedAcknowledgment = nil
        batteryTelemetryDecoder = BluetoothBatteryTelemetryDecoder()
        diagnosticFrameDecoder = AgentDiagnosticFrameDecoder()
    }

    private func handleInputReport(_ bytes: [UInt8]) {
        let chord = chordDecoder.ingest(report: bytes, at: ProcessInfo.processInfo.systemUptime)
        if chord.consumed {
            // Chord preemption is an explicit barrier for any interrupted
            // slow frame; firmware restarts its retained HELLO/receipt intent.
            diagnosticFrameDecoder = AgentDiagnosticFrameDecoder()
            if let event = chord.event, let frame = try? event.frame() {
                diagnosticEventContinuation.yield(.frame(frame))
            }
            return
        }
        for usage in bytes where
            (BluetoothAgentKeyUsage.diagnosticBase...BluetoothAgentKeyUsage.diagnosticLast)
                .contains(usage) {
            diagnosticSymbolContinuation.yield(
                usage - BluetoothAgentKeyUsage.diagnosticBase
            )
        }
        let containsProtocolUsage = bytes.contains { byte in
            (BluetoothAgentKeyUsage.base...BluetoothAgentKeyUsage.diagnosticLast)
                .contains(byte)
        }
        if containsProtocolUsage {
            bluetoothHIDLogger.info(
                "Bluetooth input report contains a protocol-range usage: length=\(bytes.count)"
            )
        }
        if bytes.contains(BluetoothAgentKeyUsage.keyPathProbe) {
            bluetoothHIDLogger.info("Firmware numeric-key pre-process path observed")
        }
        for event in diagnosticFrameDecoder.ingest(
            report: bytes,
            at: ProcessInfo.processInfo.systemUptime
        ) {
            if case .frame(let frame) = event, frame.type == .hello,
               let hello = try? AgentDiagnosticHello(frame: frame) {
                v3SessionGate.observe(hello)
            }
            diagnosticEventContinuation.yield(event)
            switch event {
            case .legacy(let code):
                let description = BluetoothAgentKeyUsage.diagnosticDescription(code: code)
                bluetoothHIDLogger.info(
                    "Firmware Agent state diagnostic: code=\(code), state=\(description, privacy: .public)"
                )
            case .frame(let frame):
                bluetoothHIDLogger.info(
                    "Firmware diagnostic frame: type=\(frame.type.rawValue), nonce=\(frame.nonce), payloadBytes=\(frame.payload.count)"
                )
            case .rejected(let error):
                bluetoothHIDLogger.error(
                    "Firmware diagnostic frame rejected: \(String(describing: error), privacy: .public)"
                )
            }
        }
        let current = BluetoothAgentKeyUsage.slots(in: bytes)
        let inputTimestamp = ProcessInfo.processInfo.systemUptime
        for slot in current.subtracting(pressedAgentSlots) {
            if agentKeyDebouncer.shouldAccept(slot: slot, at: inputTimestamp) {
                bluetoothHIDLogger.info("Bluetooth Agent Key decoded: slot=\(slot)")
                agentKeyContinuation.yield(slot)
            } else {
                bluetoothHIDLogger.info(
                    "Bluetooth Agent Key duplicate suppressed: slot=\(slot)"
                )
            }
        }
        pressedAgentSlots = current
        let acknowledgment = BluetoothAgentKeyUsage.acknowledgment(in: bytes)
        if let acknowledgment, acknowledgment != pressedAcknowledgment {
            let revision = bytes.contains(BluetoothAgentKeyUsage.revision5ActiveAcknowledgment)
                ? 5 : (bytes.contains(BluetoothAgentKeyUsage.revision4ActiveAcknowledgment)
                    ? 4 : (bytes.contains(BluetoothAgentKeyUsage.revision3ActiveAcknowledgment) ? 3 : 2))
            bluetoothHIDLogger.info(
                "Bluetooth enhanced ACK candidate: active=\(acknowledgment), firmwareRevision=\(revision)"
            )
            enhancedAcknowledgmentContinuation.yield(acknowledgment)
        }
        pressedAcknowledgment = acknowledgment
        batteryTelemetryDecoder.observeAcknowledgment(bytes)
        if let battery = batteryTelemetryDecoder.ingest(bytes) {
            bluetoothHIDLogger.info(
                "Bluetooth enhanced battery proof decoded: percent=\(battery.percent), charging=\(battery.isCharging)"
            )
            batteryStateContinuation.yield(battery)
        }
    }

    private func setOutputReport(_ mask: UInt8, on device: IOHIDDevice) throws {
        var report: [UInt8] = [1, mask]
        let reportCount = report.count
        let status = report.withUnsafeMutableBytes { bytes in
            IOHIDDeviceSetReport(
                device,
                kIOHIDReportTypeOutput,
                1,
                bytes.bindMemory(to: UInt8.self).baseAddress!,
                reportCount
            )
        }
        guard status == kIOReturnSuccess else {
            throw NuPhyHIDError.reportFailed(status)
        }
    }

    private static let deviceMatchedCallback: IOHIDDeviceCallback = {
        context, result, _, device in
        guard result == kIOReturnSuccess, let context else { return }
        let callbackContext = Unmanaged<ManagerCallbackContext>
            .fromOpaque(context).takeUnretainedValue()
        callbackContext.owner?.handleMatchedDevice(
            device,
            sessionID: callbackContext.sessionID
        )
    }

    private static let deviceRemovedCallback: IOHIDDeviceCallback = {
        context, _, _, device in
        guard let context else { return }
        let callbackContext = Unmanaged<ManagerCallbackContext>
            .fromOpaque(context).takeUnretainedValue()
        callbackContext.owner?.handleRemovedDevice(
            device,
            sessionID: callbackContext.sessionID
        )
    }

    private final class ManagerCallbackContext: @unchecked Sendable {
        weak var owner: NuPhyHIDTransport?
        let manager: IOHIDManager
        let sessionID: UUID

        init(owner: NuPhyHIDTransport, manager: IOHIDManager, sessionID: UUID) {
            self.owner = owner
            self.manager = manager
            self.sessionID = sessionID
        }
    }
}
