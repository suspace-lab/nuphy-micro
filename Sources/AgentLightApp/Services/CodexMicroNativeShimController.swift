import AgentLightCore
import Darwin
import Foundation

enum CodexMicroNativeShimStatus: Equatable, Sendable {
    case stopped
    case launching
    case waitingForChatGPT
    case connected
    case incompatible
    case failed(String)

    var isRunning: Bool {
        switch self {
        case .launching, .waitingForChatGPT, .connected, .incompatible: true
        case .stopped, .failed: false
        }
    }
}

private enum CodexMicroServerEvent: Sendable {
    case connectionChanged(Bool)
    case report([UInt8])
    case keyBrightnessChanged(Int)
}

@MainActor
final class CodexMicroNativeShimController {
    var onStatusChanged: ((CodexMicroNativeShimStatus) -> Void)?
    var onSnapshotChanged: ((CodexMicroSnapshot?, Bool) -> Void)?
    var onKeyBrightnessChanged: ((Int) -> Void)?

    private let source = CodexMicroSource()
    private let launcher = CodexMicroShimLauncher()
    private let replayStore: CodexMicroReplayFixtureStore
    private let server: CodexMicroShimDeviceServer
    private let serverEventContinuation: AsyncStream<CodexMicroServerEvent>.Continuation
    private var serverEventTask: Task<Void, Never>?
    private var disconnectClearTask: Task<Void, Never>?
    private var deviceConnected = false
    private var latestLiveSnapshot: CodexMicroSnapshot?
    private var isReplayingFixture = false
    private(set) var status: CodexMicroNativeShimStatus = .stopped
    private(set) var isRecordingReplay = false

    init(replayStore: CodexMicroReplayFixtureStore = .init()) {
        self.replayStore = replayStore
        let path = "/tmp/nuphymicro-codex-micro-\(Darwin.getuid())/device.sock"
        let serverEvents = AsyncStream<CodexMicroServerEvent>.makeStream()
        serverEventContinuation = serverEvents.continuation
        server = CodexMicroShimDeviceServer(socketPath: path)
        server.onConnectionChanged = { [serverEventContinuation] connected in
            serverEventContinuation.yield(.connectionChanged(connected))
        }
        // The socket delivers frames in order. Yield synchronously into one
        // stream so multi-frame JSON messages cannot be reordered by a flock
        // of independently scheduled Tasks during rapid lighting updates.
        server.onReport = { [serverEventContinuation] report in
            serverEventContinuation.yield(.report(report))
        }
        server.onKeyBrightnessChanged = { [serverEventContinuation] percent in
            serverEventContinuation.yield(.keyBrightnessChanged(percent))
        }
        serverEventTask = Task { [weak self, stream = serverEvents.stream] in
            for await event in stream {
                guard let self else { return }
                switch event {
                case .connectionChanged(let connected):
                    await self.connectionChanged(connected)
                case .report(let report):
                    await self.ingest(report)
                case .keyBrightnessChanged(let percent):
                    self.onKeyBrightnessChanged?(percent)
                }
            }
        }
    }

    deinit {
        serverEventContinuation.finish()
        serverEventTask?.cancel()
        disconnectClearTask?.cancel()
    }

    func start() async {
        guard !status.isRunning else { return }
        setStatus(.launching)
        do {
            await source.beginSync()
            try server.start()
            try await launcher.launch(socketPath: server.socketPath)
            if status == .launching { setStatus(.waitingForChatGPT) }
        } catch {
            server.stop()
            await launcher.stop(reopenNormally: false)
            _ = await source.disconnect()
            setStatus(.failed(error.localizedDescription))
        }
    }

    func stop(reopenChatGPT: Bool = true) async {
        disconnectClearTask?.cancel()
        disconnectClearTask = nil
        deviceConnected = false
        await launcher.stop(reopenNormally: reopenChatGPT)
        server.stop()
        _ = await source.disconnect()
        latestLiveSnapshot = nil
        onSnapshotChanged?(nil, false)
        setStatus(.stopped)
    }

    func selectSlot(_ slot: Int) throws {
        guard (0..<CodexMicroSnapshot.slotCount).contains(slot) else {
            throw CodexMicroStateError.invalidSelectedSlot(slot)
        }
        try server.sendAgentKey(slot: slot)
    }

    var hasReplayFixture: Bool { replayStore.exists }

    func replayRecordedSequence() async throws {
        let fixture = try replayStore.load()
        guard !fixture.samples.isEmpty else {
            throw CocoaError(.fileReadCorruptFile)
        }
        isReplayingFixture = true
        defer {
            isReplayingFixture = false
            // A replay is a diagnostic overlay, not a new live source. Restore
            // the newest live snapshot afterwards, or release lighting when no
            // shim source is connected, so its final frame cannot be kept alive
            // indefinitely by the Bluetooth heartbeat.
            onSnapshotChanged?(latestLiveSnapshot, false)
        }
        var previousDate: Date?
        for sample in fixture.samples {
            if let previousDate {
                let accelerated = sample.capturedAt.timeIntervalSince(previousDate) / 10
                let delay = min(0.5, max(0, accelerated))
                if delay > 0 {
                    try await Task.sleep(for: .milliseconds(Int(delay * 1_000)))
                }
            }
            onSnapshotChanged?(sample.snapshot, true)
            previousDate = sample.capturedAt
        }
    }

    func beginReplayRecording() async throws {
        try replayStore.beginRecording()
        isRecordingReplay = true
        guard !status.isRunning else { return }
        await source.beginSync()
        try server.start()
        setStatus(.waitingForChatGPT)
    }

    func endReplayRecording() {
        isRecordingReplay = false
    }

    func updateDeviceStatus(batteryPercent: Int, isCharging: Bool) {
        server.updateDeviceStatus(.init(
            batteryPercent: min(100, max(0, batteryPercent)),
            isCharging: isCharging
        ))
    }

    func shutdownImmediately() {
        launcher.terminateImmediately()
        server.stop()
    }

    private func connectionChanged(_ connected: Bool) async {
        if connected {
            deviceConnected = true
            disconnectClearTask?.cancel()
            disconnectClearTask = nil
            // Opening the socket is the observable equivalent of ChatGPT
            // opening the synthetic HID. A lighting update may legitimately
            // arrive later (for example when the first task is created), so
            // do not keep reporting that the device is still unopened.
            setStatus(.connected)
        } else if status.isRunning {
            deviceConnected = false
            /* Reset framing immediately so a re-opened HID session starts
             * cleanly, but retain the last complete lighting snapshot across
             * a short Electron/HID reconnect. Clearing it immediately sends a
             * firmware release and produces the visible one-second dropout
             * reported during otherwise healthy sessions. */
            _ = await source.disconnect()
            await source.beginSync()
            disconnectClearTask?.cancel()
            disconnectClearTask = Task { [weak self] in
                do {
                    try await Task.sleep(for: .seconds(2))
                } catch {
                    return
                }
                guard let self, !deviceConnected, status.isRunning else { return }
                latestLiveSnapshot = nil
                onSnapshotChanged?(nil, false)
                setStatus(.waitingForChatGPT)
                disconnectClearTask = nil
            }
        }
    }

    private func ingest(_ report: [UInt8]) async {
        disconnectClearTask?.cancel()
        disconnectClearTask = nil
        let updates = await source.ingest(report: report)
        if await source.status == .incompatible {
            latestLiveSnapshot = nil
            onSnapshotChanged?(nil, false)
            setStatus(.incompatible)
            return
        }
        for update in updates {
            if isRecordingReplay {
                try? replayStore.append(update.snapshot)
            }
            latestLiveSnapshot = update.snapshot
            if !isReplayingFixture {
                onSnapshotChanged?(update.snapshot, false)
            }
            setStatus(.connected)
        }
    }

    private func setStatus(_ newStatus: CodexMicroNativeShimStatus) {
        guard status != newStatus else { return }
        status = newStatus
        onStatusChanged?(newStatus)
    }
}
