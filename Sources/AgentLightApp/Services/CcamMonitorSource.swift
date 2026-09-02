import AgentLightCore
import Foundation
import OSLog

private let ccamLogger = Logger(
    subsystem: "com.qiaosu.NuphyMicro",
    category: "AgentMonitoring"
)

enum CcamMonitorSourceStatus: Equatable, Sendable {
    case unavailable
    case available
}

struct CcamMonitorSourceConfiguration: Equatable, Sendable {
    var baseURL: URL
    var token: String?
    var pollInterval: Duration
    var terminalRetention: TimeInterval

    static var localDefault: Self {
        let environment = ProcessInfo.processInfo.environment
        let baseURL = environment["CCAM_URL"].flatMap(URL.init(string:))
            ?? URL(string: "http://127.0.0.1:4820")!
        return Self(
            baseURL: baseURL,
            token: environment["CCAM_TOKEN"] ?? environment["DASHBOARD_TOKEN"],
            pollInterval: .seconds(5),
            terminalRetention: 30
        )
    }
}

/// Optional compatibility boundary for an independently installed and running
/// CCAM instance. This source only consumes CCAM's loopback API; it never
/// installs, starts, embeds, or supervises a CCAM runtime.
///
/// REST supplies complete snapshots and WebSocket messages are low-latency
/// invalidation signals. Unavailability is isolated to this source and never
/// fails application startup or the other monitoring sources.
actor CcamMonitorSource: MonitorSourceDriver {
    nonisolated let id = "ccam"
    nonisolated let snapshots: AsyncStream<[CcamRawSession]>
    nonisolated let observationSnapshots: AsyncStream<[UnifiedTaskObservation]>
    nonisolated let statuses: AsyncStream<CcamMonitorSourceStatus>

    private let configuration: CcamMonitorSourceConfiguration
    private let session: URLSession
    private let continuation: AsyncStream<[CcamRawSession]>.Continuation
    private let observationContinuation: AsyncStream<[UnifiedTaskObservation]>.Continuation
    private let statusContinuation: AsyncStream<CcamMonitorSourceStatus>.Continuation
    private var pollingTask: Task<Void, Never>?
    private var webSocketTask: Task<Void, Never>?
    private var refreshing = false
    private(set) var status: CcamMonitorSourceStatus = .unavailable
    private var reportedStatus: CcamMonitorSourceStatus?

    init(
        configuration: CcamMonitorSourceConfiguration = .localDefault,
        session: URLSession = .shared
    ) {
        self.configuration = configuration
        self.session = session
        let stream = AsyncStream<[CcamRawSession]>.makeStream(
            bufferingPolicy: .bufferingNewest(1)
        )
        snapshots = stream.stream
        continuation = stream.continuation
        let observationStream = AsyncStream<[UnifiedTaskObservation]>.makeStream(
            bufferingPolicy: .bufferingNewest(1)
        )
        observationSnapshots = observationStream.stream
        observationContinuation = observationStream.continuation
        let statusStream = AsyncStream<CcamMonitorSourceStatus>.makeStream(
            bufferingPolicy: .bufferingNewest(1)
        )
        statuses = statusStream.stream
        statusContinuation = statusStream.continuation
        statusContinuation.yield(.unavailable)
    }

    deinit {
        pollingTask?.cancel()
        webSocketTask?.cancel()
        continuation.finish()
        observationContinuation.finish()
        statusContinuation.finish()
    }

    func start() {
        guard pollingTask == nil, webSocketTask == nil else { return }
        pollingTask = Task { [weak self] in await self?.pollLoop() }
        webSocketTask = Task { [weak self] in await self?.webSocketLoop() }
    }

    func stop() {
        pollingTask?.cancel()
        webSocketTask?.cancel()
        pollingTask = nil
        webSocketTask = nil
    }

    private func pollLoop() async {
        while !Task.isCancelled {
            await refreshOnce()
            do {
                try await Task.sleep(for: configuration.pollInterval)
            } catch {
                return
            }
        }
    }

    private func webSocketLoop() async {
        while !Task.isCancelled {
            var request = URLRequest(url: webSocketURL)
            if let token = configuration.token {
                request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
            }
            let socket = session.webSocketTask(with: request)
            socket.resume()
            do {
                while !Task.isCancelled {
                    let message = try await socket.receive()
                    guard isSessionChange(message) else { continue }
                    await refreshOnce()
                }
            } catch {
                debug("[monitor] CCAM WebSocket disconnected: \(error.localizedDescription)")
            }
            socket.cancel(with: .goingAway, reason: nil)
            do {
                try await Task.sleep(for: .seconds(2))
            } catch {
                return
            }
        }
    }

    /// Performs one capability probe/snapshot fetch. Kept internal so the
    /// external-source boundary can be verified without starting background
    /// lifecycle tasks.
    func refreshOnce() async {
        guard !refreshing else { return }
        refreshing = true
        defer { refreshing = false }
        do {
            var components = URLComponents(
                url: configuration.baseURL.appending(path: "api/sessions"),
                resolvingAgainstBaseURL: false
            )!
            components.queryItems = [
                URLQueryItem(name: "limit", value: "200"),
                URLQueryItem(name: "sort_by", value: "time"),
                URLQueryItem(name: "sort_desc", value: "true"),
            ]
            var request = URLRequest(url: components.url!)
            request.timeoutInterval = 3
            if let token = configuration.token {
                request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
            }
            let (data, response) = try await session.data(for: request)
            guard let http = response as? HTTPURLResponse, http.statusCode == 200 else {
                throw URLError(.badServerResponse)
            }
            let page = try JSONDecoder().decode(CcamSessionPage.self, from: data)
            let cutoff = Date().addingTimeInterval(-configuration.terminalRetention)
            let live = page.sessions.filter {
                $0.status?.lowercased() == "active" || $0.updatedAt >= cutoff
            }
            continuation.yield(live)
            let codex = live.filter { $0.provider.lowercased() == "codex" }
                .map(CcamCodexAdapter.adapt)
            let claude = live.filter {
                ["claude", "claude-code"].contains($0.provider.lowercased())
            }.map(CcamClaudeCodeAdapter.adapt)
            observationContinuation.yield(codex + claude)
            setStatus(.available)
            debug("[monitor] CCAM snapshot sessions=\(live.count)")
        } catch {
            setStatus(.unavailable, error: error)
        }
    }

    private var webSocketURL: URL {
        var components = URLComponents(
            url: configuration.baseURL.appending(path: "ws"),
            resolvingAgainstBaseURL: false
        )!
        components.scheme = components.scheme == "https" ? "wss" : "ws"
        if let token = configuration.token {
            components.queryItems = [URLQueryItem(name: "token", value: token)]
        }
        return components.url!
    }

    private func isSessionChange(_ message: URLSessionWebSocketTask.Message) -> Bool {
        let data: Data
        switch message {
        case .data(let value): data = value
        case .string(let value): data = Data(value.utf8)
        @unknown default: return false
        }
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let type = object["type"] as? String else { return false }
        return type.hasPrefix("session_") || type.hasPrefix("session.")
            || type == "remote_data.updated"
    }

    private func debug(_ message: String) {
        guard ProcessInfo.processInfo.environment["NUPHY_MICRO_AGENT_DEBUG"] == "1" else {
            return
        }
        ccamLogger.debug("\(message, privacy: .public)")
    }

    private func setStatus(_ newStatus: CcamMonitorSourceStatus, error: Error? = nil) {
        let changed = status != newStatus
        status = newStatus
        if changed { statusContinuation.yield(newStatus) }
        guard reportedStatus != newStatus else { return }
        reportedStatus = newStatus
        switch newStatus {
        case .available:
            ccamLogger.info("[ccam] external source available")
        case .unavailable:
            let detail = error?.localizedDescription ?? "endpoint unavailable"
            ccamLogger.notice("[ccam] external source unavailable: \(detail, privacy: .public)")
        }
    }
}
