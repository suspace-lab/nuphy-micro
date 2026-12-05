import AgentLightCore
import Foundation
import AppKit
import Testing
@testable import AgentLightApp

@Test("hook window focus is routable without claiming Micro slot selection")
func hookWindowFocusRoute() async throws {
    let event = NativeHookEvent(provider: .codex, eventName: "UserPromptSubmit", sessionID: "focus-test",
        raw: ["host_bundle_id": .string("com.openai.codex")])
    let observation = try #require(NativeCodexAdapter.adapt(event))
    var aggregator = AgentStateAggregator(activeSources: [.codex: .nativeHooks])
    aggregator.ingestSnapshot(source: .nativeHooks, observations: [observation])
    let task = try #require(aggregator.tasks().first)
    #expect(task.localDestination?.bundleID == "com.openai.codex")
    #expect(!task.supportsSelection)
    #expect(AgentTaskInteraction.canActivate(task, sourceConnected: false))
    let controller = LocalTaskFocusController()
    #expect(await controller.canHandle(task: task, command: .select))
    #expect(!(await controller.canHandle(task: task, command: .approve)))
}

@Test("focus metadata rejects arbitrary application targets and malformed TTY")
func focusTargetValidation() {
    #expect(AgentTaskDestination(metadata: ["host_bundle_id": .string("unknown.app")]) == nil)
    let target = AgentTaskDestination(metadata: ["host_bundle_id": .string("com.apple.Terminal"),
        "terminal_tty": .string("/dev/ttys003")])
    #expect(target?.tty == "/dev/ttys003")
    let malformed = AgentTaskDestination(metadata: ["host_bundle_id": .string("com.apple.Terminal"),
        "terminal_tty": .string("/dev/tty\" & do shell script")])
    #expect(malformed?.tty == nil)
    #expect(LocalTaskFocusController.terminalScript(bundleID: "unknown.app", tty: "/dev/ttys003") == nil)
}

@Test("Terminal hooks resolve TERM_PROGRAM without a surviving application ancestor")
func terminalProgramFallback() {
    let hints = NativeHookFocusContext.resolve(environment: ["TERM_PROGRAM": "Apple_Terminal"],
        ancestorBundleID: nil, tty: "/dev/ttys003")
    #expect(hints["host_bundle_id"] == "com.apple.Terminal")
    #expect(hints["terminal_tty"] == "/dev/ttys003")
    #expect(NativeHookFocusContext.resolve(environment: ["TERM_PROGRAM": "iTerm.app"],
        ancestorBundleID: nil, tty: nil)["host_bundle_id"] == "com.googlecode.iterm2")
    #expect(NativeHookFocusContext.resolve(environment: ["TERM_PROGRAM": "unknown"],
        ancestorBundleID: nil, tty: nil).isEmpty)
    #expect(NativeHookFocusContext.resolve(environment: ["TERM_PROGRAM": "Apple_Terminal"],
        ancestorBundleID: "com.microsoft.VSCode", tty: nil)["host_bundle_id"] == "com.microsoft.VSCode")
    #expect(!AgentTaskDestination.isValidTTY("/dev/tty"))
    #expect(NativeHookFocusContext.resolve(environment: ["TERM_PROGRAM": "Otty"],
        ancestorBundleID: nil, tty: "/dev/ttys001")["host_bundle_id"] == "io.appmakes.otty")
    #expect(NativeHookFocusContext.resolve(environment: [:], ancestorBundleID: "io.appmakes.otty",
        tty: "/dev/ttys001")["host_bundle_id"] == "io.appmakes.otty")
}

@Test("Claude terminal hints survive adaptation and enable both UI and hardware task routing")
func claudeTerminalFocusRoute() async throws {
    let hints = NativeHookFocusContext.resolve(environment: ["TERM_PROGRAM": "Apple_Terminal"],
        ancestorBundleID: nil, tty: "/dev/ttys003").mapValues(AgentJSONValue.string)
    let event = NativeHookEvent(provider: .claudeCode, eventName: "UserPromptSubmit", sessionID: "terminal-focus", raw: hints)
    let observation = try #require(NativeClaudeAdapter.adapt(event))
    var aggregator = AgentStateAggregator(activeSources: [.claudeCode: .nativeHooks])
    aggregator.ingestSnapshot(source: .nativeHooks, observations: [observation])
    let task = try #require(aggregator.tasks().first)
    #expect(task.localDestination?.tty == "/dev/ttys003")
    #expect(AgentTaskInteraction.canActivate(task, sourceConnected: false))
    #expect(await LocalTaskFocusController().canHandle(task: task, command: .select))
    #expect(LocalTaskFocusController.scriptError(code: -1743) == .automationDenied)
    #expect(LocalTaskFocusController.scriptError(code: -10000) == .scriptFailed(-10000))
}

@Test("Terminal focus scripts compile for precise TTY and quoted directory fallback")
@MainActor
func terminalFocusScriptCompiles() throws {
    for tty in ["/dev/ttys003", nil] as [String?] {
        let source = try #require(LocalTaskFocusController.terminalScript(
            bundleID: "com.apple.Terminal", tty: tty, cwd: "/projects/quoted \"folder\""
        ))
        let script = try #require(NSAppleScript(source: source))
        var error: NSDictionary?
        #expect(script.compileAndReturnError(&error))
        #expect(error == nil)
    }
}

@Test("metadata-free Hook refresh retains focus but a new session or host clears stale hints")
func hookFocusRetention() async throws {
    let monitor = NativeHookMonitor()
    await monitor.ingest(NativeHookEvent(provider: .claudeCode, eventName: "SessionStart", sessionID: "retained-focus",
        raw: ["host_bundle_id": .string("com.apple.Terminal"), "terminal_tty": .string("/dev/ttys003")]))
    await monitor.ingest(NativeHookEvent(provider: .claudeCode, eventName: "Stop", sessionID: "retained-focus"))
    let retained = try #require(await monitor.currentObservations().first)
    #expect(AgentTaskDestination(metadata: retained.metadata)?.tty == "/dev/ttys003")
    #expect(retained.status == .complete)
    await monitor.ingest(NativeHookEvent(provider: .claudeCode, eventName: "PreToolUse", sessionID: "retained-focus",
        raw: ["host_bundle_id": .string("com.microsoft.VSCode")]))
    let moved = try #require(await monitor.currentObservations().first)
    #expect(AgentTaskDestination(metadata: moved.metadata)?.bundleID == "com.microsoft.VSCode")
    #expect(AgentTaskDestination(metadata: moved.metadata)?.tty == nil)
    await monitor.ingest(NativeHookEvent(provider: .claudeCode, eventName: "SessionStart", sessionID: "retained-focus"))
    let restarted = try #require(await monitor.currentObservations().first)
    #expect(AgentTaskDestination(metadata: restarted.metadata) == nil)
}

@Test("Otty uses its writeable tab selection property and precise TTY")
@MainActor
func ottyFocusScript() throws {
    let source = try #require(LocalTaskFocusController.terminalScript(bundleID: "io.appmakes.otty", tty: "/dev/ttys001"))
    #expect(source.contains("set selected of matchedTab to true"))
    #expect(!source.contains("set selected tab of matchedWindow"))
    #expect(!source.contains("set miniaturized of matchedWindow"))
    #expect(!source.contains("set index of matchedWindow"))
    let destination = AgentTaskDestination(metadata: ["host_bundle_id": .string("io.appmakes.otty"),
                                                     "terminal_tty": .string("/dev/ttys001")])
    #expect(destination?.bundleID == "io.appmakes.otty")
    if FileManager.default.fileExists(atPath: "/Applications/Otty.app/Contents/Resources/Otty.sdef") {
        let script = try #require(NSAppleScript(source: source))
        var error: NSDictionary?
        #expect(script.compileAndReturnError(&error))
        #expect(error == nil)
    }
}
