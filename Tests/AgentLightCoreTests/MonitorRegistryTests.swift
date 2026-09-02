import Foundation
import Testing
@testable import AgentLightCore

@Test("Monitor registry forwards independent source snapshots")
func monitorRegistryForwardsSources() async throws {
    let native = BufferedMonitorSourceDriver(id: "native-hooks")
    let ccam = BufferedMonitorSourceDriver(id: "ccam")
    let registry = MonitorRegistry(drivers: [native, ccam])
    var batches = registry.batches.makeAsyncIterator()
    await registry.start()
    defer { Task { await registry.stop() } }

    let observation = UnifiedTaskObservation(
        source: .nativeHooks,
        channel: .hook,
        provider: .codex,
        sessionID: "registry-session",
        status: .thinking
    )
    await native.publish([observation])
    let next = await batches.next()
    let batch = try #require(next)
    #expect(batch.driverID == "native-hooks")
    #expect(batch.observations == [observation])
}
