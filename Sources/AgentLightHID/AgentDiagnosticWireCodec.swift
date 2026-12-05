import AgentLightCore
import Foundation

public enum AgentDiagnosticFrameType: UInt8, CaseIterable, Sendable {
    case hello = 1
    case commitReceipt = 2
    case stateProof = 3
    case renderProof = 4
    case counters = 5
    case traceChunk = 6
    /// Reserved for negotiated ten-key BLE input; not a legacy raw usage.
    case agentKeyV3 = 7
    case physicalProof = 8
}

public enum AgentDiagnosticRequestKind: UInt8, CaseIterable, Sendable {
    case begin = 0
    case capture = 1
    case stateProof = 2
    case counters = 3
    case end = 4
    case retainExpiredEvent = 5
    case rendererWrongColor = 6
    case physicalCapture = 7
}

public enum AgentDiagnosticWireError: Error, Equatable, Sendable {
    case payloadTooLarge(Int)
    case invalidLength(Int)
    case incompatibleVersion(UInt8)
    case unknownFrameType(UInt8)
    case invalidCRC
    case invalidLeadingSymbol(UInt8)
    case interrupted
    case timedOut
}

public struct AgentDiagnosticFrame: Equatable, Sendable {
    public static let version: UInt8 = 1
    public static let maximumPayloadLength = 32

    public let type: AgentDiagnosticFrameType
    public let nonce: UInt8
    public let payload: [UInt8]

    public init(type: AgentDiagnosticFrameType, nonce: UInt8, payload: [UInt8]) throws {
        guard payload.count <= Self.maximumPayloadLength else {
            throw AgentDiagnosticWireError.payloadTooLarge(payload.count)
        }
        self.type = type
        self.nonce = nonce
        self.payload = payload
    }

    public var bytes: [UInt8] {
        var result = [Self.version, type.rawValue, UInt8(payload.count), nonce] + payload
        result.append(LightingPacketV2.checksum(result))
        return result
    }

    public var symbols: [UInt8] {
        AgentDiagnosticWireCodec.syncSymbols + bytes.flatMap { byte in
            [(byte >> 6) & 0x03, (byte >> 3) & 0x07, byte & 0x07]
        }
    }

    public var usages: [UInt8] {
        symbols.map { BluetoothAgentKeyUsage.diagnosticBase + $0 }
    }

    public static func decode(bytes: [UInt8]) throws -> Self {
        guard bytes.count >= 5 else { throw AgentDiagnosticWireError.invalidLength(bytes.count) }
        guard bytes[0] == version else {
            throw AgentDiagnosticWireError.incompatibleVersion(bytes[0])
        }
        guard let type = AgentDiagnosticFrameType(rawValue: bytes[1]) else {
            throw AgentDiagnosticWireError.unknownFrameType(bytes[1])
        }
        let payloadLength = Int(bytes[2])
        guard payloadLength <= maximumPayloadLength, bytes.count == payloadLength + 5 else {
            throw AgentDiagnosticWireError.invalidLength(bytes.count)
        }
        guard bytes.last == LightingPacketV2.checksum(bytes.dropLast()) else {
            throw AgentDiagnosticWireError.invalidCRC
        }
        return try Self(type: type, nonce: bytes[3], payload: Array(bytes[4..<(4 + payloadLength)]))
    }
}

public struct AgentDiagnosticHello: Codable, Equatable, Sendable {
    public let schema: UInt8
    public let firmwareBootId: UInt16
    public let capability: AgentDiagnosticWireCapability
    public let firmwareBuildId: UInt32
    /// Historical capability evidence only. Current transports never select V2.
    public let supportsAgentWireV2: Bool
    /// Diagnostics capture/state/render/counter requests are an optional
    /// firmware surface. Production builds keep the V3 control plane but do
    /// not advertise this bit, so the App never sends diagnostic requests to
    /// a diagnostics-off image.
    public let supportsDiagnostics: Bool
    public let supportsAgentWireV3: Bool
    public let supportsResponsiveV3: Bool

    public init(frame: AgentDiagnosticFrame) throws {
        guard frame.type == .hello, frame.payload.count == 8 || frame.payload.count == 9 else {
            throw AgentDiagnosticWireError.invalidLength(frame.payload.count)
        }
        guard frame.payload[0] >= AgentDiagnosticState.schema else {
            throw AgentDiagnosticWireError.incompatibleVersion(frame.payload[0])
        }
        guard let capability = AgentDiagnosticWireCapability(rawValue: frame.payload[3]) else {
            throw AgentDiagnosticWireError.incompatibleVersion(frame.payload[3])
        }
        schema = frame.payload[0]
        firmwareBootId = UInt16(frame.payload[1]) | UInt16(frame.payload[2]) << 8
        self.capability = capability
        firmwareBuildId = UInt32(frame.payload[4]) | UInt32(frame.payload[5]) << 8 |
            UInt32(frame.payload[6]) << 16 | UInt32(frame.payload[7]) << 24
        supportsAgentWireV2 = frame.payload.count >= 9 && frame.payload[8] & 0x01 != 0
        supportsDiagnostics = frame.payload.count >= 9 && frame.payload[8] & 0x02 != 0
        supportsResponsiveV3 = frame.payload[0] == 1 && frame.payload.count >= 9 && frame.payload[8] & 0x0C == 0x0C
        supportsAgentWireV3 = frame.payload[0] == 1 && frame.payload.count >= 9 && frame.payload[8] & 0x04 != 0
    }
}

public struct AgentDiagnosticCommitReceipt: Codable, Equatable, Sendable {
    public let commitSequence: UInt32
    public let kind: UInt8
    public let stateDigest: UInt16
    public let lastRejectReason: UInt8?

    public init(frame: AgentDiagnosticFrame) throws {
        guard frame.type == .commitReceipt, frame.payload.count == 8 else {
            throw AgentDiagnosticWireError.invalidLength(frame.payload.count)
        }
        commitSequence = Self.u32(frame.payload, 0)
        kind = frame.payload[4]
        stateDigest = UInt16(frame.payload[5]) | UInt16(frame.payload[6]) << 8
        lastRejectReason = frame.payload[7] == 0xFF ? nil : frame.payload[7]
    }

    private static func u32(_ bytes: [UInt8], _ offset: Int) -> UInt32 {
        UInt32(bytes[offset]) | UInt32(bytes[offset + 1]) << 8 |
            UInt32(bytes[offset + 2]) << 16 | UInt32(bytes[offset + 3]) << 24
    }
}

public struct AgentDiagnosticStateProof: Codable, Equatable, Sendable {
    public let nonce: UInt8
    public let state: AgentDiagnosticState
    public let commitSequence: UInt32
    public let eventRemainingMs: [UInt32]
    /// Present on diagnostics frames produced after the v2 capability was
    /// negotiated. The first 28 bytes remain the schema-v1 projected state so
    /// older tooling can still decode the legacy portion; these fields prove
    /// the actual six-slot v2 state that owns the LEDs.
    public let v2StateDigest: UInt16?
    public let v2Authoritative: Bool?
    public let v2Synced: Bool?
    public let v2SelectedSlot: Int?
    public let v2ActiveKeyCount: Int?
    public let v2BrightnessLevel: UInt8?

    public init(frame: AgentDiagnosticFrame) throws {
        guard frame.type == .stateProof,
              frame.payload.count == 28 || frame.payload.count == 32 else {
            throw AgentDiagnosticWireError.invalidLength(frame.payload.count)
        }
        nonce = frame.nonce
        state = try AgentDiagnosticState.decodeCanonicalBytes(Array(frame.payload[0..<14]))
        commitSequence = UInt32(frame.payload[14]) | UInt32(frame.payload[15]) << 8 |
            UInt32(frame.payload[16]) << 16 | UInt32(frame.payload[17]) << 24
        eventRemainingMs = frame.payload[18..<28].map { UInt32($0) * 100 }
        if frame.payload.count == 32 {
            let flags = frame.payload[30]
            let selected = Int((flags >> 2) & 0x07)
            guard selected == 7 || selected < CodexMicroSnapshot.slotCount else {
                throw AgentDiagnosticWireError.invalidLength(frame.payload.count)
            }
            let active = Int(frame.payload[31] & 0x07)
            guard active <= CodexMicroSnapshot.slotCount else {
                throw AgentDiagnosticWireError.invalidLength(frame.payload.count)
            }
            v2StateDigest = UInt16(frame.payload[28]) | UInt16(frame.payload[29]) << 8
            v2Authoritative = flags & 0x01 != 0
            v2Synced = flags & 0x02 != 0
            v2SelectedSlot = selected == 7 ? nil : selected
            v2ActiveKeyCount = active
            v2BrightnessLevel = (frame.payload[31] >> 3) & 0x0f
        } else {
            v2StateDigest = nil
            v2Authoritative = nil
            v2Synced = nil
            v2SelectedSlot = nil
            v2ActiveKeyCount = nil
            v2BrightnessLevel = nil
        }
    }
}

public enum AgentDiagnosticRenderOwner: UInt8, Codable, Sendable {
    case factory = 0
    case agent = 1
}

public enum AgentDiagnosticRenderLayer: UInt8, Codable, Sendable {
    case none = 0
    case base = 1
    case event = 2
    case selectedOverlay = 3
}

public enum AgentDiagnosticRenderEffect: UInt8, Codable, Sendable {
    case steady = 0
    case breathe = 1
    case doublePulse = 2
    case wave = 3
    case factory = 4
    case releaseFade = 5
}

public struct AgentDiagnosticRGB: Codable, Equatable, Sendable {
    public let red: UInt8
    public let green: UInt8
    public let blue: UInt8
}

public struct AgentDiagnosticRenderProof: Codable, Equatable, Sendable {
    public let nonce: UInt8
    public let slot: Int
    public let owner: AgentDiagnosticRenderOwner
    public let layer: AgentDiagnosticRenderLayer
    public let semanticState: AgentDiagnosticSlotState
    public let eventActive: Bool
    public let eventType: AgentDiagnosticEventType
    public let selected: Bool
    public let effect: AgentDiagnosticRenderEffect
    public let rgbBeforeScale: AgentDiagnosticRGB
    public let brightnessScale: UInt8
    public let rgbAfterScale: AgentDiagnosticRGB
    public let renderSequence: UInt32
    public let lastPWMFlushTick: UInt32

    public init(frame: AgentDiagnosticFrame) throws {
        let bytes = frame.payload
        guard frame.type == .renderProof, bytes.count == 23,
              bytes[0] < AgentDiagnosticState.keyCount,
              let owner = AgentDiagnosticRenderOwner(rawValue: bytes[1]),
              let layer = AgentDiagnosticRenderLayer(rawValue: bytes[2]),
              let semanticState = AgentDiagnosticSlotState(rawValue: bytes[3]),
              bytes[4] <= 1,
              let eventType = AgentDiagnosticEventType(rawValue: bytes[5]),
              bytes[6] <= 1,
              let effect = AgentDiagnosticRenderEffect(rawValue: bytes[7]) else {
            throw AgentDiagnosticWireError.invalidLength(bytes.count)
        }
        nonce = frame.nonce
        slot = Int(bytes[0])
        self.owner = owner
        self.layer = layer
        self.semanticState = semanticState
        eventActive = bytes[4] == 1
        self.eventType = eventType
        selected = bytes[6] == 1
        self.effect = effect
        rgbBeforeScale = .init(red: bytes[8], green: bytes[9], blue: bytes[10])
        brightnessScale = bytes[11]
        rgbAfterScale = .init(red: bytes[12], green: bytes[13], blue: bytes[14])
        renderSequence = Self.u32(bytes, 15)
        lastPWMFlushTick = Self.u32(bytes, 19)
    }

    private static func u32(_ bytes: [UInt8], _ offset: Int) -> UInt32 {
        UInt32(bytes[offset]) | UInt32(bytes[offset + 1]) << 8 |
            UInt32(bytes[offset + 2]) << 16 | UInt32(bytes[offset + 3]) << 24
    }
}

public struct AgentDiagnosticCounterPage: Equatable, Sendable {
    public let nonce: UInt8
    public let page: UInt8
    public let values: [UInt32]

    public init(frame: AgentDiagnosticFrame) throws {
        guard frame.type == .counters, frame.payload.count == 29,
              frame.payload[0] < 5 else {
            throw AgentDiagnosticWireError.invalidLength(frame.payload.count)
        }
        nonce = frame.nonce
        page = frame.payload[0]
        values = (0..<7).map { index in
            let offset = 1 + index * 4
            return UInt32(frame.payload[offset]) |
                UInt32(frame.payload[offset + 1]) << 8 |
                UInt32(frame.payload[offset + 2]) << 16 |
                UInt32(frame.payload[offset + 3]) << 24
        }
    }
}

public struct AgentDiagnosticCounters: Codable, Equatable, Sendable {
    public let observedRawChanges: UInt32
    public let acceptedPackets: UInt32
    public let rejectedPackets: UInt32
    public let commitSequence: UInt32
    public let wakeCount: UInt32
    public let wireSlowTransitions: UInt32
    public let stateExpirations: UInt32
    public let committedMetadata: UInt32
    public let committedSnapshots: UInt32
    public let committedDeltas: UInt32
    public let committedEvents: UInt32
    public let releaseCount: UInt32
    public let droppedDiagnosticFrames: UInt32
    public let lastCommitTick: UInt32
    public let rejectedPacketsByReason: [UInt32]
    public let lastLogical: UInt8
    public let lastRejectReason: UInt8?
    public let diagnosticMode: Bool
    public let v2HelloCount: UInt32
    public let v2CommittedSnapshots: UInt32
    public let v2CommittedDeltas: UInt32
    public let v2CommittedConfigurations: UInt32
    public let v2StateExpirations: UInt32
    public let v2ReleaseCount: UInt32
    public let v2LastUpdateTick: UInt32

    public init(pages: [UInt8: AgentDiagnosticCounterPage]) throws {
        guard let page0 = pages[0], let page1 = pages[1],
              let page2 = pages[2], let page3 = pages[3] else {
            throw AgentDiagnosticWireError.invalidLength(pages.count)
        }
        let page4 = pages[4]
        let nonces = [page0.nonce, page1.nonce, page2.nonce, page3.nonce] +
            (page4.map { [$0.nonce] } ?? [])
        guard Set(nonces).count == 1 else {
            throw AgentDiagnosticWireError.invalidLength(pages.count)
        }
        observedRawChanges = page0.values[0]
        acceptedPackets = page0.values[1]
        rejectedPackets = page0.values[2]
        commitSequence = page0.values[3]
        wakeCount = page0.values[4]
        wireSlowTransitions = page0.values[5]
        stateExpirations = page0.values[6]
        committedMetadata = page1.values[0]
        committedSnapshots = page1.values[1]
        committedDeltas = page1.values[2]
        committedEvents = page1.values[3]
        releaseCount = page1.values[4]
        droppedDiagnosticFrames = page1.values[5]
        lastCommitTick = page1.values[6]
        rejectedPacketsByReason = page2.values + Array(page3.values[0..<3])
        lastLogical = UInt8(truncatingIfNeeded: page3.values[3])
        lastRejectReason = page3.values[4] == 0xFFFF_FFFF
            ? nil : UInt8(truncatingIfNeeded: page3.values[4])
        diagnosticMode = page3.values[6] != 0
        v2HelloCount = page4?.values[0] ?? 0
        v2CommittedSnapshots = page4?.values[1] ?? 0
        v2CommittedDeltas = page4?.values[2] ?? 0
        v2CommittedConfigurations = page4?.values[3] ?? 0
        v2StateExpirations = page4?.values[4] ?? 0
        v2ReleaseCount = page4?.values[5] ?? 0
        v2LastUpdateTick = page4?.values[6] ?? 0
    }
}

public enum AgentDiagnosticDecodeEvent: Equatable, Sendable {
    case legacy(UInt8)
    case frame(AgentDiagnosticFrame)
    case rejected(AgentDiagnosticWireError)
}

/// Stateful decoder for diagnostic usages embedded among ordinary input reports.
/// Empty release reports are ignored. Any ordinary non-empty report aborts a
/// partially received frame, preventing keyboard input from becoming payload.
public struct AgentDiagnosticFrameDecoder: Sendable {
    public static let defaultTimeout: TimeInterval = 1

    private var headerCandidate: [UInt8] = []
    private var frameSymbols: [UInt8]? = nil
    private var lastSymbolTime: TimeInterval?
    private let timeout: TimeInterval

    public init(timeout: TimeInterval = Self.defaultTimeout) {
        self.timeout = timeout
    }

    public mutating func ingest(report: [UInt8], at monotonicTime: TimeInterval) -> [AgentDiagnosticDecodeEvent] {
        var output = expireIfNeeded(at: monotonicTime)
        let diagnostic = report.filter { (BluetoothAgentKeyUsage.diagnosticBase...BluetoothAgentKeyUsage.diagnosticLast).contains($0) }
        if diagnostic.isEmpty {
            // The NuPhy BLE keyboard arrives through a shared HID endpoint as
            // a 9-byte report whose leading byte is REPORT_ID_KEYBOARD (1).
            // A key release therefore is [1, 0, ...], not an all-zero array.
            // Ignore that framing byte while still failing closed when a real
            // modifier or ordinary key interrupts an in-flight frame.
            let keyboardPayload = report.count == 9 && report.first == 1
                ? report.dropFirst()
                : report[...]
            // ACK, battery telemetry, Agent Key and key-path probe usages share
            // this endpoint and may interleave with a long diagnostic frame.
            // Only an ordinary keyboard usage aborts the in-flight frame.
            let protocolUsages = BluetoothAgentKeyUsage.base...BluetoothAgentKeyUsage.diagnosticLast
            let containsOrdinaryKey = keyboardPayload.contains { usage in
                usage != 0 && !protocolUsages.contains(usage)
            }
            if containsOrdinaryKey, frameSymbols != nil {
                reset()
                output.append(.rejected(.interrupted))
            }
            return output
        }
        for usage in diagnostic {
            output += ingest(symbol: usage - BluetoothAgentKeyUsage.diagnosticBase, at: monotonicTime)
        }
        return output
    }

    public mutating func expire(at monotonicTime: TimeInterval) -> [AgentDiagnosticDecodeEvent] {
        expireIfNeeded(at: monotonicTime)
    }

    private mutating func ingest(symbol: UInt8, at time: TimeInterval) -> [AgentDiagnosticDecodeEvent] {
        lastSymbolTime = time
        if frameSymbols != nil {
            frameSymbols!.append(symbol)
            return consumeFrameIfComplete()
        }

        headerCandidate.append(symbol)
        if headerCandidate == Array(AgentDiagnosticWireCodec.syncSymbols.prefix(headerCandidate.count)) {
            if headerCandidate.count == AgentDiagnosticWireCodec.syncSymbols.count {
                headerCandidate.removeAll(keepingCapacity: true)
                frameSymbols = []
            }
            return []
        }

        var output: [AgentDiagnosticDecodeEvent] = []
        while !headerCandidate.isEmpty {
            if headerCandidate == Array(AgentDiagnosticWireCodec.syncSymbols.prefix(headerCandidate.count)) {
                break
            }
            output.append(.legacy(headerCandidate.removeFirst()))
        }
        return output
    }

    private mutating func consumeFrameIfComplete() -> [AgentDiagnosticDecodeEvent] {
        guard let symbols = frameSymbols else { return [] }
        if symbols.count % 3 == 1, let first = symbols.last, first > 3 {
            reset()
            return [.rejected(.invalidLeadingSymbol(first))]
        }
        guard symbols.count >= 9 else { return [] }
        let prefixBytes = decodeCompleteTriplets(symbols)
        let payloadLength = Int(prefixBytes[2])
        guard payloadLength <= AgentDiagnosticFrame.maximumPayloadLength else {
            reset()
            return [.rejected(.payloadTooLarge(payloadLength))]
        }
        let expectedSymbolCount = (payloadLength + 5) * 3
        guard symbols.count >= expectedSymbolCount else { return [] }
        let bytes = decodeCompleteTriplets(Array(symbols.prefix(expectedSymbolCount)))
        reset()
        do {
            return [.frame(try AgentDiagnosticFrame.decode(bytes: bytes))]
        } catch let error as AgentDiagnosticWireError {
            return [.rejected(error)]
        } catch {
            return [.rejected(.invalidLength(bytes.count))]
        }
    }

    private func decodeCompleteTriplets(_ symbols: [UInt8]) -> [UInt8] {
        guard symbols.count >= 3 else { return [] }
        var decoded: [UInt8] = []
        decoded.reserveCapacity((symbols.count - 2 + 2) / 3)
        var index = 0
        while index + 2 < symbols.count {
            let first = symbols[index] << 6
            let second = symbols[index + 1] << 3
            decoded.append(first | second | symbols[index + 2])
            index += 3
        }
        return decoded
    }

    private mutating func expireIfNeeded(at time: TimeInterval) -> [AgentDiagnosticDecodeEvent] {
        guard let lastSymbolTime, time - lastSymbolTime > timeout else { return [] }
        defer { reset() }
        if frameSymbols != nil {
            return [.rejected(.timedOut)]
        }
        return headerCandidate.map(AgentDiagnosticDecodeEvent.legacy)
    }

    private mutating func reset() {
        headerCandidate.removeAll(keepingCapacity: true)
        frameSymbols = nil
        lastSymbolTime = nil
    }
}

public enum AgentDiagnosticWireCodec {
    public static let syncSymbols: [UInt8] = [7, 0, 7, 0]
}

/// Full ten-key authority and a selected key's computed enhancement RGB.
/// Factory-owned RGB is intentionally unknown, not represented as black.
public struct PhysicalDiagnosticProof: Sendable {
    public let packet: LightingPacketV3
    public let revision: UInt16
    public let active: Bool
    public let key: Int
    public let rgb: [UInt8]?
    public init(frame: AgentDiagnosticFrame) throws {
        guard frame.type == .physicalProof, frame.payload.count == 28,
              frame.payload[22] <= 1, frame.payload[23] < 10, frame.payload[27] <= 1 else {
            throw AgentDiagnosticWireError.invalidLength(frame.payload.count)
        }
        packet = try LightingPacketV3.decode(Array(frame.payload.prefix(20)))
        revision = UInt16(frame.payload[20]) | UInt16(frame.payload[21]) << 8
        active = frame.payload[22] == 1
        key = Int(frame.payload[23])
        rgb = frame.payload[27] == 1 ? Array(frame.payload[24...26]) : nil
    }
}
