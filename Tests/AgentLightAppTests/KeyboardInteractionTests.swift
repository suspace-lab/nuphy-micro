import AppKit
import SwiftUI
import Testing
@testable import AgentLightApp
@testable import AgentLightCore

@Test("small keyboard viewport preserves the entire row and usable hit targets")
func keyboardViewportKeepsKeysUsable() throws {
    for size in [CGSize(width: 756, height: 292), CGSize(width: 1016, height: 340)] {
        let viewport = CGRect(origin: .zero, size: size)
        let reference = KeyboardViewport.referenceFrame(in: size)
        for key in KeyboardLayout.reference.keys {
            let frame = KeyboardLayout.reference.frame(of: key, in: reference)
            #expect(viewport.contains(frame), "\(key.id) is cropped")
            if key.id.hasPrefix("digit") {
                #expect(frame.width >= 40 && frame.height >= 40)
            }
            #expect(KeyboardLayout.reference.key(at: CGPoint(x: frame.midX, y: frame.midY), in: reference)?.id == key.id)
        }
    }
    #expect(KeyboardViewport.referenceFrame(in: .zero) == .zero)
}

@Test("task action is available only with a connected, routable native selection")
func taskActionsRespectSourceCapabilities() throws {
    let native = try interactionTask(source: .codexMicro, slot: 0, supportsSelection: true)
    #expect(AgentTaskInteraction.canActivate(native, sourceConnected: true))
    #expect(!AgentTaskInteraction.canActivate(native, sourceConnected: false))
    #expect(!AgentTaskInteraction.canActivate(
        try interactionTask(source: .codexMicro, slot: nil, supportsSelection: true), sourceConnected: true
    ))
    #expect(!AgentTaskInteraction.canActivate(
        try interactionTask(source: .nativeHooks, slot: 0, supportsSelection: true), sourceConnected: true
    ))
    #expect(!AgentTaskInteraction.canActivate(
        try interactionTask(source: .codexMicro, slot: 0, supportsSelection: false), sourceConnected: true
    ))
}

private func interactionTask(
    source: AgentObservationSource, slot: Int?, supportsSelection: Bool,
    state: UnifiedAgentState = .thinking, id: String = "fixture"
) throws -> CanonicalAgentTask {
    var aggregator = AgentStateAggregator(activeSources: [.codex: source])
    aggregator.ingestSnapshot(source: source, observations: [UnifiedTaskObservation(
        source: source, provider: .codex, sessionID: id, status: state,
        title: "Review keyboard interaction", sourceSlot: slot, supportsSelection: supportsSelection
    )])
    return try #require(aggregator.tasks().first)
}

@Test("keyboard state rendering keeps task colors visible with a selected key")
@MainActor
func keyboardTaskStatesRender() throws {
    let suite = "KeyboardInteractionTests.\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let store = KeyboardBindingStore(defaults: defaults, storageKey: "bindings")
    let states: [UnifiedAgentState] = [.thinking, .requiresInput, .complete, .error, .idle]
    let tasks = try states.enumerated().map {
        try interactionTask(source: .codexMicro, slot: $0.offset, supportsSelection: true, state: $0.element, id: "fixture-\($0.offset)")
    }
    let mapping = Dictionary(uniqueKeysWithValues: tasks.enumerated().map { ($0.offset + 1, $0.element.id) })
    let content = KeyboardInteractiveSurface(
        bindingStore: store, selectedKey: .constant(2), agentKeysFocused: true,
        snapshot: nil, agentTasks: tasks, taskIDsByKey: mapping,
        lightingEnabled: false, activeKeyCount: 10, brightnessPercent: 100
    )
    .frame(width: 1016, height: 390)
    // ImageRenderer cannot render native button hosts; cache an offscreen
    // hosting view so action overlays are rendered rather than placeholders.
    let host = NSHostingView(rootView: content)
    host.frame = NSRect(x: 0, y: 0, width: 1016, height: 390)
    host.layoutSubtreeIfNeeded()
    let bitmap = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
    host.cacheDisplay(in: host.bounds, to: bitmap)
    var coloredPixels = 0
    for y in stride(from: 0, to: bitmap.pixelsHigh, by: 2) {
        for x in stride(from: 0, to: bitmap.pixelsWide, by: 2) {
            guard let color = bitmap.colorAt(x: x, y: y)?.usingColorSpace(.deviceRGB) else { continue }
            if max(color.redComponent, color.greenComponent, color.blueComponent)
                - min(color.redComponent, color.greenComponent, color.blueComponent) > 0.2 {
                coloredPixels += 1
            }
        }
    }
    #expect(coloredPixels > 100)
    if let directory = ProcessInfo.processInfo.environment["NUPHY_UI_SNAPSHOT_DIR"] {
        let url = URL(fileURLWithPath: directory).appendingPathComponent("keyboard-states.png")
        try bitmap.representation(using: .png, properties: [:])?.write(to: url)
    }
}

@Test("custom task editor renders active and missing task bindings at minimum width")
@MainActor
func customTaskEditorRenders() throws {
    let task = try interactionTask(source: .nativeHooks, slot: nil, supportsSelection: false)
    for (name, bindings) in [("active", [10: task.id]), ("missing", [10: "unavailable"])] {
        let content = CustomTaskBindingEditor(
            tasks: [task], bindings: bindings, supportedKeyCount: 6,
            onAssign: { _, _ in }, selectedKey: .constant(10)
        ).padding(16).frame(width: 700).background(Color.white)
        let host = NSHostingView(rootView: content)
        host.frame = NSRect(x: 0, y: 0, width: 700, height: 150)
        host.layoutSubtreeIfNeeded()
        let bitmap = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: bitmap)
        #expect(bitmap.pixelsWide > 0)
        if let directory = ProcessInfo.processInfo.environment["NUPHY_UI_SNAPSHOT_DIR"] {
            try bitmap.representation(using: .png, properties: [:])?.write(to:
                URL(fileURLWithPath: directory).appendingPathComponent("custom-task-\(name).png"))
        }
    }
}
