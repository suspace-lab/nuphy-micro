import AppKit
import SwiftUI
import Testing
import AgentLightCore
@testable import AgentLightApp

@Test("hook history renders populated and empty states")
@MainActor
func nativeHookHistoryRenders() throws {
    let fixtures = [
        NativeHookTriggerRecord(event: .init(provider: .codex, eventName: "PreToolUse", sessionID: "fixture-session", toolName: "Read", cwd: "/projects/nuphy-micro"), mappedState: .thinking),
        NativeHookTriggerRecord(event: .init(provider: .claudeCode, eventName: "PermissionRequest", sessionID: "fixture-claude", cwd: "/projects/keyboard"), mappedState: .requiresInput),
        NativeHookTriggerRecord(event: .init(provider: .codex, eventName: "UnknownHook", sessionID: "fixture-session"), mappedState: nil),
        NativeHookTriggerRecord(event: .init(provider: .codex, eventName: "Stop", sessionID: "fixture-session"), mappedState: .complete),
    ]
    for (name, records) in [("populated", fixtures), ("empty", [])] {
        let view = NativeHookHistoryView(records: records, onClear: {})
            .frame(width: 780).padding(20).background(Color.white)
        let host = NSHostingView(rootView: view)
        host.frame = NSRect(x: 0, y: 0, width: 820, height: name == "empty" ? 200 : 470)
        host.layoutSubtreeIfNeeded()
        let bitmap = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: bitmap)
        #expect(bitmap.pixelsWide > 0 && bitmap.pixelsHigh > 0)
        if let directory = ProcessInfo.processInfo.environment["NUPHY_UI_SNAPSHOT_DIR"] {
            try bitmap.representation(using: .png, properties: [:])?.write(to:
                URL(fileURLWithPath: directory).appendingPathComponent("hook-history-\(name).png"))
        }
    }
}
