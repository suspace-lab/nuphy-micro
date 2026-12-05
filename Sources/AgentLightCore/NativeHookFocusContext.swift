import Darwin
import Foundation

/// Bounded process ancestry inspection. No command line, prompt or transcript.
public enum NativeHookFocusContext {
    public static func enrich(_ payload: Data, environment: [String: String] = ProcessInfo.processInfo.environment) -> Data {
        guard payload.count <= NativeHookBridgeClient.maximumPayloadSize,
              var object = (try? JSONSerialization.jsonObject(with: payload)) as? [String: Any] else { return payload }
        var bundle: String?
        var tty = controllingTTY()
        var pid = getppid()
        for _ in 0..<16 where pid > 1 {
            var info = proc_bsdinfo()
            let size = Int32(MemoryLayout<proc_bsdinfo>.size)
            guard proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size else { break }
            if tty == nil, info.e_tdev != UInt32.max,
               let name = devname(Int32(bitPattern: info.e_tdev), S_IFCHR) {
                tty = "/dev/" + String(cString: name)
            }
            var path = [CChar](repeating: 0, count: 4 * Int(MAXPATHLEN))
            if proc_pidpath(pid, &path, UInt32(path.count)) > 0 {
                let value = String(cString: path)
                if let range = value.range(of: ".app/") {
                    let app = String(value[..<range.lowerBound]) + ".app"
                    if let id = Bundle(path: app)?.bundleIdentifier,
                       AgentTaskDestination.supportedBundles.contains(id) { bundle = id; break }
                }
            }
            guard info.pbi_ppid != UInt32(pid) else { break }
            pid = Int32(info.pbi_ppid)
        }
        let hints = resolve(environment: environment, ancestorBundleID: bundle, tty: tty)
        for (key, value) in hints { object[key] = value }
        return (try? JSONSerialization.data(withJSONObject: object)) ?? payload
    }

    /// TERM_PROGRAM survives terminal-launched CLI hooks even when the parent
    /// app is no longer reachable and __CFBundleIdentifier is missing.
    public static func resolve(environment: [String: String], ancestorBundleID: String?, tty: String?) -> [String: String] {
        let programs = [
            "apple_terminal": "com.apple.Terminal", "terminal": "com.apple.Terminal",
            "otty": "io.appmakes.otty",
            "iterm.app": "com.googlecode.iterm2", "iterm2": "com.googlecode.iterm2",
            "ghostty": "com.mitchellh.ghostty", "warpterminal": "dev.warp.Warp-Stable",
            "vscode": "com.microsoft.VSCode", "wezterm": "com.github.wez.wezterm",
            "alacritty": "org.alacritty", "kitty": "net.kovidgoyal.kitty",
        ]
        let bundle = [ancestorBundleID, environment["__CFBundleIdentifier"],
                      environment["TERM_PROGRAM"].flatMap { programs[$0.lowercased()] }]
            .compactMap { $0 }.first { AgentTaskDestination.supportedBundles.contains($0) }
        var result: [String: String] = [:]
        if let bundle { result["host_bundle_id"] = bundle }
        if let tty = [tty, environment["TTY"]].compactMap({ $0 }).first(where: AgentTaskDestination.isValidTTY) {
            result["terminal_tty"] = tty
        }
        return result
    }

    private static func controllingTTY() -> String? {
        // Open only to query device identity; never read ordinary keyboard data.
        let fd = open("/dev/tty", O_RDONLY | O_NOCTTY | O_NONBLOCK)
        guard fd >= 0 else { return nil }
        defer { close(fd) }
        guard let name = ttyname(fd) else { return nil }
        let value = String(cString: name)
        return AgentTaskDestination.isValidTTY(value) ? value : nil
    }
}
