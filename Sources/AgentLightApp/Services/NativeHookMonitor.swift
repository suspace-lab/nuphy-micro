import AgentLightCore
import Darwin
import Foundation
import OSLog

private let nativeHookLogger = Logger(
    subsystem: "com.qiaosu.NuphyMicro",
    category: "NativeHookMonitor"
)

enum NativeHookSocketError: Error, LocalizedError {
    case socketPathTooLong
    case systemCall(String, String)

    var errorDescription: String? {
        switch self {
        case .socketPathTooLong: "Native hook socket path is too long"
        case let .systemCall(operation, message): "Native hook \(operation) failed: \(message)"
        }
    }
}

final class NativeHookSocketServer: @unchecked Sendable {
    let socketPath: String
    var onEvent: (@Sendable (NativeHookEvent) -> Void)?

    private let lock = NSLock()
    private let queue = DispatchQueue(label: "com.qiaosu.NuphyMicro.native-hooks.accept")
    private let clientQueue = DispatchQueue(
        label: "com.qiaosu.NuphyMicro.native-hooks.clients",
        attributes: .concurrent
    )
    private var ownershipDescriptor: Int32 = -1
    private var descriptor: Int32 = -1
    private var running = false

    init(socketPath: String) { self.socketPath = socketPath }
    deinit { stop() }

    func start() throws {
        lock.lock()
        defer { lock.unlock() }
        guard !running else { return }
        let directory = URL(fileURLWithPath: socketPath).deletingLastPathComponent()
        try FileManager.default.createDirectory(
            at: directory,
            withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700]
        )
        try? FileManager.default.setAttributes(
            [.posixPermissions: 0o700], ofItemAtPath: directory.path
        )
        let ownership = Darwin.open(socketPath + ".lock", O_CREAT | O_RDWR, 0o600)
        guard ownership >= 0 else { throw systemError("ownership open") }
        guard flock(ownership, LOCK_EX | LOCK_NB) == 0 else {
            Darwin.close(ownership)
            throw NativeHookSocketError.systemCall("ownership", "Another listener owns this socket")
        }
        var installed = false
        defer {
            if !installed { _ = flock(ownership, LOCK_UN); Darwin.close(ownership) }
        }
        _ = Darwin.unlink(socketPath)

        let pathBytes = Array(socketPath.utf8CString)
        var address = sockaddr_un()
        let capacity = MemoryLayout.size(ofValue: address.sun_path)
        guard pathBytes.count <= capacity else { throw NativeHookSocketError.socketPathTooLong }
        let listener = Darwin.socket(AF_UNIX, SOCK_STREAM, 0)
        guard listener >= 0 else { throw systemError("socket") }
        address.sun_family = sa_family_t(AF_UNIX)
        withUnsafeMutablePointer(to: &address.sun_path) { tuplePointer in
            tuplePointer.withMemoryRebound(to: CChar.self, capacity: capacity) { pointer in
                for (index, byte) in pathBytes.enumerated() { pointer[index] = byte }
            }
        }
        let offset = MemoryLayout<sockaddr_un>.offset(of: \sockaddr_un.sun_path) ?? 0
        let bound = withUnsafePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.bind(listener, $0, socklen_t(offset + pathBytes.count))
            }
        }
        guard bound == 0 else {
            let error = systemError("bind")
            Darwin.close(listener)
            throw error
        }
        guard Darwin.listen(listener, 32) == 0 else {
            let error = systemError("listen")
            Darwin.close(listener)
            _ = Darwin.unlink(socketPath)
            throw error
        }
        _ = Darwin.chmod(socketPath, S_IRUSR | S_IWUSR)
        descriptor = listener
        ownershipDescriptor = ownership
        installed = true
        running = true
        queue.async { [weak self] in self?.acceptLoop() }
    }

    func stop() {
        lock.withLock {
            guard descriptor >= 0 else { return }
            running = false
            Darwin.shutdown(descriptor, SHUT_RDWR)
            Darwin.close(descriptor)
            descriptor = -1
            // Only the successfully bound owner may remove this path.
            _ = Darwin.unlink(socketPath)
            _ = flock(ownershipDescriptor, LOCK_UN)
            Darwin.close(ownershipDescriptor)
            ownershipDescriptor = -1
        }
    }

    private func acceptLoop() {
        while lock.withLock({ running }) {
            let listener = lock.withLock { descriptor }
            guard listener >= 0 else { return }
            let client = Darwin.accept(listener, nil, nil)
            if client < 0 {
                if errno == EINTR { continue }
                return
            }
            clientQueue.async { [weak self] in self?.receive(client) }
        }
    }

    private func receive(_ client: Int32) {
        defer { Darwin.close(client) }
        var payload = Data()
        var bytes = [UInt8](repeating: 0, count: 8_192)
        while payload.count <= NativeHookBridgeClient.maximumPayloadSize {
            let count = Darwin.recv(client, &bytes, bytes.count, 0)
            if count < 0, errno == EINTR { continue }
            guard count > 0 else { break }
            payload.append(contentsOf: bytes.prefix(count))
            if payload.last == 0x0a { break }
        }
        guard payload.count <= NativeHookBridgeClient.maximumPayloadSize else { return }
        if payload.last == 0x0a { payload.removeLast() }
        guard let event = try? JSONDecoder().decode(NativeHookEvent.self, from: payload) else { return }
        onEvent?(event)
    }

    private func systemError(_ operation: String) -> NativeHookSocketError {
        .systemCall(operation, String(cString: strerror(errno)))
    }
}

actor NativeHookMonitor: MonitorSourceDriver {
    nonisolated let id = AgentObservationSource.nativeHooks.rawValue
    nonisolated let observationSnapshots: AsyncStream<[UnifiedTaskObservation]>
    nonisolated let triggerSnapshots: AsyncStream<[NativeHookTriggerRecord]>
    static let triggerHistoryLimit = 100
    let socketPath: String

    private let server: NativeHookSocketServer
    private let continuation: AsyncStream<[UnifiedTaskObservation]>.Continuation
    private var observations: [String: UnifiedTaskObservation] = [:]
    private let triggerContinuation: AsyncStream<[NativeHookTriggerRecord]>.Continuation
    private var triggerHistory: [NativeHookTriggerRecord] = []
    private var titleStore: CodexHookTitleStore
    private var titleRefreshTask: Task<Void, Never>?
    private(set) var available = false

    init(socketPath: String = NuphyMicroPaths.nativeHookSocketPath, titleStore: CodexHookTitleStore = .init()) {
        self.titleStore = titleStore
        self.socketPath = socketPath
        server = NativeHookSocketServer(socketPath: socketPath)
        let stream = AsyncStream<[UnifiedTaskObservation]>.makeStream(
            bufferingPolicy: .bufferingNewest(1)
        )
        observationSnapshots = stream.stream
        continuation = stream.continuation
        let triggers = AsyncStream<[NativeHookTriggerRecord]>.makeStream(bufferingPolicy: .bufferingNewest(1))
        triggerSnapshots = triggers.stream
        triggerContinuation = triggers.continuation
        triggerContinuation.yield([])
        server.onEvent = { [weak self] event in
            Task { await self?.ingest(event) }
        }
    }

    func start() async {
        guard !available else { return }
        do {
            try server.start()
            available = true
            titleRefreshTask = Task { [weak self] in
                while !Task.isCancelled {
                    do { try await Task.sleep(for: .seconds(2)) } catch { return }
                    await self?.refreshTitles()
                }
            }
            nativeHookLogger.info("[native-hook] source available")
        } catch {
            available = false
            nativeHookLogger.error("[native-hook] unavailable: \(error.localizedDescription, privacy: .public)")
        }
    }

    func stop() async {
        titleRefreshTask?.cancel()
        titleRefreshTask = nil
        server.stop()
        available = false
    }

    func ingest(_ event: NativeHookEvent) {
        var observation = event.provider == .codex
            ? NativeCodexAdapter.adapt(event)
            : NativeClaudeAdapter.adapt(event)
        let title = (event.provider == .codex ? titleStore.titles()[event.sessionID] : nil) ?? observation?.title
        if let title { observation = observation?.withHookTitle(title) }
        triggerHistory.insert(NativeHookTriggerRecord(event: event, mappedState: observation?.status, title: title), at: 0)
        if triggerHistory.count > Self.triggerHistoryLimit {
            triggerHistory.removeLast(triggerHistory.count - Self.triggerHistoryLimit)
        }
        triggerContinuation.yield(triggerHistory)
        guard let observation else { return }
        let key = "\(observation.provider.rawValue):\(observation.sessionID)"
        observations[key] = event.eventName == "SessionStart"
            ? observation : observation.retainingFocus(from: observations[key])
        continuation.yield(Array(observations.values))
        if ProcessInfo.processInfo.environment["NUPHY_MICRO_AGENT_DEBUG"] == "1" {
            nativeHookLogger.debug(
                "[native-hook] \(event.provider.rawValue, privacy: .public) \(event.eventName, privacy: .public) session=\(event.sessionID, privacy: .private(mask: .hash))"
            )
        }
    }

    func currentTriggers() -> [NativeHookTriggerRecord] { triggerHistory }

    func refreshTitles() {
        let titles = titleStore.titles()
        var observationsChanged = false
        for (key, observation) in observations where observation.provider == .codex {
            if let title = titles[observation.sessionID], title != observation.title {
                observations[key] = observation.withHookTitle(title)
                observationsChanged = true
            }
        }
        var historyChanged = false
        for index in triggerHistory.indices where triggerHistory[index].provider == .codex {
            if let title = titles[triggerHistory[index].sessionID], title != triggerHistory[index].title {
                triggerHistory[index].title = title
                historyChanged = true
            }
        }
        if observationsChanged { continuation.yield(Array(observations.values)) }
        if historyChanged { triggerContinuation.yield(triggerHistory) }
    }

    func clearTriggerHistory() {
        triggerHistory.removeAll()
        triggerContinuation.yield([])
    }

    func currentObservations() -> [UnifiedTaskObservation] {
        Array(observations.values)
    }
}

private extension UnifiedTaskObservation {
    func retainingFocus(from previous: Self?) -> Self {
        guard let previous, metadata["host_bundle_id"] == nil,
              AgentTaskDestination(metadata: previous.metadata) != nil else { return self }
        var retained = metadata
        // Carry only local identity hints within the same in-memory session.
        // A new host is never combined with an old terminal TTY.
        for key in ["host_bundle_id", "terminal_tty"] where retained[key] == nil {
            retained[key] = previous.metadata[key]
        }
        return Self(source: source, channel: channel, provider: provider, sessionID: sessionID,
                    taskID: taskID, status: status, title: title, cwd: cwd, timestamp: timestamp,
                    confidence: confidence, reason: reason, unread: unread, sourceSlot: sourceSlot,
                    supportsSelection: supportsSelection, metadata: retained)
    }

    func withHookTitle(_ title: String) -> Self {
        Self(source: source, channel: channel, provider: provider, sessionID: sessionID,
             taskID: taskID, status: status, title: title, cwd: cwd, timestamp: timestamp,
             confidence: confidence, reason: reason, unread: unread, sourceSlot: sourceSlot,
             supportsSelection: supportsSelection, metadata: metadata)
    }
}

private extension NSLock {
    func withLock<T>(_ operation: () throws -> T) rethrows -> T {
        lock()
        defer { unlock() }
        return try operation()
    }
}
