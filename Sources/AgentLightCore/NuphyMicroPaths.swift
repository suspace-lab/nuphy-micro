import Foundation
#if canImport(Darwin)
import Darwin
#endif

/// Product-owned paths. They are separate from the legacy NuphyBar/AgentLight
/// directory, so a fresh NuphyMicro install never consumes or overwrites an
/// older app's hook state.
public enum NuphyMicroPaths {
    public static var applicationSupportDirectory: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appending(path: "NuphyMicro", directoryHint: .isDirectory)
    }

    public static var replayFixtureURL: URL {
        applicationSupportDirectory.appending(path: "codex-micro-replay.json")
    }

    public static var shimLogURL: URL {
        applicationSupportDirectory.appending(path: "codex-micro-shim.log")
    }

    public static var nativeHookRuntimeDirectory: URL {
        #if canImport(Darwin)
        let userID = getuid()
        #else
        let userID: UInt32 = 0
        #endif
        return URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
            .appending(path: "nuphy-micro-\(userID)", directoryHint: .isDirectory)
    }

    public static var nativeHookSocketPath: String {
        nativeHookRuntimeDirectory.appending(path: "native-hooks.sock").path
    }
}
