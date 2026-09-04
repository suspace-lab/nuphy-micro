import AgentLightCore
import Foundation
import IOKit.hid

public enum EnhancedNuPhyHIDError: Error, LocalizedError, Equatable, Sendable {
    case deviceNotConnected
    case incompatibleFirmware
    case reportFailed(IOReturn)

    public var errorDescription: String? {
        switch self {
        case .deviceNotConnected: "未找到 USB 连接的 Air60 V2 enhanced 固件"
        case .incompatibleFirmware: "Air60 V2 固件不支持兼容的 Nuphy Micro Lighting Protocol"
        case .reportFailed: "无法向 Air60 V2 enhanced 固件发送状态"
        }
    }
}

public enum EnhancedNuPhyConnectionState: Equatable, Sendable {
    case disconnected
    case probing(productName: String)
    case connected(productName: String, lighting: EnhancedLightingCapability)
    case incompatible(productName: String)
}

public struct EnhancedLightingCapability: Equatable, Sendable {
    public let protocolVersion: UInt8
    public let packetByteCount: Int
    public let keyCount: Int

    public init(protocolVersion: UInt8, packetByteCount: Int, keyCount: Int) {
        self.protocolVersion = protocolVersion
        self.packetByteCount = packetByteCount
        self.keyCount = keyCount
    }

    public static let legacyV2 = Self(
        protocolVersion: LightingPacketV2.version,
        packetByteCount: LightingPacketV2.byteCount,
        keyCount: CodexMicroSnapshot.slotCount
    )
}

public enum EnhancedHIDInput: Equatable, Sendable {
    case capability(
        diagnostics: AgentDiagnosticHello?,
        previousBLESessionSummary: UInt8?,
        lighting: EnhancedLightingCapability
    )
    case acknowledgment(generation: UInt32, protocolVersion: UInt8, battery: NuPhyBatteryState?)
    case agentKey(slot: Int, generation: UInt32)
    case diagnostic(AgentDiagnosticDecodeEvent)
}

public struct EnhancedDiagnosticRequest: Equatable, Sendable {
    public let kind: AgentDiagnosticRequestKind
    public let option: UInt8
    public let nonce: UInt8

    public init(kind: AgentDiagnosticRequestKind, option: Int, nonce: Int) throws {
        guard (0...15).contains(option) else {
            throw AgentWireEncodingError.invalidDiagnosticOption(option)
        }
        guard (0...127).contains(nonce) else {
            throw AgentWireEncodingError.invalidDiagnosticNonce(nonce)
        }
        self.kind = kind
        self.option = UInt8(option)
        self.nonce = UInt8(nonce)
    }
}

/// VIA's Raw HID endpoint owns 32-byte reports. Nuphy Micro uses a dedicated VIA
/// custom value and embeds a 16-byte v2 or negotiated 20-byte v3 packet.
public enum EnhancedHIDFrameCodec {
    public static let reportSize = 32
    public static let viaSetValue: UInt8 = 0x07
    public static let viaGetValue: UInt8 = 0x08
    public static let customChannel: UInt8 = 0x00
    public static let lightingValue: UInt8 = 0x4e
    public static let capabilityValue: UInt8 = 0x4f
    public static let diagnosticValue: UInt8 = 0x50
    public static let eventMagic: UInt8 = 0xb6
    public static let v3CapabilityMarker: UInt8 = 0x33

    public static func capabilityRequest() -> [UInt8] {
        var report = Array(repeating: UInt8(0), count: reportSize)
        report[0] = viaGetValue
        report[1] = customChannel
        report[2] = capabilityValue
        return report
    }

    public static func lighting(_ packet: LightingPacketV2) -> [UInt8] {
        var report = Array(repeating: UInt8(0), count: reportSize)
        report[0] = viaSetValue
        report[1] = customChannel
        report[2] = lightingValue
        report.replaceSubrange(3..<(3 + LightingPacketV2.byteCount), with: packet.encode())
        return report
    }

    /// Lighting v3 keeps the same VIA custom channel and fits its complete
    /// ten-key packet inside the existing 32-byte Raw HID report.
    public static func lighting(_ packet: LightingPacketV3) -> [UInt8] {
        var report = Array(repeating: UInt8(0), count: reportSize)
        report[0] = viaSetValue
        report[1] = customChannel
        report[2] = lightingValue
        report.replaceSubrange(3..<(3 + LightingPacketV3.byteCount), with: packet.encode())
        return report
    }

    public static func diagnosticRequest(_ request: EnhancedDiagnosticRequest) -> [UInt8] {
        var report = Array(repeating: UInt8(0), count: reportSize)
        report[0] = viaSetValue
        report[1] = customChannel
        report[2] = diagnosticValue
        report[3] = request.kind.rawValue
        report[4] = request.option
        report[5] = request.nonce
        report[31] = LightingPacketV2.checksum(report.prefix(31))
        return report
    }

    public static func decode(
        _ report: [UInt8],
        diagnosticRequest: EnhancedDiagnosticRequest? = nil
    ) -> EnhancedHIDInput? {
        guard report.count == reportSize else { return nil }
        if report[0] == viaGetValue,
           report[1] == customChannel,
           report[2] == capabilityValue,
           report[3] == UInt8(ascii: "N"),
           report[4] == UInt8(ascii: "B"),
           report[5] == LightingPacketV2.version,
           report[6] == LightingPacketV2.byteCount {
            let diagnostics: AgentDiagnosticHello?
            if report[15] == 0x44 {
                let payload = [report[8], report[13], report[14], UInt8(0)] +
                    Array(report[9...12])
                diagnostics = try? AgentDiagnosticHello(frame: AgentDiagnosticFrame(
                    type: .hello, nonce: 0, payload: payload
                ))
            } else {
                diagnostics = nil
            }
            let lighting: EnhancedLightingCapability
            if report[17] == v3CapabilityMarker,
               report[18] == LightingPacketV3.version,
               report[19] == LightingPacketV3.byteCount,
               report[20] == PhysicalAgentKeySnapshot.keyCount {
                lighting = .init(
                    protocolVersion: report[18],
                    packetByteCount: Int(report[19]),
                    keyCount: Int(report[20])
                )
            } else {
                lighting = .legacyV2
            }
            return .capability(
                diagnostics: diagnostics,
                previousBLESessionSummary: report[15] == 0x44 ? report[16] : nil,
                lighting: lighting
            )
        }
        if report[0] == viaSetValue,
           report[1] == customChannel,
           report[2] == lightingValue,
           let packet = try? LightingPacketV2.decode(Array(report[3..<19])),
           packet.kind == .acknowledgment {
            let battery: NuPhyBatteryState?
            if report[21] == 0x42, report[19] <= 100, report[20] <= 1 {
                battery = NuPhyBatteryState(
                    percent: Int(report[19]),
                    isCharging: report[20] == 1
                )
            } else {
                battery = nil
            }
            return .acknowledgment(
                generation: packet.generation,
                protocolVersion: LightingPacketV2.version,
                battery: battery
            )
        }
        if report[0] == viaSetValue,
           report[1] == customChannel,
           report[2] == lightingValue,
           let packet = try? LightingPacketV3.decode(Array(report[3..<23])),
           packet.kind == .acknowledgment {
            let battery: NuPhyBatteryState?
            if report[25] == 0x42, report[23] <= 100, report[24] <= 1 {
                battery = NuPhyBatteryState(
                    percent: Int(report[23]),
                    isCharging: report[24] == 1
                )
            } else {
                battery = nil
            }
            return .acknowledgment(
                generation: packet.generation,
                protocolVersion: LightingPacketV3.version,
                battery: battery
            )
        }
        let agentKeyLimit: UInt8 = report[1] == LightingPacketV3.version
            ? UInt8(PhysicalAgentKeySnapshot.keyCount)
            : UInt8(CodexMicroSnapshot.slotCount)
        if report[0] == eventMagic,
           report[1] == LightingPacketV2.version || report[1] == LightingPacketV3.version,
           report[2] == 1,
           report[3] < agentKeyLimit,
           report[31] == LightingPacketV2.checksum(report.prefix(31)) {
            let generation = UInt32(report[4])
                | UInt32(report[5]) << 8
                | UInt32(report[6]) << 16
                | UInt32(report[7]) << 24
            return .agentKey(slot: Int(report[3]), generation: generation)
        }
        if report[0] == viaSetValue,
           report[1] == customChannel,
           report[2] == diagnosticValue,
           report[31] == LightingPacketV2.checksum(report.prefix(31)),
           let request = diagnosticRequest {
            do {
                let frame: AgentDiagnosticFrame
                switch request.kind {
                case .begin, .capture:
                    frame = try .init(
                        type: .stateProof, nonce: request.nonce,
                        payload: Array(report[3..<31])
                    )
                case .stateProof:
                    frame = try .init(
                        type: .renderProof, nonce: request.nonce,
                        payload: Array(report[3..<26])
                    )
                case .counters:
                    frame = try .init(
                        type: .counters, nonce: request.nonce,
                        payload: [request.option] + Array(report[3..<31])
                    )
                case .end:
                    return nil
                case .retainExpiredEvent, .rendererWrongColor:
                    return nil
                }
                return .diagnostic(.frame(frame))
            } catch let error as AgentDiagnosticWireError {
                return .diagnostic(.rejected(error))
            } catch {
                return .diagnostic(.rejected(.invalidLength(report.count)))
            }
        }
        return nil
    }
}

public final class EnhancedNuPhyHIDTransport: @unchecked Sendable {
    static let vendorID = 0x19f5
    static let productID = 0x3255
    static let usagePage = 0xff60
    static let usage = 0x61

    static var deviceMatchingProperties: [String: Any] {
        [
            kIOHIDVendorIDKey as String: vendorID,
            kIOHIDProductIDKey as String: productID,
            kIOHIDDeviceUsagePageKey as String: usagePage,
            kIOHIDDeviceUsageKey as String: usage,
        ]
    }

    public let connectionStates: AsyncStream<EnhancedNuPhyConnectionState>
    public let inputs: AsyncStream<EnhancedHIDInput>

    private let queue = DispatchQueue(label: "com.qiaosu.NuphyMicro.enhanced-hid")
    private let stateContinuation: AsyncStream<EnhancedNuPhyConnectionState>.Continuation
    private let inputContinuation: AsyncStream<EnhancedHIDInput>.Continuation
    private var manager: IOHIDManager?
    private var device: IOHIDDevice?
    private var inputMonitor: HIDInputReportMonitor?
    private var probeTimeout: DispatchWorkItem?
    private var pendingDiagnosticRequest: EnhancedDiagnosticRequest?
    private var stopped = false

    public init() {
        let states = AsyncStream<EnhancedNuPhyConnectionState>.makeStream(
            bufferingPolicy: .bufferingNewest(1)
        )
        connectionStates = states.stream
        stateContinuation = states.continuation
        let events = AsyncStream<EnhancedHIDInput>.makeStream(
            bufferingPolicy: .bufferingNewest(16)
        )
        inputs = events.stream
        inputContinuation = events.continuation
        queue.sync { start() }
    }

    deinit {
        stateContinuation.finish()
        inputContinuation.finish()
        queue.sync { stop() }
    }

    public func refresh() {
        queue.async { [weak self] in
            self?.stop()
            self?.stopped = false
            self?.start()
        }
    }

    public func send(_ packet: LightingPacketV2) throws {
        let report = EnhancedHIDFrameCodec.lighting(packet)
        try queue.sync { try sendReportOnQueue(report) }
    }

    public func send(_ packet: LightingPacketV3) throws {
        let report = EnhancedHIDFrameCodec.lighting(packet)
        try queue.sync { try sendReportOnQueue(report) }
    }

    public func sendAgentDiagnosticRequest(
        kind: AgentDiagnosticRequestKind,
        option: Int,
        nonce: Int
    ) throws {
        let request = try EnhancedDiagnosticRequest(kind: kind, option: option, nonce: nonce)
        try queue.sync {
            pendingDiagnosticRequest = switch request.kind {
            case .begin, .capture, .stateProof, .counters: request
            case .end, .retainExpiredEvent, .rendererWrongColor: nil
            }
            do {
                try sendReportOnQueue(EnhancedHIDFrameCodec.diagnosticRequest(request))
            } catch {
                pendingDiagnosticRequest = nil
                throw error
            }
        }
    }

    static func isCompatible(
        vendorID: Int?,
        productID: Int?,
        usagePage: Int?,
        usage: Int?,
        maxInputReportSize: Int?,
        maxOutputReportSize: Int?
    ) -> Bool {
        vendorID == Self.vendorID && productID == Self.productID &&
            usagePage == Self.usagePage && usage == Self.usage &&
            (maxInputReportSize ?? 0) >= EnhancedHIDFrameCodec.reportSize &&
            (maxOutputReportSize ?? 0) >= EnhancedHIDFrameCodec.reportSize
    }

    private func start() {
        guard !stopped, manager == nil else { return }
        let manager = IOHIDManagerCreate(kCFAllocatorDefault, IOOptionBits(kIOHIDOptionsTypeNone))
        IOHIDManagerSetDeviceMatching(manager, Self.deviceMatchingProperties as CFDictionary)
        let context = Unmanaged.passUnretained(self).toOpaque()
        IOHIDManagerRegisterDeviceMatchingCallback(manager, Self.matched, context)
        IOHIDManagerRegisterDeviceRemovalCallback(manager, Self.removed, context)
        IOHIDManagerSetDispatchQueue(manager, queue)
        let openResult = IOHIDManagerOpen(manager, IOOptionBits(kIOHIDOptionsTypeNone))
        self.manager = manager
        // Once a dispatch queue is assigned the manager must enter the activated
        // lifecycle before release; otherwise IOHID aborts while unwinding an
        // open failure (for example when another process owns Raw HID).
        IOHIDManagerActivate(manager)
        guard openResult == kIOReturnSuccess else {
            stateContinuation.yield(.disconnected)
            return
        }
    }

    private func stop() {
        stopped = true
        probeTimeout?.cancel()
        probeTimeout = nil
        inputMonitor?.cancel()
        inputMonitor = nil
        device = nil
        if let manager {
            IOHIDManagerCancel(manager)
            _ = IOHIDManagerClose(manager, IOOptionBits(kIOHIDOptionsTypeNone))
        }
        manager = nil
    }

    private func handleMatched(_ candidate: IOHIDDevice) {
        guard device == nil, isCompatible(candidate) else { return }
        device = candidate
        inputMonitor = HIDInputReportMonitor.start(
            sourceDevice: candidate,
            queue: queue,
            bufferSize: EnhancedHIDFrameCodec.reportSize
        ) { [weak self] bytes in
            guard bytes.count == EnhancedHIDFrameCodec.reportSize else { return }
            self?.handleInput(bytes)
        }
        let name = productName(candidate)
        stateContinuation.yield(.probing(productName: name))
        do {
            try sendReportOnQueue(EnhancedHIDFrameCodec.capabilityRequest())
        } catch {
            stateContinuation.yield(.incompatible(productName: name))
            return
        }
        let timeout = DispatchWorkItem { [weak self] in
            guard let self, let device = self.device,
                  CFEqual(device, candidate) else { return }
            self.stateContinuation.yield(.incompatible(productName: self.productName(candidate)))
        }
        probeTimeout = timeout
        queue.asyncAfter(deadline: .now() + 1.5, execute: timeout)
    }

    private func handleRemoved(_ candidate: IOHIDDevice) {
        guard let device, CFEqual(device, candidate) else { return }
        probeTimeout?.cancel()
        probeTimeout = nil
        inputMonitor?.cancel()
        inputMonitor = nil
        self.device = nil
        stateContinuation.yield(.disconnected)
    }

    private func handleInput(_ bytes: [UInt8]) {
        guard let input = EnhancedHIDFrameCodec.decode(
            bytes, diagnosticRequest: pendingDiagnosticRequest
        ) else { return }
        if case .capability(_, _, let lighting) = input, let device {
            probeTimeout?.cancel()
            probeTimeout = nil
            stateContinuation.yield(.connected(productName: productName(device), lighting: lighting))
        }
        if case .diagnostic(let event) = input {
            let completedRequest = pendingDiagnosticRequest
            pendingDiagnosticRequest = nil
            if completedRequest?.kind == .capture,
               case .frame(let frame) = event, frame.type == .stateProof,
               let completedRequest {
                do {
                    let renderRequest = try EnhancedDiagnosticRequest(
                        kind: .stateProof,
                        option: Int(completedRequest.option),
                        nonce: Int(completedRequest.nonce)
                    )
                    pendingDiagnosticRequest = renderRequest
                    try sendReportOnQueue(EnhancedHIDFrameCodec.diagnosticRequest(renderRequest))
                } catch {
                    pendingDiagnosticRequest = nil
                }
            }
        }
        inputContinuation.yield(input)
    }

    private func sendReportOnQueue(_ report: [UInt8]) throws {
        // The enhanced Raw HID endpoint is shared with the legacy Bluetooth
        // transport and with older NuphyBar installations. Keep the same
        // filesystem lease around every physical write so two app copies
        // cannot interleave a capability probe, lighting frame, or release.
        try AgentLightTransmissionLock().withLock {
            guard let device else { throw EnhancedNuPhyHIDError.deviceNotConnected }
            var mutable = report
            let result = mutable.withUnsafeMutableBytes { buffer in
                IOHIDDeviceSetReport(
                    device,
                    kIOHIDReportTypeOutput,
                    0,
                    buffer.bindMemory(to: UInt8.self).baseAddress!,
                    report.count
                )
            }
            guard result == kIOReturnSuccess else {
                throw EnhancedNuPhyHIDError.reportFailed(result)
            }
        }
    }

    private func isCompatible(_ device: IOHIDDevice) -> Bool {
        Self.isCompatible(
            vendorID: integer(kIOHIDVendorIDKey, device),
            productID: integer(kIOHIDProductIDKey, device),
            usagePage: integer(kIOHIDPrimaryUsagePageKey, device),
            usage: integer(kIOHIDPrimaryUsageKey, device),
            maxInputReportSize: integer(kIOHIDMaxInputReportSizeKey, device),
            maxOutputReportSize: integer(kIOHIDMaxOutputReportSizeKey, device)
        )
    }

    private func integer(_ key: String, _ device: IOHIDDevice) -> Int? {
        (IOHIDDeviceGetProperty(device, key as CFString) as? NSNumber)?.intValue
    }

    private func productName(_ device: IOHIDDevice) -> String {
        IOHIDDeviceGetProperty(device, kIOHIDProductKey as CFString) as? String
            ?? "NuPhy Air60 V2"
    }

    private static let matched: IOHIDDeviceCallback = { context, result, _, device in
        guard result == kIOReturnSuccess, let context else { return }
        Unmanaged<EnhancedNuPhyHIDTransport>.fromOpaque(context)
            .takeUnretainedValue().handleMatched(device)
    }

    private static let removed: IOHIDDeviceCallback = { context, _, _, device in
        guard let context else { return }
        Unmanaged<EnhancedNuPhyHIDTransport>.fromOpaque(context)
            .takeUnretainedValue().handleRemoved(device)
    }

}
