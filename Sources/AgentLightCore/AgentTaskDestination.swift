import Foundation

/// Local focus hints are independent of the source that owns task state.
public struct AgentTaskDestination: Equatable, Sendable {
    public let bundleID: String
    public let tty: String?
    public static let supportedBundles: Set<String> = [
        "com.openai.codex", "com.openai.chat", "com.anthropic.claudefordesktop",
        "com.apple.Terminal", "io.appmakes.otty", "com.googlecode.iterm2", "com.mitchellh.ghostty",
        "dev.warp.Warp-Stable", "com.microsoft.VSCode", "com.todesktop.230313mzl4w4u92",
        "net.kovidgoyal.kitty", "com.github.wez.wezterm", "org.alacritty"
    ]
    public init?(metadata: [String: AgentJSONValue]) {
        let bundle = ["host_bundle_id", "term_bundle_id", "termBundleId"].compactMap { metadata[$0]?.stringValue }.first
        guard let bundle, Self.supportedBundles.contains(bundle) else { return nil }
        bundleID = bundle
        let value = ["terminal_tty", "tty_path", "ttyPath"].compactMap { metadata[$0]?.stringValue }.first
        tty = value.flatMap { Self.isValidTTY($0) ? $0 : nil }
    }

    public static func isValidTTY(_ value: String) -> Bool {
        value.hasPrefix("/dev/tty") && value.count > "/dev/tty".count && value.utf8.allSatisfy {
            (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0) || $0 == 47
        }
    }
}

public extension CanonicalAgentTask {
    var localDestination: AgentTaskDestination? {
        observations[authoritativeSource].flatMap { AgentTaskDestination(metadata: $0.metadata) }
    }
}
