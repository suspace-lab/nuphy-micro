import AgentLightCore
import Darwin
import Foundation
import OSLog

private let codeIslandLogger = Logger(
    subsystem: "com.qiaosu.NuphyMicro",
    category: "CodeIslandMonitorSource"
)

struct CodeIslandMonitorSourceConfiguration: Equatable, Sendable {
    let port: UInt16
    let path: String

    static func localDefault(environment: [String: String] = ProcessInfo.processInfo.environment) -> Self {
        let configured = environment["CODEISLAND_WEBHOOK_PORT"].flatMap(UInt16.init) ?? 48_321
        return .init(port: configured, path: "/codeisland/events")
    }
}

private enum CodeIslandWebhookServerError: LocalizedError {
    case systemCall(String, String)

    var errorDescription: String? {
        switch self {
        case let .systemCall(operation, message):
            "CodeIsland webhook \(operation) failed: \(message)"
        }
    }
}

private final class CodeIslandWebhookServer: @unchecked Sendable {
    var onPayload: (@Sendable (Data) -> Void)?

    private let requestedPort: UInt16
    private let path: String
    private let lock = NSLock()
    private let acceptQueue = DispatchQueue(label: "com.qiaosu.NuphyMicro.codeisland.accept")
    private let clientQueue = DispatchQueue(
        label: "com.qiaosu.NuphyMicro.codeisland.clients",
        attributes: .concurrent
    )
    private var descriptor: Int32 = -1
    private var running = false
    private var actualPort: UInt16 = 0

    init(port: UInt16, path: String) {
        requestedPort = port
        self.path = path
    }

    deinit { stop() }

    var port: UInt16 { lock.withLock { actualPort } }

    func start() throws {
        let listener = Darwin.socket(AF_INET, SOCK_STREAM, 0)
        guard listener >= 0 else { throw systemError("socket") }
        var yes: Int32 = 1
        _ = setsockopt(listener, SOL_SOCKET, SO_REUSEADDR, &yes, socklen_t(MemoryLayout.size(ofValue: yes)))
        _ = setsockopt(listener, SOL_SOCKET, SO_NOSIGPIPE, &yes, socklen_t(MemoryLayout.size(ofValue: yes)))

        var address = sockaddr_in()
        address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        address.sin_family = sa_family_t(AF_INET)
        address.sin_port = requestedPort.bigEndian
        address.sin_addr = in_addr(s_addr: inet_addr("127.0.0.1"))
        let bound = withUnsafePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.bind(listener, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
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
            throw error
        }
        var resolved = sockaddr_in()
        var resolvedLength = socklen_t(MemoryLayout<sockaddr_in>.size)
        withUnsafeMutablePointer(to: &resolved) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                _ = Darwin.getsockname(listener, $0, &resolvedLength)
            }
        }
        lock.withLock {
            descriptor = listener
            actualPort = UInt16(bigEndian: resolved.sin_port)
            running = true
        }
        acceptQueue.async { [weak self] in self?.acceptLoop() }
    }

    func stop() {
        let listener = lock.withLock { () -> Int32 in
            running = false
            actualPort = 0
            let value = descriptor
            descriptor = -1
            return value
        }
        if listener >= 0 {
            Darwin.shutdown(listener, SHUT_RDWR)
            Darwin.close(listener)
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
        var timeout = timeval(tv_sec: 1, tv_usec: 0)
        _ = setsockopt(
            client, SOL_SOCKET, SO_RCVTIMEO, &timeout,
            socklen_t(MemoryLayout.size(ofValue: timeout))
        )
        var bytes = [UInt8](repeating: 0, count: 8_192)
        var request = Data()
        let headerSeparator = Data("\r\n\r\n".utf8)
        var headerEnd: Data.Index?
        while request.count <= 32_768 + NativeHookBridgeClient.maximumPayloadSize {
            if headerEnd == nil, let range = request.range(of: headerSeparator) {
                headerEnd = range.upperBound
            }
            if let headerEnd,
               let contentLength = contentLength(in: request[..<headerEnd]),
               request.count >= headerEnd + contentLength {
                break
            }
            let count = Darwin.recv(client, &bytes, bytes.count, 0)
            if count < 0, errno == EINTR { continue }
            guard count > 0 else { break }
            request.append(contentsOf: bytes.prefix(count))
        }

        guard let headerEnd,
              let header = String(data: request[..<headerEnd], encoding: .utf8),
              let requestLine = header.components(separatedBy: "\r\n").first,
              requestLine == "POST \(path) HTTP/1.1" || requestLine == "POST \(path) HTTP/1.0",
              let contentLength = contentLength(in: request[..<headerEnd]),
              contentLength <= NativeHookBridgeClient.maximumPayloadSize,
              request.count >= headerEnd + contentLength
        else {
            respond(client, status: "400 Bad Request")
            return
        }
        let payload = request.subdata(in: headerEnd..<(headerEnd + contentLength))
        onPayload?(payload)
        respond(client, status: "202 Accepted")
    }

    private func contentLength(in header: Data.SubSequence) -> Int? {
        guard let text = String(data: header, encoding: .utf8) else { return nil }
        for line in text.components(separatedBy: "\r\n") {
            let parts = line.split(separator: ":", maxSplits: 1)
            if parts.count == 2,
               parts[0].trimmingCharacters(in: .whitespaces).lowercased() == "content-length" {
                return Int(parts[1].trimmingCharacters(in: .whitespaces))
            }
        }
        return nil
    }

    private func respond(_ client: Int32, status: String) {
        let response = Data("HTTP/1.1 \(status)\r\nContent-Length: 0\r\nConnection: close\r\n\r\n".utf8)
        response.withUnsafeBytes { pointer in
            _ = Darwin.send(client, pointer.baseAddress, response.count, 0)
        }
    }

    private func systemError(_ operation: String) -> CodeIslandWebhookServerError {
        .systemCall(operation, String(cString: strerror(errno)))
    }
}

actor CodeIslandMonitorSource: MonitorSourceDriver {
    nonisolated let id = AgentObservationSource.codeIsland.rawValue
    nonisolated let observationSnapshots: AsyncStream<[UnifiedTaskObservation]>

    private let configuration: CodeIslandMonitorSourceConfiguration
    private let server: CodeIslandWebhookServer
    private let continuation: AsyncStream<[UnifiedTaskObservation]>.Continuation
    private var observations: [String: UnifiedTaskObservation] = [:]
    private(set) var available = false

    init(configuration: CodeIslandMonitorSourceConfiguration = .localDefault()) {
        self.configuration = configuration
        server = CodeIslandWebhookServer(port: configuration.port, path: configuration.path)
        let stream = AsyncStream<[UnifiedTaskObservation]>.makeStream(
            bufferingPolicy: .bufferingNewest(1)
        )
        observationSnapshots = stream.stream
        continuation = stream.continuation
        server.onPayload = { [weak self] payload in
            Task { await self?.ingest(payload) }
        }
    }

    var webhookURL: URL? {
        guard server.port > 0 else { return nil }
        return URL(string: "http://127.0.0.1:\(server.port)\(configuration.path)")
    }

    func start() async {
        guard !available else { return }
        do {
            try server.start()
            available = true
            codeIslandLogger.info("[codeisland] webhook receiver available")
        } catch {
            available = false
            codeIslandLogger.notice(
                "[codeisland] source unavailable: \(error.localizedDescription, privacy: .public)"
            )
        }
    }

    func stop() async {
        server.stop()
        available = false
    }

    func ingest(_ payload: Data) {
        guard let event = try? CodeIslandWebhookEvent.decode(payload),
              let observation = CodeIslandAdapter.adapt(event)
        else { return }
        let key = "\(observation.provider.rawValue):\(observation.sessionID)"
        observations[key] = observation
        continuation.yield(Array(observations.values))
        if ProcessInfo.processInfo.environment["NUPHY_MICRO_AGENT_DEBUG"] == "1" {
            codeIslandLogger.debug(
                "[codeisland] \(event.sourceName, privacy: .public) \(event.eventName, privacy: .public) session=\(event.sessionID, privacy: .private(mask: .hash))"
            )
        }
    }

    func currentObservations() -> [UnifiedTaskObservation] {
        Array(observations.values)
    }
}

private extension NSLock {
    func withLock<T>(_ operation: () throws -> T) rethrows -> T {
        lock()
        defer { unlock() }
        return try operation()
    }
}
