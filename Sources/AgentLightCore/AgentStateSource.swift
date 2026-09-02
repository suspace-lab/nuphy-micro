import Foundation

/// State sources publish complete normalized snapshots. They never know about
/// HID devices or slot allocation, which keeps the Codex Micro path testable
/// and leaves Huginn as an optional future source.
public protocol AgentStateSource: Sendable {
    var snapshots: AsyncStream<[UnifiedAgentSession]> { get }
    func start() async
    func stop() async
}

/// Small in-memory source used by tests and by future adapters. It is also a
/// safe placeholder for Huginn while the Codex-only product remains focused.
public actor BufferedAgentStateSource: AgentStateSource {
    public nonisolated let snapshots: AsyncStream<[UnifiedAgentSession]>
    private let continuation: AsyncStream<[UnifiedAgentSession]>.Continuation

    public init() {
        let stream = AsyncStream<[UnifiedAgentSession]>.makeStream(
            bufferingPolicy: .bufferingNewest(1)
        )
        snapshots = stream.stream
        continuation = stream.continuation
    }

    public func start() async {}

    public func stop() async {
        continuation.finish()
    }

    public func publish(_ sessions: [UnifiedAgentSession]) {
        continuation.yield(sessions)
    }
}

/// The Huginn boundary is intentionally explicit even though the helper is
/// deferred for this release. No filesystem, transcript, hook, or browser
/// state is read by this stub; a later implementation can conform without
/// changing the keyboard coordinator.
public typealias HuginnStateSource = BufferedAgentStateSource

