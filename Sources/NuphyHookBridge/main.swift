import AgentLightCore
import Foundation

let arguments = Array(CommandLine.arguments.dropFirst())
let normalized = arguments.first == "hook" ? Array(arguments.dropFirst()) : arguments
guard normalized.count == 2 else { exit(0) }

let provider: AgentProviderID
switch normalized[0] {
case "codex": provider = .codex
case "claude", "claude-code": provider = .claudeCode
default: exit(0)
}

let payload = FileHandle.standardInput.readDataToEndOfFile()
let socketPath = ProcessInfo.processInfo.environment["NUPHY_MICRO_HOOK_SOCKET"]
    ?? NuphyMicroPaths.nativeHookSocketPath
let result = NativeHookBridgeClient.forward(
    provider: provider,
    eventName: normalized[1],
    payload: NativeHookFocusContext.enrich(payload),
    socketPath: socketPath
)

if result != .delivered,
   ProcessInfo.processInfo.environment["NUPHY_MICRO_AGENT_DEBUG"] == "1" {
    let message = "[native-hook] \(provider.rawValue) \(normalized[1]) \(result)\n"
    FileHandle.standardError.write(Data(message.utf8))
}
exit(0)
