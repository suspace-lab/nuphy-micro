import AgentLightCore
import Foundation

enum DiagnosticStage: String, Codable, CaseIterable, Sendable {
    case connection
    case source
    case normalize
    case plan
    case encode
    case send
    case acknowledgment
    case output
}

enum DiagnosticKind: String, Codable, CaseIterable, Hashable, Sendable {
    case systemWake
    case connected
    case disconnected
    case sourceSnapshot
    case sourceCleared
    case normalizedSnapshot
    case metadata
    case delta
    case event
    case snapshot
    case recoverySnapshot
    case release
    case heartbeat
    case bluetoothConfiguration
    case activeAcknowledgment
    case disableAcknowledgment
    case failure
    case diagnosticRequest
    case diagnosticSymbol
    case hello
    case commitReceipt
    case stateProof
    case counters
    case renderProof
    case observedOutput
}

enum DiagnosticReason: String, Codable, CaseIterable, Sendable {
    case sourceChanged
    case replayFixture
    case featureChanged
    case initialSync
    case stateChanged
    case terminalClear
    case transientEvent
    case periodicRecovery
    case connectionRecovery
    case userDisabled
    case sourceDisconnected
}

enum DiagnosticSourceSlotState: String, Codable, CaseIterable, Sendable {
    case unassigned
    case idle
    case thinking
    case complete
    case requiresInput
    case error

    init(_ state: CodexMicroSlotState) {
        switch state {
        case .unassigned: self = .unassigned
        case .idle: self = .idle
        case .thinking: self = .thinking
        case .complete: self = .complete
        case .requiresInput: self = .requiresInput
        case .error: self = .error
        }
    }
}

enum DiagnosticErrorCode: String, Codable, CaseIterable, Sendable {
    case permissionDenied
    case managerOpenFailed
    case deviceNotConnected
    case reportFailed
    case encodingFailed
    case diagnosticInvalidCRC
    case diagnosticTimedOut
    case diagnosticInterrupted
    case diagnosticInvalidFrame
    case unknown
}

enum DiagnosticConnectionTransport: String, Codable, CaseIterable, Sendable {
    case bluetooth
    case usb
}

/// Deliberately has no task identifiers, titles, prompts, response text, file
/// paths, or arbitrary metadata dictionary. This closed schema is the privacy
/// boundary for exported timeline events.
struct DiagnosticEvent: Codable, Equatable, Sendable {
    static let currentSchema = 4

    let schema: Int
    let appSessionId: String
    let captureId: UInt32?
    let txSequence: UInt32?
    let wireNonce: UInt8?
    let wallClock: Date
    let monotonicMs: UInt64
    let stage: DiagnosticStage
    let kind: DiagnosticKind
    let reason: DiagnosticReason?
    let sourceGeneration: UInt32?
    let expectedDigest: String?
    let sourceStates: [DiagnosticSourceSlotState]?
    let states: [AgentDiagnosticSlotState]?
    let eventTypes: [AgentDiagnosticEventType?]?
    let activeKeyCount: Int?
    let features: UInt8?
    let selectedKey: Int?
    let logicalCodes: [UInt8]?
    let rawBytes: [UInt8]?
    let rawByteCount: Int?
    let succeeded: Bool?
    let durationMs: UInt64?
    let errorCode: DiagnosticErrorCode?
    let wireCapability: AgentDiagnosticWireCapability?
    let firmwareBootId: UInt16?
    let firmwareCommitSequence: UInt32?
    let actualDigest: String?
    let observedSlot: Int?
    let observedRGB: [UInt8]?
    let observedFlashingPurple: Bool?
    let observedFactoryEffect: Bool?
    let connectionTransport: DiagnosticConnectionTransport?

    init(
        appSessionId: String,
        captureId: UInt32? = nil,
        txSequence: UInt32? = nil,
        wireNonce: UInt8? = nil,
        wallClock: Date,
        monotonicMs: UInt64,
        stage: DiagnosticStage,
        kind: DiagnosticKind,
        reason: DiagnosticReason? = nil,
        sourceGeneration: UInt32? = nil,
        expectedDigest: String? = nil,
        sourceStates: [DiagnosticSourceSlotState]? = nil,
        states: [AgentDiagnosticSlotState]? = nil,
        eventTypes: [AgentDiagnosticEventType?]? = nil,
        activeKeyCount: Int? = nil,
        features: UInt8? = nil,
        selectedKey: Int? = nil,
        logicalCodes: [UInt8]? = nil,
        rawBytes: [UInt8]? = nil,
        rawByteCount: Int? = nil,
        succeeded: Bool? = nil,
        durationMs: UInt64? = nil,
        errorCode: DiagnosticErrorCode? = nil,
        wireCapability: AgentDiagnosticWireCapability? = nil,
        firmwareBootId: UInt16? = nil,
        firmwareCommitSequence: UInt32? = nil,
        actualDigest: String? = nil,
        observedSlot: Int? = nil,
        observedRGB: [UInt8]? = nil,
        observedFlashingPurple: Bool? = nil,
        observedFactoryEffect: Bool? = nil,
        connectionTransport: DiagnosticConnectionTransport? = nil
    ) {
        self.schema = Self.currentSchema
        self.appSessionId = appSessionId
        self.captureId = captureId
        self.txSequence = txSequence
        self.wireNonce = wireNonce
        self.wallClock = wallClock
        self.monotonicMs = monotonicMs
        self.stage = stage
        self.kind = kind
        self.reason = reason
        self.sourceGeneration = sourceGeneration
        self.expectedDigest = expectedDigest
        self.sourceStates = sourceStates
        self.states = states
        self.eventTypes = eventTypes
        self.activeKeyCount = activeKeyCount
        self.features = features
        self.selectedKey = selectedKey
        self.logicalCodes = logicalCodes
        self.rawBytes = rawBytes
        self.rawByteCount = rawByteCount
        self.succeeded = succeeded
        self.durationMs = durationMs
        self.errorCode = errorCode
        self.wireCapability = wireCapability
        self.firmwareBootId = firmwareBootId
        self.firmwareCommitSequence = firmwareCommitSequence
        self.actualDigest = actualDigest
        self.observedSlot = observedSlot
        self.observedRGB = observedRGB
        self.observedFlashingPurple = observedFlashingPurple
        self.observedFactoryEffect = observedFactoryEffect
        self.connectionTransport = connectionTransport
    }
}

struct DiagnosticTrace: Sendable {
    // A full BLE session contains several thousand privacy-safe 3-bit symbol
    // events. Keep the END/HELLO prelude and after-counters in one bounded
    // package instead of evicting the session barrier near the end.
    static let defaultCapacity = 8_192
    static let defaultRetentionMs: UInt64 = 10 * 60 * 1_000
    static let captureDurationMs: UInt64 = 60 * 1_000

    let appSessionId: String
    private(set) var events: [DiagnosticEvent] = []
    private(set) var captureId: UInt32?
    private var captureDeadlineMs: UInt64?
    private var rawCaptureActive = false
    private var captureAnchorMsById: [UInt32: UInt64] = [:]
    private var nextSequence: UInt32 = 1
    private let capacity: Int
    private let retentionMs: UInt64

    init(
        appSessionId: String = String(format: "%016llX", UInt64.random(in: .min ... .max)),
        capacity: Int = defaultCapacity,
        retentionMs: UInt64 = defaultRetentionMs
    ) {
        precondition(capacity > 0)
        self.appSessionId = appSessionId
        self.capacity = capacity
        self.retentionMs = retentionMs
    }

    mutating func beginCapture(
        id: UInt32 = .random(in: .min ... .max),
        nowMs: UInt64,
        startsRawBytes: Bool = true
    ) -> UInt32 {
        captureId = id
        rawCaptureActive = startsRawBytes
        captureDeadlineMs = startsRawBytes ? nowMs + Self.captureDurationMs : nil
        captureAnchorMsById[id] = startsRawBytes ? nowMs : nil
        prune(nowMs: nowMs)
        return id
    }

    mutating func anchorCapture(id: UInt32, nowMs: UInt64) {
        guard captureId == id else { return }
        rawCaptureActive = true
        captureDeadlineMs = nowMs + Self.captureDurationMs
        captureAnchorMsById[id] = nowMs
        prune(nowMs: nowMs)
    }

    mutating func cancelCapture(id: UInt32) {
        guard captureId == id else { return }
        captureId = nil
        captureDeadlineMs = nil
        rawCaptureActive = false
        captureAnchorMsById[id] = nil
    }

    mutating func nextTxSequence() -> UInt32 {
        defer { nextSequence &+= 1 }
        return nextSequence
    }

    mutating func append(_ event: DiagnosticEvent, nowMs: UInt64) {
        let activeCapture = activeCaptureId(nowMs: nowMs)
        // A person may need longer than the raw 60-second wire window to
        // inspect the keyboard. Preserve that explicit observation against
        // the capture it describes without reopening raw-byte collection.
        let eventCapture = event.kind == .observedOutput
            ? (event.captureId ?? activeCapture)
            : activeCapture
        let sanitized = DiagnosticEvent(
            appSessionId: appSessionId,
            captureId: eventCapture,
            txSequence: event.txSequence,
            wireNonce: event.wireNonce,
            wallClock: event.wallClock,
            monotonicMs: event.monotonicMs,
            stage: event.stage,
            kind: event.kind,
            reason: event.reason,
            sourceGeneration: event.sourceGeneration,
            expectedDigest: event.expectedDigest,
            sourceStates: event.sourceStates,
            states: event.states,
            eventTypes: event.eventTypes,
            activeKeyCount: event.activeKeyCount,
            features: event.features,
            selectedKey: event.selectedKey,
            logicalCodes: event.logicalCodes,
            rawBytes: activeCapture == nil || !rawCaptureActive ? nil : event.rawBytes,
            rawByteCount: event.rawByteCount ?? event.rawBytes?.count,
            succeeded: event.succeeded,
            durationMs: event.durationMs,
            errorCode: event.errorCode,
            wireCapability: event.wireCapability,
            firmwareBootId: event.firmwareBootId,
            firmwareCommitSequence: event.firmwareCommitSequence,
            actualDigest: event.actualDigest,
            observedSlot: event.observedSlot,
            observedRGB: event.observedRGB,
            observedFlashingPurple: event.observedFlashingPurple,
            observedFactoryEffect: event.observedFactoryEffect,
            connectionTransport: event.connectionTransport
        )
        events.append(sanitized)
        prune(nowMs: nowMs)
    }

    func supportEvents(
        captureId: UInt32?,
        preludeMs: UInt64 = 30_000,
        postludeMs: UInt64 = 60_000
    ) -> [DiagnosticEvent] {
        guard let captureId,
              let firstCaptureEvent = events.first(where: { $0.captureId == captureId }) else {
            return events
        }
        let start = firstCaptureEvent.monotonicMs > preludeMs
            ? firstCaptureEvent.monotonicMs - preludeMs : 0
        let captureAnchorMs = captureAnchorMsById[captureId] ?? firstCaptureEvent.monotonicMs
        let captureEnd = captureAnchorMs.addingReportingOverflow(Self.captureDurationMs)
        let captureEndMs = captureEnd.overflow ? UInt64.max : captureEnd.partialValue
        let postludeEnd = captureEndMs.addingReportingOverflow(postludeMs)
        let boundedEnd = postludeEnd.overflow ? UInt64.max : postludeEnd.partialValue
        let nextCaptureStart = events.first(where: {
            $0.monotonicMs > firstCaptureEvent.monotonicMs &&
                $0.captureId != nil && $0.captureId != captureId
        })?.monotonicMs
        let end = min(boundedEnd, nextCaptureStart ?? .max)
        return events.filter { event in
            let explicitlyScopedObservation = event.kind == .observedOutput &&
                event.captureId == captureId
            return explicitlyScopedObservation || (
                event.monotonicMs >= start && event.monotonicMs < end &&
                    (event.captureId == nil || event.captureId == captureId)
            )
        }
    }

    func latestRecoveryLatencyMs(
        transport: DiagnosticConnectionTransport
    ) -> UInt64? {
        guard let wake = events.last(where: { $0.kind == .systemWake }),
              let ready = events.first(where: {
                  $0.monotonicMs >= wake.monotonicMs &&
                      $0.kind == .connected &&
                      $0.connectionTransport == transport
              }) else { return nil }
        return ready.monotonicMs - wake.monotonicMs
    }

    func latestReconnectLatencyMs(
        transport: DiagnosticConnectionTransport
    ) -> UInt64? {
        guard let disconnectedIndex = events.lastIndex(where: {
            $0.kind == .disconnected && $0.connectionTransport == transport
        }) else { return nil }
        let disconnected = events[disconnectedIndex]
        guard let ready = events[events.index(after: disconnectedIndex)...].first(where: {
            $0.kind == .connected && $0.connectionTransport == transport
        }) else { return nil }
        return ready.monotonicMs - disconnected.monotonicMs
    }

    func jsonLines(pretty: Bool = false, events selectedEvents: [DiagnosticEvent]? = nil) throws -> Data {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        if pretty { encoder.outputFormatting = [.prettyPrinted, .sortedKeys] }
        var output = Data()
        for event in selectedEvents ?? events {
            output.append(try encoder.encode(event))
            output.append(0x0A)
        }
        return output
    }

    private mutating func activeCaptureId(nowMs: UInt64) -> UInt32? {
        if let deadline = captureDeadlineMs, nowMs >= deadline {
            captureId = nil
            captureDeadlineMs = nil
            rawCaptureActive = false
        }
        return captureId
    }

    private mutating func prune(nowMs: UInt64) {
        let oldest = nowMs > retentionMs ? nowMs - retentionMs : 0
        events.removeAll { $0.monotonicMs < oldest }
        if events.count > capacity {
            events.removeFirst(events.count - capacity)
        }
        let retainedCaptureIds = Set(events.compactMap(\.captureId)).union([captureId].compactMap { $0 })
        captureAnchorMsById = captureAnchorMsById.filter { retainedCaptureIds.contains($0.key) }
    }
}
