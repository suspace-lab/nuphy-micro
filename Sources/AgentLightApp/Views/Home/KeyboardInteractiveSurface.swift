import AgentLightCore
import SwiftUI

struct KeyboardInteractiveSurface: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Bindable var bindingStore: KeyboardBindingStore
    @State private var hoveredKeyNumber: Int?
    @State private var dropTargetKeyNumber: Int?
    @Binding var selectedKey: Int?
    @Namespace private var fallbackNamespace
    var sceneNamespace: Namespace.ID?
    @State private var selectionStartedAt = Date()
    var agentKeysFocused: Bool
    var snapshot: CodexMicroSnapshot?
    var agentTasks: [CanonicalAgentTask]
    var taskIDsByKey: [Int: String]
    var customTaskBindings: [Int: String]?
    var lightingEnabled: Bool
    var activeKeyCount: Int
    var brightnessPercent: Int

    init(
        bindingStore: KeyboardBindingStore,
        selectedKey: Binding<Int?>,
        agentKeysFocused: Bool,
        snapshot: CodexMicroSnapshot?,
        agentTasks: [CanonicalAgentTask],
        taskIDsByKey: [Int: String],
        lightingEnabled: Bool,
        activeKeyCount: Int,
        brightnessPercent: Int,
        sceneNamespace: Namespace.ID? = nil,
        customTaskBindings: [Int: String]? = nil
    ) {
        self.bindingStore = bindingStore
        _selectedKey = selectedKey
        self.agentKeysFocused = agentKeysFocused
        self.snapshot = snapshot
        self.agentTasks = agentTasks
        self.taskIDsByKey = taskIDsByKey
        self.lightingEnabled = lightingEnabled
        self.activeKeyCount = activeKeyCount
        self.brightnessPercent = brightnessPercent
        self.sceneNamespace = sceneNamespace
        self.customTaskBindings = customTaskBindings
    }

    var body: some View {
        GeometryReader { proxy in
            let transformedRect = KeyboardViewport.referenceFrame(in: proxy.size)

            ZStack(alignment: .topLeading) {
                artworkBackground

                TimelineView(.animation(
                    minimumInterval: 1.0 / 30.0,
                    paused: !agentKeysFocused || reduceMotion || snapshot?.selectedSlot == nil
                )) { timeline in
                    KeyboardSceneView(
                        keyStates: keyVisualStates(at: timeline.date),
                        caseBorderColor: sourceInk,
                        spatialEffect: KeyboardSpatialEffect(
                            progress: 1,
                            focusRect: KeyboardCameraGeometry.numberRowFocusRect,
                            maximumDistance: KeyboardLayout.referenceSize.height * 0.72,
                            maximumBlur: 0,
                            maximumFade: 0.22
                        )
                    )
                }
                .frame(width: transformedRect.width, height: transformedRect.height)
                .drawingGroup(opaque: true, colorMode: .nonLinear)
                .matchedGeometryEffect(id: "keyboard", in: sceneNamespace ?? fallbackNamespace)
                .position(x: transformedRect.midX, y: transformedRect.midY)
                .allowsHitTesting(false)
                .accessibilityHidden(true)

                if agentKeysFocused {
                    ForEach(KeyboardNumberKey.all) { key in
                        keyHotspot(key, imageRect: transformedRect)
                    }
                }
            }
            .clipped()
        }
        .background(artworkBackground)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("键盘数字键绑定")
        .accessibilityHidden(!agentKeysFocused)
        .allowsHitTesting(agentKeysFocused)
        .onChange(of: snapshot?.selectedSlot) {
            selectionStartedAt = Date()
        }
    }

    private var artworkBackground: Color {
        Color(red: 251.0 / 255.0, green: 251.0 / 255.0, blue: 251.0 / 255.0)
    }

    private var sourceInk: Color {
        Color(red: 32.0 / 255.0, green: 32.0 / 255.0, blue: 32.0 / 255.0)
    }

    private func keyVisualStates(at date: Date) -> [KeyboardKey.ID: KeyboardKeyVisualState] {
        guard agentKeysFocused else { return [:] }
        let pulse = reduceMotion ? 1 : 0.72 + 0.28 * (sin(date.timeIntervalSince(selectionStartedAt) * 4) + 1) / 2
        return Dictionary(uniqueKeysWithValues: KeyboardNumberKey.all.compactMap { key in
            guard isTakenOver(key.keyNumber) else { return nil }
            let task = task(for: key.keyNumber)
            let color = statusColor(task?.state)
            let selected = task?.provider == .codex
                && task?.sourceSlot == snapshot?.selectedSlot
                && task?.authoritativeSource == .codexMicro
            return (key.layoutID, KeyboardKeyVisualState(
                borderColor: color,
                fillColor: color.opacity(task == nil ? 0.025 : 0.10 * pulse),
                legendColor: sourceInk.opacity(0.9),
                borderWidth: task == nil ? 1.5 : 2.6,
                glowColor: color,
                glowRadius: selected ? 14 * pulse : (task == nil ? 0 : 5)
            ))
        })
    }

    @ViewBuilder
    private func keyHotspot(_ key: KeyboardNumberKey, imageRect: CGRect) -> some View {
        let rect = key.referenceFrame.denormalizedFromKeyboardReference(in: imageRect)
        let cornerRadius = min(
            key.cornerRadius * rect.width / key.referenceFrame.width,
            min(rect.width, rect.height) / 2
        )
        let supported = KeyboardBindingStore.supportedKeyNumbers.contains(key.keyNumber)
        let binding = bindingStore.binding(forKeyNumber: key.keyNumber)
        let task = task(for: key.keyNumber)
        let takenOver = isTakenOver(key.keyNumber)

        Button {
            if customTaskBindings == nil, let assignment = bindingStore.activeAssignment {
                bindingStore.dropAssignment(assignment, on: key.keyNumber)
                selectedKey = key.keyNumber
            } else {
                selectedKey = selectedKey == key.keyNumber ? nil : key.keyNumber
            }
        } label: {
            RoundedRectangle(cornerRadius: cornerRadius, style: .circular)
                .fill(Color.clear)
                .overlay {
                    if selectedKey == key.keyNumber || hoveredKeyNumber == key.keyNumber || dropTargetKeyNumber == key.keyNumber {
                        RoundedRectangle(cornerRadius: cornerRadius, style: .circular)
                            .strokeBorder(
                                dropTargetKeyNumber == key.keyNumber ? Color.orange : Color.accentColor.opacity(0.78),
                                lineWidth: selectedKey == key.keyNumber || dropTargetKeyNumber == key.keyNumber ? 3 : 1.8
                            )
                    }
                }
                .overlay(alignment: .topTrailing) {
                    if agentKeysFocused, takenOver {
                        Image(systemName: task?.state.agentKeysSymbol ?? (binding == nil ? "questionmark" : "clock"))
                            .font(.system(size: max(9, rect.width * 0.14), weight: .bold))
                            .foregroundStyle(statusColor(task?.state))
                            .padding(max(5, rect.width * 0.08))
                    }
                }
                .overlay(alignment: .bottomTrailing) {
                    if agentKeysFocused, takenOver, let provider = task?.provider.agentProvider ?? (customTaskBindings == nil ? binding?.provider.agentProvider : nil) {
                        AgentBrandIcon(provider: provider, size: min(18, rect.width * 0.22))
                            .foregroundStyle(sourceInk.opacity(0.82))
                            .padding(max(5, rect.width * 0.075))
                    }
                }
                .contentShape(RoundedRectangle(cornerRadius: cornerRadius, style: .circular))
        }
        .buttonStyle(.plain)
        .frame(width: rect.width, height: rect.height)
        .disabled(!supported)
        .accessibilityAddTraits(selectedKey == key.keyNumber ? .isSelected : [])
        .help(keyHelp(key: key, binding: binding, task: task, takenOver: takenOver))
        .accessibilityLabel(keyAccessibilityLabel(key: key, binding: binding, task: task, takenOver: takenOver))
        .accessibilityHint(bindingStore.activeAssignment == nil
            ? uiText("查看任务详情", "Inspect task details")
            : uiText("应用当前 Agent 分配", "Apply the selected assignment"))
        .onHover { isHovering in
            if isHovering {
                hoveredKeyNumber = key.keyNumber
            } else if hoveredKeyNumber == key.keyNumber {
                hoveredKeyNumber = nil
            }
        }
        .dropDestination(for: String.self) { payloads, _ in
            guard customTaskBindings == nil, let rawValue = payloads.first,
                  let assignment = AgentKeyDropAssignment(rawValue: rawValue) else { return false }
            bindingStore.dropAssignment(assignment, on: key.keyNumber)
            selectedKey = key.keyNumber
            return true
        } isTargeted: { targeted in
            if targeted {
                dropTargetKeyNumber = key.keyNumber
            } else if dropTargetKeyNumber == key.keyNumber {
                dropTargetKeyNumber = nil
            }
        }
        // Keep hover/drop attached to the key-sized view. `position` expands
        // its own layout container to the full proposal, so modifiers placed
        // after it overlap across all ten keys and the last key (0) wins.
        .position(x: rect.midX, y: rect.midY)
    }

    private func isTakenOver(_ key: Int) -> Bool {
        if let customTaskBindings { return customTaskBindings[key] != nil }
        return bindingStore.isTakenOver(key)
    }

    private func task(for key: Int) -> CanonicalAgentTask? {
        guard let taskID = taskIDsByKey[key] else { return nil }
        return agentTasks.first { $0.id == taskID }
    }

    private func statusColor(_ state: UnifiedAgentState?) -> Color {
        switch state {
        case .thinking: .blue
        case .complete: .green
        case .requiresInput: .orange
        case .error: .pink
        case .idle: Color.black.opacity(0.46)
        case .unassigned, nil: Color.black.opacity(0.24)
        }
    }

    private func keyHelp(
        key: KeyboardNumberKey, binding: KeyboardKeyBinding?, task: CanonicalAgentTask?, takenOver: Bool
    ) -> String {
        let prefix = uiText("数字键 \(key.label)", "Number \(key.label)")
        guard takenOver else { return prefix + " · " + uiText("键盘默认", "Keyboard default") }
        guard let task else {
            if customTaskBindings != nil { return prefix + " · " + uiText("绑定的任务暂不可用", "Assigned task is unavailable") }
            return prefix + " · " + (binding?.provider.title ?? "") + " · " + uiText("等待任务", "Waiting for task")
        }
        return "\(prefix) · \(task.provider.displayName) · \(task.state.uiTitle)\n\(task.title ?? uiText("未提供任务标题", "Task title unavailable"))"
    }

    private func keyAccessibilityLabel(
        key: KeyboardNumberKey, binding: KeyboardKeyBinding?, task: CanonicalAgentTask?, takenOver: Bool
    ) -> String {
        keyHelp(key: key, binding: binding, task: task, takenOver: takenOver)
    }

}

private enum KeyboardCameraGeometry {
    static let numberRowFocusRect = CGRect(
        x: 196.22,
        y: 205.23,
        width: 1_189.54 - 196.22,
        height: 91.77
    )
    static let numberRowCenterX = numberRowFocusRect.midX / KeyboardLayout.referenceSize.width
    static let numberRowCenterY = numberRowFocusRect.midY / KeyboardLayout.referenceSize.height
}

private struct KeyboardNumberKey: Identifiable {
    let keyNumber: Int
    let referenceFrame: CGRect
    let cornerRadius: CGFloat

    var id: Int { keyNumber }
    var label: String { keyNumber == 10 ? "0" : String(keyNumber) }
    var layoutID: KeyboardKey.ID { keyNumber == 10 ? "digit0" : "digit\(keyNumber)" }

    /// Reuse the exact geometry rendered by `KeyboardSceneView`; maintaining a
    /// second rounded approximation made the interaction outline drift from
    /// the physical key border, most visibly on digit 0.
    static let all: [KeyboardNumberKey] = (1...10).compactMap { keyNumber in
        let id = keyNumber == 10 ? "digit0" : "digit\(keyNumber)"
        guard let key = KeyboardLayout.reference.keys.first(where: { $0.id == id }) else { return nil }
        return KeyboardNumberKey(
            keyNumber: keyNumber,
            referenceFrame: key.frame,
            cornerRadius: key.cornerRadius
        )
    }
}

private extension CGRect {
    func denormalizedFromKeyboardReference(in container: CGRect) -> CGRect {
        CGRect(
            x: container.minX + minX / KeyboardLayout.referenceSize.width * container.width,
            y: container.minY + minY / KeyboardLayout.referenceSize.height * container.height,
            width: width / KeyboardLayout.referenceSize.width * container.width,
            height: height / KeyboardLayout.referenceSize.height * container.height
        )
    }
}

/// Fits the case, rather than the SVG's large outer margins. The complete
/// number row stays inside the viewport and shares one transform with hit tests.
enum KeyboardViewport {
    static func referenceFrame(in size: CGSize) -> CGRect {
        guard size.width > 0, size.height > 0 else { return .zero }
        let bounds = KeyboardLayout.outerCaseFrame.insetBy(dx: -12, dy: -12)
        let scale = min(size.width / bounds.width, size.height / bounds.height)
        return CGRect(
            x: (size.width - bounds.width * scale) / 2 - bounds.minX * scale,
            y: (size.height - bounds.height * scale) / 2 - bounds.minY * scale,
            width: KeyboardLayout.referenceSize.width * scale,
            height: KeyboardLayout.referenceSize.height * scale
        )
    }
}
