import Darwin
import Foundation

/// Prevents legacy Codex hooks from racing a connected Native Shim source.
/// A stale marker is harmless because ownership is valid only while its PID exists.
public struct CodexStateSourceGate: Sendable {
    public static var defaultURL: URL {
        AgentStateFile.defaultURL.deletingLastPathComponent()
            .appending(path: "codex-native-source.json")
    }

    public let url: URL

    public init(url: URL = Self.defaultURL) {
        self.url = url
    }

    public func activate(processID: Int32 = ProcessInfo.processInfo.processIdentifier) throws {
        let directory = url.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let marker = Marker(processID: processID)
        try JSONEncoder().encode(marker).write(to: url, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }

    public func deactivate() {
        try? FileManager.default.removeItem(at: url)
    }

    public func shouldAcceptHook(for provider: AgentProvider) -> Bool {
        guard provider == .codex else { return true }
        guard let data = try? Data(contentsOf: url),
              let marker = try? JSONDecoder().decode(Marker.self, from: data) else {
            return true
        }
        if Darwin.kill(marker.processID, 0) == 0 || errno == EPERM {
            return false
        }
        return true
    }

    private struct Marker: Codable {
        let processID: Int32
    }
}
