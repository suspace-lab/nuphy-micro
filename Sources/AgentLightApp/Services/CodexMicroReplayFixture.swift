import AgentLightCore
import Foundation

/// A privacy-safe replay point captured after the Desktop wire message has
/// been decoded. It intentionally stores no task title, prompt, path, or
/// Desktop-internal identifier.
struct CodexMicroReplayFixture: Codable, Equatable, Sendable {
    static let schema = 2

    let schema: Int
    var samples: [Sample]

    init(samples: [Sample] = []) {
        self.schema = Self.schema
        self.samples = samples
    }

    struct Sample: Codable, Equatable, Sendable {
        let capturedAt: Date
        let snapshot: CodexMicroSnapshot
    }
}

struct CodexMicroReplayFixtureStore: Sendable {
    static var defaultURL: URL {
        NuphyMicroPaths.replayFixtureURL
    }

    let url: URL

    init(url: URL = Self.defaultURL) {
        self.url = url
    }

    var exists: Bool {
        FileManager.default.fileExists(atPath: url.path)
    }

    func beginRecording() throws {
        try write(CodexMicroReplayFixture())
    }

    func append(_ snapshot: CodexMicroSnapshot, capturedAt: Date = Date()) throws {
        var fixture = (try? load()) ?? CodexMicroReplayFixture()
        fixture.samples.append(.init(capturedAt: capturedAt, snapshot: snapshot))
        if fixture.samples.count > 256 {
            fixture.samples.removeFirst(fixture.samples.count - 256)
        }
        try write(fixture)
    }

    private func write(_ fixture: CodexMicroReplayFixture) throws {
        let directory = url.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let data = try JSONEncoder().encode(fixture)
        try data.write(to: url, options: [.atomic])
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }

    func load() throws -> CodexMicroReplayFixture {
        let fixture = try JSONDecoder().decode(
            CodexMicroReplayFixture.self,
            from: Data(contentsOf: url)
        )
        guard fixture.schema == CodexMicroReplayFixture.schema else {
            throw CocoaError(.fileReadCorruptFile)
        }
        return fixture
    }
}
