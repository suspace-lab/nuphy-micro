import AgentLightCore
import AgentLightHID
import Darwin
import Foundation

private struct ProbeTimelineEntry: Encodable {
    let wallClock: Date
    let monotonicMs: UInt64
    let frameType: String
    let nonce: UInt8
    let payloadHex: String
}

private struct ProbeManifest: Encodable {
    let schema = 1
    let createdAt: Date
    let productName: String
    let slot: Int
    let firmware: AgentDiagnosticHello
    let privacyOmissions = [
        "taskIds", "taskTitles", "prompts", "responseBodies",
        "usernames", "fullPaths", "ordinaryKeyboardReports",
    ]
}

private struct USBInspection: Encodable {
    let productName: String
    let firmware: AgentDiagnosticHello
    let stateProof: AgentDiagnosticStateProof
    let counters: AgentDiagnosticCounters
    let previousBLESessionSummary: UInt8
}

private final class AsyncFirstResult<Value: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<Value?, Never>?
    private var isResolved = false
    private var value: Value?

    func install(_ continuation: CheckedContinuation<Value?, Never>) {
        lock.lock()
        if isResolved {
            let value = value
            lock.unlock()
            continuation.resume(returning: value)
        } else {
            self.continuation = continuation
            lock.unlock()
        }
    }

    func resolve(_ value: Value?) {
        lock.lock()
        guard !isResolved else {
            lock.unlock()
            return
        }
        isResolved = true
        self.value = value
        let continuation = continuation
        self.continuation = nil
        lock.unlock()
        continuation?.resume(returning: value)
    }
}

private enum ProbeError: Error, LocalizedError {
    case invalidArguments(String)
    case timedOut(String)
    case incompatibleFirmware
    case outputExists(String)

    var errorDescription: String? {
        switch self {
        case .invalidArguments(let message): message
        case .timedOut(let evidence): "Timed out waiting for \(evidence)"
        case .incompatibleFirmware: "Firmware did not provide a valid diagnostic HELLO"
        case .outputExists(let path): "Refusing to overwrite existing path: \(path)"
        }
    }
}

@main
struct AgentWireProbe {
    static func main() async {
        do {
            let arguments = Array(CommandLine.arguments.dropFirst())
            if let faultIndex = arguments.firstIndex(of: "--inject-agent-wire-fault") {
                try configureAgentWireMode(in: arguments, required: true)
                guard faultIndex + 1 < arguments.count,
                      let fault = AgentWireFaultInjection(
                        rawValue: arguments[faultIndex + 1]
                      ) else {
                    throw ProbeError.invalidArguments(
                        "--inject-agent-wire-fault requires one of: " +
                        AgentWireFaultInjection.allCases.map(\.rawValue).joined(separator: ", ")
                    )
                }
                try await injectAgentWireFault(fault)
                return
            }
            if arguments.contains("--usb-counter-inspect") {
                try await inspectUSBCounters()
                return
            }
            if let exportIndex = arguments.firstIndex(of: "--usb-diagnostic-export") {
                guard exportIndex + 1 < arguments.count else {
                    throw ProbeError.invalidArguments(
                        "--usb-diagnostic-export requires a new output directory"
                    )
                }
                let slot = try optionInt("--slot", in: arguments, default: 1, range: 1...6)
                let expected = try expectedState(in: arguments)
                try await exportUSBDiagnostics(
                    to: URL(fileURLWithPath: arguments[exportIndex + 1]),
                    slot: slot - 1,
                    expected: expected
                )
                return
            }
            if let exportIndex = arguments.firstIndex(of: "--diagnostic-export") {
                guard exportIndex + 1 < arguments.count else {
                    throw ProbeError.invalidArguments(
                        "--diagnostic-export requires a new output directory"
                    )
                }
                let slot = try optionInt("--slot", in: arguments, default: 1, range: 1...10)
                let expected = try expectedState(in: arguments)
                try await exportDiagnostics(
                    to: URL(fileURLWithPath: arguments[exportIndex + 1]),
                    slot: slot - 1,
                    expected: expected
                )
                return
            }
            try await runRawProbe(fullHandshake: arguments.contains("--full-handshake"))
        } catch {
            FileHandle.standardError.write(Data("agent-wire-probe: \(error.localizedDescription)\n".utf8))
            exit(EXIT_FAILURE)
        }
    }

    private static func runRawProbe(fullHandshake: Bool) async throws {
        try ensureBluetoothHIDAccess()
        let transport = NuPhyHIDTransport()
        print("Waiting for a NuPhy BLE keyboard…")
        let product = try await waitForReadyConnection(transport)
        print("Connected: \(product)")
        if fullHandshake {
            let mode = NuPhyHIDTransport.configuredAgentWireCapability == .full8Bit
                ? "FULL 8-bit" : "SAFE 5-bit"
            let states: [AgentWireState] = [
                .working, .waiting, .attention, .off, .working,
                .waiting, .attention, .off, .working, .waiting,
            ]
            print("Sending \(mode) recovery snapshot…")
            try transport.sendAgentSnapshot(states)
            guard await waitForAcknowledgment(transport, timeout: .seconds(5)) else {
                throw ProbeError.timedOut("\(mode) snapshot ACK")
            }
            print("\(mode) snapshot ACK received")
            return
        }
        print("Sending: 00 01 02 04 08 10 20 40 80 FF")
        try transport.sendRawChannelProbe()
        print("Probe sent. Match these lines with the QMK console observed_raw log.")
    }

    private static func injectAgentWireFault(_ fault: AgentWireFaultInjection) async throws {
        try ensureBluetoothHIDAccess()
        let transport = NuPhyHIDTransport()
        let product = try await waitForReadyConnection(transport)
        try transport.injectAgentWireFault(fault)
        print("Injected \(fault.rawValue) into \(product) using " +
            "\(NuPhyHIDTransport.configuredAgentWireCapability.rawValue)")
    }

    private static func configureAgentWireMode(
        in arguments: [String],
        required: Bool
    ) throws {
        guard let index = arguments.firstIndex(of: "--agent-wire-mode") else {
            if required {
                throw ProbeError.invalidArguments(
                    "fault injection requires --agent-wire-mode full|safe"
                )
            }
            return
        }
        guard index + 1 < arguments.count else {
            throw ProbeError.invalidArguments("--agent-wire-mode requires full or safe")
        }
        let mode = arguments[index + 1].lowercased()
        guard mode == "full" || mode == "safe" else {
            throw ProbeError.invalidArguments("--agent-wire-mode requires full or safe")
        }
        setenv("NUPHYMICRO_AGENT_WIRE_MODE", mode, 1)
    }

    private static func exportDiagnostics(
        to directory: URL,
        slot: Int,
        expected: AgentDiagnosticState
    ) async throws {
        let fileManager = FileManager.default
        guard !fileManager.fileExists(atPath: directory.path) else {
            throw ProbeError.outputExists(directory.path)
        }
        guard expected.synced, expected.activeKeyCount > 0 else {
            throw ProbeError.invalidArguments(
                "diagnostic export requires a synced expected state with activeKeyCount > 0"
            )
        }
        try ensureBluetoothHIDAccess()
        let transport = NuPhyHIDTransport()
        print("Waiting for a NuPhy BLE keyboard…")
        let product = try await waitForReadyConnection(transport)

        let metadata = try AgentWireMetadata(
            activeKeyCount: expected.activeKeyCount,
            slotLights: expected.features.contains(.slotLights),
            statusBar: expected.features.contains(.statusBar),
            taskSwitching: expected.features.contains(.taskSwitching),
            selectedKey: expected.selectedKey
        )
        try transport.sendAgentMetadata(metadata)
        try transport.sendAgentRecoverySnapshot(expected.states.map {
            AgentWireState(rawValue: $0.rawValue) ?? .off
        })
        for (index, event) in expected.events.enumerated() {
            guard let event else { continue }
            try transport.sendAgentRecoveryEvent(
                keyIndex: index,
                event: AgentWireEvent(rawValue: event.rawValue) ?? .notification
            )
        }

        guard await waitForAcknowledgment(transport, timeout: .seconds(8)) else {
            let mode = NuPhyHIDTransport.configuredAgentWireCapability == .full8Bit
                ? "FULL 8-bit" : "SAFE 5-bit"
            throw ProbeError.timedOut("\(mode) recovery snapshot ACK before diagnostic HELLO")
        }

        guard let helloFrame = await waitForFrame(
            transport, timeout: .seconds(20), where: { $0.type == .hello }
        ), let hello = try? AgentDiagnosticHello(frame: helloFrame) else {
            throw ProbeError.incompatibleFirmware
        }

        var timeline = [timelineEntry(helloFrame)]
        let captureNonce = UInt8.random(in: 1...127)
        try transport.sendAgentDiagnosticRequest(
            kind: .begin, option: 0, nonce: Int(captureNonce)
        )
        guard let beginProofFrame = await waitForFrame(
            transport, timeout: .seconds(20),
            where: { $0.type == .stateProof && $0.nonce == captureNonce }
        ) else {
            throw ProbeError.timedOut("begin State Proof")
        }
        timeline.append(timelineEntry(beginProofFrame))

        let proofNonce = captureNonce == 127 ? 1 : captureNonce + 1
        try transport.sendAgentDiagnosticRequest(
            kind: .capture, option: slot, nonce: Int(proofNonce)
        )
        guard let stateFrame = await waitForFrame(
            transport, timeout: .seconds(20),
            where: { $0.type == .stateProof && $0.nonce == proofNonce }
        ) else {
            throw ProbeError.timedOut("slot State Proof")
        }
        timeline.append(timelineEntry(stateFrame))
        let stateProof = try AgentDiagnosticStateProof(frame: stateFrame)

        guard let renderFrame = await waitForFrame(
            transport, timeout: .seconds(20),
            where: { $0.type == .renderProof && $0.nonce == proofNonce }
        ) else {
            throw ProbeError.timedOut("slot Render Proof")
        }
        timeline.append(timelineEntry(renderFrame))
        let renderProof = try AgentDiagnosticRenderProof(frame: renderFrame)

        let counterNonce = proofNonce == 127 ? 1 : proofNonce + 1
        var pages: [UInt8: AgentDiagnosticCounterPage] = [:]
        let counterPageLimit: UInt8 = hello.supportsAgentWireV2 ? 4 : 3
        for page in UInt8(0)...counterPageLimit {
            try transport.sendAgentDiagnosticRequest(
                kind: .counters, option: Int(page), nonce: Int(counterNonce)
            )
            guard let frame = await waitForFrame(
                transport, timeout: .seconds(15),
                where: {
                    guard $0.type == .counters, $0.nonce == counterNonce,
                          let decoded = try? AgentDiagnosticCounterPage(frame: $0) else {
                        return false
                    }
                    return decoded.page == page
                }
            ) else {
                throw ProbeError.timedOut("Counters page \(page)")
            }
            timeline.append(timelineEntry(frame))
            pages[page] = try AgentDiagnosticCounterPage(frame: frame)
        }
        let counters = try AgentDiagnosticCounters(pages: pages)
        try? transport.sendAgentDiagnosticRequest(
            kind: .end, option: 0, nonce: Int(counterNonce)
        )

        try fileManager.createDirectory(at: directory, withIntermediateDirectories: false)
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        try writeJSON(
            ProbeManifest(createdAt: Date(), productName: product, slot: slot, firmware: hello),
            named: "manifest.json", to: directory, encoder: encoder
        )
        try writeJSON(expected, named: "expected-state.json", to: directory, encoder: encoder)
        try writeJSON(stateProof, named: "firmware-state.json", to: directory, encoder: encoder)
        try writeJSON(renderProof, named: "render-proof.json", to: directory, encoder: encoder)
        try writeJSON(counters, named: "counters.json", to: directory, encoder: encoder)
        var timelineData = Data()
        for event in timeline {
            timelineData.append(try encoder.encode(event))
            timelineData.append(0x0A)
        }
        try timelineData.write(
            to: directory.appendingPathComponent("timeline.jsonl"), options: .atomic
        )
        print("Diagnostic export written to \(directory.path)")
    }

    private static func exportUSBDiagnostics(
        to directory: URL,
        slot: Int,
        expected: AgentDiagnosticState
    ) async throws {
        let fileManager = FileManager.default
        guard !fileManager.fileExists(atPath: directory.path) else {
            throw ProbeError.outputExists(directory.path)
        }
        guard expected.synced, expected.activeKeyCount > 0 else {
            throw ProbeError.invalidArguments(
                "USB diagnostic export requires a synced expected state"
            )
        }
        let usbExpected = try AgentDiagnosticState(
            states: expected.states.enumerated().map {
                $0.offset < CodexMicroSnapshot.slotCount ? $0.element : .off
            },
            activeKeyCount: min(expected.activeKeyCount, CodexMicroSnapshot.slotCount),
            features: expected.features,
            selectedKey: expected.selectedKey.flatMap {
                $0 < CodexMicroSnapshot.slotCount ? $0 : nil
            },
            events: expected.events.enumerated().map {
                $0.offset < CodexMicroSnapshot.slotCount ? $0.element : nil
            },
            synced: expected.synced,
            wireCapability: .auto
        )
        let transport = EnhancedNuPhyHIDTransport()
        print("Waiting for Air60 V2 USB Raw HID…")
        let product = try await waitForEnhancedConnection(transport)
        guard case .capability(let hello?, _, _) = await waitForEnhancedInput(
            transport, timeout: .seconds(5), where: {
                if case .capability = $0 { return true }
                return false
            }
        ) else {
            throw ProbeError.incompatibleFirmware
        }

        let slots: [CodexMicroSlotState] = (0..<CodexMicroSnapshot.slotCount).map { index in
            if let event = usbExpected.events[index] {
                switch event {
                case .complete: return .complete
                case .error: return .error
                case .cancelled, .notification: break
                }
            }
            switch usbExpected.states[index] {
            case .off: return .idle
            case .working: return .thinking
            case .waiting: return .requiresInput
            case .attention: return .error
            }
        }
        let selected = usbExpected.selectedKey.flatMap {
            $0 < CodexMicroSnapshot.slotCount ? $0 : nil
        }
        let snapshot = try CodexMicroSnapshot(
            generation: UInt32(
                truncatingIfNeeded: Int64(Date().timeIntervalSince1970 * 1_000)
            ),
            slots: slots,
            selectedSlot: selected
        )
        var features = LightingFeatureFlags()
        if usbExpected.features.contains(.slotLights) { features.insert(.slotLights) }
        if usbExpected.features.contains(.statusBar) { features.insert(.statusBar) }
        if usbExpected.features.contains(.taskSwitching) { features.insert(.taskSwitching) }
        let physical = try PhysicalAgentKeySnapshot(
            generation: snapshot.generation,
            managedMask: UInt16((1 << usbExpected.activeKeyCount) - 1),
            states: slots.map { UnifiedAgentState(rawValue: String(describing: $0)) ?? .unassigned } + Array(repeating: .unassigned, count: 4),
            selectedKey: selected
        )
        let packet = try LightingPacketV3.snapshot(physical, features: features, brightnessLevel: 15)
        try transport.send(packet)
        guard case .acknowledgment = await waitForEnhancedInput(
            transport, timeout: .seconds(5), where: {
                if case .acknowledgment = $0 { return true }
                return false
            }
        ) else {
            throw ProbeError.timedOut("USB Lighting v2 snapshot ACK")
        }

        var timeline = [ProbeTimelineEntry(
            wallClock: Date(),
            monotonicMs: UInt64(ProcessInfo.processInfo.systemUptime * 1_000),
            frameType: "hello",
            nonce: 0,
            payloadHex: String(format: "%02X%04X%02X%08X",
                hello.schema, hello.firmwareBootId, hello.capability.rawValue,
                hello.firmwareBuildId)
        )]
        let captureNonce = UInt8.random(in: 1...127)
        try transport.sendAgentDiagnosticRequest(
            kind: .begin, option: 0, nonce: Int(captureNonce)
        )
        guard let beginFrame = await waitForEnhancedDiagnosticFrame(
            transport, timeout: .seconds(5), type: .stateProof, nonce: captureNonce
        ) else { throw ProbeError.timedOut("USB begin State Proof") }
        timeline.append(timelineEntry(beginFrame))

        let proofNonce = captureNonce == 127 ? 1 : captureNonce + 1
        try transport.sendAgentDiagnosticRequest(
            kind: .capture, option: slot, nonce: Int(proofNonce)
        )
        guard let stateFrame = await waitForEnhancedDiagnosticFrame(
            transport, timeout: .seconds(5), type: .stateProof, nonce: proofNonce
        ) else { throw ProbeError.timedOut("USB slot State Proof") }
        timeline.append(timelineEntry(stateFrame))
        let stateProof = try AgentDiagnosticStateProof(frame: stateFrame)
        guard let renderFrame = await waitForEnhancedDiagnosticFrame(
            transport, timeout: .seconds(5), type: .renderProof, nonce: proofNonce
        ) else { throw ProbeError.timedOut("USB slot Render Proof") }
        timeline.append(timelineEntry(renderFrame))
        let renderProof = try AgentDiagnosticRenderProof(frame: renderFrame)

        let counterNonce = proofNonce == 127 ? 1 : proofNonce + 1
        var pages: [UInt8: AgentDiagnosticCounterPage] = [:]
        let counterPageLimit: UInt8 = hello.supportsAgentWireV2 ? 4 : 3
        for page in UInt8(0)...counterPageLimit {
            try transport.sendAgentDiagnosticRequest(
                kind: .counters, option: Int(page), nonce: Int(counterNonce)
            )
            guard let frame = await waitForEnhancedDiagnosticFrame(
                transport, timeout: .seconds(5), type: .counters, nonce: counterNonce
            ) else { throw ProbeError.timedOut("USB Counters page \(page)") }
            let decoded = try AgentDiagnosticCounterPage(frame: frame)
            guard decoded.page == page else {
                throw ProbeError.timedOut("ordered USB Counters page \(page)")
            }
            timeline.append(timelineEntry(frame))
            pages[page] = decoded
        }
        let counters = try AgentDiagnosticCounters(pages: pages)
        try? transport.sendAgentDiagnosticRequest(
            kind: .end, option: 0, nonce: Int(counterNonce)
        )

        try fileManager.createDirectory(at: directory, withIntermediateDirectories: false)
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        try writeJSON(
            ProbeManifest(createdAt: Date(), productName: product, slot: slot, firmware: hello),
            named: "manifest.json", to: directory, encoder: encoder
        )
        try writeJSON(usbExpected, named: "expected-state.json", to: directory, encoder: encoder)
        try writeJSON(stateProof, named: "firmware-state.json", to: directory, encoder: encoder)
        try writeJSON(renderProof, named: "render-proof.json", to: directory, encoder: encoder)
        try writeJSON(counters, named: "counters.json", to: directory, encoder: encoder)
        var timelineData = Data()
        for event in timeline {
            timelineData.append(try encoder.encode(event))
            timelineData.append(0x0A)
        }
        try timelineData.write(
            to: directory.appendingPathComponent("timeline.jsonl"), options: .atomic
        )
        print("USB diagnostic export written to \(directory.path)")
    }

    private static func inspectUSBCounters() async throws {
        let transport = EnhancedNuPhyHIDTransport()
        let product = try await waitForEnhancedConnection(transport)
        guard case .capability(let hello?, let previousBLESessionSummary?, _) =
            await waitForEnhancedInput(
            transport, timeout: .seconds(5), where: {
                if case .capability = $0 { return true }
                return false
            }
        ) else { throw ProbeError.incompatibleFirmware }
        let nonce = UInt8.random(in: 1...127)
        try transport.sendAgentDiagnosticRequest(kind: .begin, option: 0, nonce: Int(nonce))
        guard let stateFrame = await waitForEnhancedDiagnosticFrame(
            transport, timeout: .seconds(5), type: .stateProof, nonce: nonce
        ) else { throw ProbeError.timedOut("USB inspection State Proof") }
        let stateProof = try AgentDiagnosticStateProof(frame: stateFrame)
        let counterNonce = nonce == 127 ? 1 : nonce + 1
        var pages: [UInt8: AgentDiagnosticCounterPage] = [:]
        let counterPageLimit: UInt8 = hello.supportsAgentWireV2 ? 4 : 3
        for page in UInt8(0)...counterPageLimit {
            try transport.sendAgentDiagnosticRequest(
                kind: .counters, option: Int(page), nonce: Int(counterNonce)
            )
            guard let frame = await waitForEnhancedDiagnosticFrame(
                transport, timeout: .seconds(5), type: .counters, nonce: counterNonce
            ) else { throw ProbeError.timedOut("USB inspection Counters page \(page)") }
            let decoded = try AgentDiagnosticCounterPage(frame: frame)
            guard decoded.page == page else {
                throw ProbeError.timedOut("ordered USB inspection Counters page \(page)")
            }
            pages[page] = decoded
        }
        let counters = try AgentDiagnosticCounters(pages: pages)
        try? transport.sendAgentDiagnosticRequest(
            kind: .end, option: 0, nonce: Int(counterNonce)
        )
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        var data = try encoder.encode(USBInspection(
            productName: product,
            firmware: hello,
            stateProof: stateProof,
            counters: counters,
            previousBLESessionSummary: previousBLESessionSummary
        ))
        data.append(0x0A)
        FileHandle.standardOutput.write(data)
    }

    private static func ensureBluetoothHIDAccess() throws {
        guard NuPhyHIDTransport.accessState != .granted else { return }
        _ = NuPhyHIDTransport.requestAccess()
        guard NuPhyHIDTransport.accessState == .granted else {
            throw NuPhyHIDError.permissionDenied
        }
    }

    private static func waitForEnhancedConnection(
        _ transport: EnhancedNuPhyHIDTransport
    ) async throws -> String {
        guard let state = await firstMatching(
            in: transport.connectionStates, timeout: .seconds(5), where: {
                switch $0 {
                case .connected, .incompatible: true
                default: false
                }
            }
        ) else {
            throw ProbeError.timedOut("USB Raw HID connection")
        }
        switch state {
        case .connected(let product, _): return product
        case .incompatible: throw ProbeError.incompatibleFirmware
        default: throw ProbeError.timedOut("USB Raw HID connection")
        }
    }

    private static func firstMatching<Value: Sendable>(
        in stream: AsyncStream<Value>,
        timeout: Duration,
        where predicate: @escaping @Sendable (Value) -> Bool
    ) async -> Value? {
        let result = AsyncFirstResult<Value>()
        let streamTask = Task {
            for await value in stream {
                if predicate(value) {
                    result.resolve(value)
                    return
                }
                if Task.isCancelled { return }
            }
            result.resolve(nil)
        }
        let timeoutTask = Task {
            try? await Task.sleep(for: timeout)
            guard !Task.isCancelled else { return }
            result.resolve(nil)
        }
        let value = await withCheckedContinuation { result.install($0) }
        streamTask.cancel()
        timeoutTask.cancel()
        return value
    }

    private static func waitForEnhancedInput(
        _ transport: EnhancedNuPhyHIDTransport,
        timeout: Duration,
        where predicate: @escaping @Sendable (EnhancedHIDInput) -> Bool
    ) async -> EnhancedHIDInput? {
        await firstMatching(in: transport.inputs, timeout: timeout, where: predicate)
    }

    private static func waitForEnhancedDiagnosticFrame(
        _ transport: EnhancedNuPhyHIDTransport,
        timeout: Duration,
        type: AgentDiagnosticFrameType,
        nonce: UInt8
    ) async -> AgentDiagnosticFrame? {
        guard case .diagnostic(.frame(let frame)) = await waitForEnhancedInput(
            transport, timeout: timeout, where: {
                guard case .diagnostic(.frame(let frame)) = $0 else { return false }
                return frame.type == type && frame.nonce == nonce
            }
        ) else { return nil }
        return frame
    }

    private static func waitForReadyConnection(_ transport: NuPhyHIDTransport) async throws -> String {
        for await state in transport.connectionStates {
            switch state {
            case .connected(let product, .ready): return product
            case .unavailable(let error): throw error
            default: continue
            }
        }
        throw ProbeError.timedOut("keyboard connection")
    }

    private static func waitForFrame(
        _ transport: NuPhyHIDTransport,
        timeout: Duration,
        where predicate: @escaping @Sendable (AgentDiagnosticFrame) -> Bool
    ) async -> AgentDiagnosticFrame? {
        await withTaskGroup(of: AgentDiagnosticFrame?.self) { group in
            group.addTask {
                for await event in transport.diagnosticEvents {
                    guard !Task.isCancelled else { return nil }
                    if case .frame(let frame) = event, predicate(frame) { return frame }
                }
                return nil
            }
            group.addTask {
                try? await Task.sleep(for: timeout)
                return nil
            }
            let result = await group.next() ?? nil
            group.cancelAll()
            return result
        }
    }

    private static func waitForAcknowledgment(
        _ transport: NuPhyHIDTransport,
        timeout: Duration
    ) async -> Bool {
        await withTaskGroup(of: Bool.self) { group in
            group.addTask {
                for await active in transport.enhancedAcknowledgments where active { return true }
                return false
            }
            group.addTask {
                try? await Task.sleep(for: timeout)
                return false
            }
            let result = await group.next() ?? false
            group.cancelAll()
            return result
        }
    }

    private static func expectedState(in arguments: [String]) throws -> AgentDiagnosticState {
        if let index = arguments.firstIndex(of: "--expected-state") {
            guard index + 1 < arguments.count else {
                throw ProbeError.invalidArguments("--expected-state requires 28 hex characters")
            }
            let hex = arguments[index + 1]
            guard hex.count == AgentDiagnosticState.byteCount * 2 else {
                throw ProbeError.invalidArguments("expected state must be exactly 14 bytes")
            }
            var bytes: [UInt8] = []
            var cursor = hex.startIndex
            while cursor < hex.endIndex {
                let end = hex.index(cursor, offsetBy: 2)
                guard let byte = UInt8(hex[cursor..<end], radix: 16) else {
                    throw ProbeError.invalidArguments("expected state contains non-hex characters")
                }
                bytes.append(byte)
                cursor = end
            }
            return try AgentDiagnosticState.decodeCanonicalBytes(bytes)
        }
        let capability: AgentDiagnosticWireCapability =
            NuPhyHIDTransport.configuredAgentWireCapability == .full8Bit ? .full8Bit : .safe5Bit
        return try AgentDiagnosticState(
            states: Array(repeating: .off, count: AgentDiagnosticState.keyCount),
            activeKeyCount: 6,
            features: [.slotLights, .statusBar, .taskSwitching],
            selectedKey: nil,
            synced: true,
            wireCapability: capability
        )
    }

    private static func optionInt(
        _ option: String,
        in arguments: [String],
        default defaultValue: Int,
        range: ClosedRange<Int>
    ) throws -> Int {
        guard let index = arguments.firstIndex(of: option) else { return defaultValue }
        guard index + 1 < arguments.count,
              let value = Int(arguments[index + 1]), range.contains(value) else {
            throw ProbeError.invalidArguments("\(option) must be in \(range)")
        }
        return value
    }

    private static func timelineEntry(_ frame: AgentDiagnosticFrame) -> ProbeTimelineEntry {
        .init(
            wallClock: Date(),
            monotonicMs: UInt64(ProcessInfo.processInfo.systemUptime * 1_000),
            frameType: String(describing: frame.type),
            nonce: frame.nonce,
            payloadHex: frame.payload.map { String(format: "%02X", $0) }.joined()
        )
    }

    private static func writeJSON<T: Encodable>(
        _ value: T,
        named name: String,
        to directory: URL,
        encoder: JSONEncoder
    ) throws {
        var data = try encoder.encode(value)
        data.append(0x0A)
        try data.write(to: directory.appendingPathComponent(name), options: .atomic)
    }
}
