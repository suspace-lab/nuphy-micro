import Foundation

public struct MonitorObservationBatch: Equatable, Sendable {
    public let driverID: String
    public let observations: [UnifiedTaskObservation]

    public init(driverID: String, observations: [UnifiedTaskObservation]) {
        self.driverID = driverID
        self.observations = observations
    }
}

public protocol MonitorSourceDriver: Sendable {
    var id: String { get }
    var observationSnapshots: AsyncStream<[UnifiedTaskObservation]> { get }
    func start() async
    func stop() async
}

public actor BufferedMonitorSourceDriver: MonitorSourceDriver {
    public nonisolated let id: String
    public nonisolated let observationSnapshots: AsyncStream<[UnifiedTaskObservation]>
    private let continuation: AsyncStream<[UnifiedTaskObservation]>.Continuation

    public init(id: String) {
        self.id = id
        let stream = AsyncStream<[UnifiedTaskObservation]>.makeStream(
            bufferingPolicy: .bufferingNewest(1)
        )
        observationSnapshots = stream.stream
        continuation = stream.continuation
    }

    public func start() async {}
    public func stop() async { continuation.finish() }
    public func publish(_ observations: [UnifiedTaskObservation]) {
        continuation.yield(observations)
    }
}

public actor MonitorRegistry {
    public nonisolated let batches: AsyncStream<MonitorObservationBatch>
    private let drivers: [any MonitorSourceDriver]
    private let continuation: AsyncStream<MonitorObservationBatch>.Continuation
    private var observationTasks: [Task<Void, Never>] = []

    public init(drivers: [any MonitorSourceDriver]) {
        self.drivers = drivers
        let stream = AsyncStream<MonitorObservationBatch>.makeStream(
            bufferingPolicy: .bufferingNewest(max(1, drivers.count * 2))
        )
        batches = stream.stream
        continuation = stream.continuation
    }

    public func start() async {
        guard observationTasks.isEmpty else { return }
        for driver in drivers {
            let task = Task { [continuation] in
                for await observations in driver.observationSnapshots {
                    guard !Task.isCancelled else { return }
                    continuation.yield(.init(driverID: driver.id, observations: observations))
                }
            }
            observationTasks.append(task)
        }
        await withTaskGroup(of: Void.self) { group in
            for driver in drivers { group.addTask { await driver.start() } }
        }
    }

    public func stop() async {
        observationTasks.forEach { $0.cancel() }
        observationTasks.removeAll()
        await withTaskGroup(of: Void.self) { group in
            for driver in drivers { group.addTask { await driver.stop() } }
        }
    }
}
