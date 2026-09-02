import AgentLightCore
import SwiftUI

struct KeyboardInteractiveSurface: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Bindable var bindingStore: KeyboardBindingStore
    @State private var hoveredKeyNumber: Int?
    @State private var dropTargetKeyNumber: Int?
    @State private var cameraProgress = 0.0
    @State private var frostProgress = 0.0
    @State private var homeShiftProgress = 0.0
    @State private var interactionsEnabled = false
    @State private var selectionStartedAt = Date()
    @State private var taskIDsByKey: [Int: String] = [:]
    var agentKeysFocused: Bool
    var snapshot: CodexMicroSnapshot?
    var agentTasks: [CanonicalAgentTask]
    var lightingEnabled: Bool
    var activeKeyCount: Int
    var brightnessPercent: Int

    init(
        bindingStore: KeyboardBindingStore,
        agentKeysFocused: Bool,
        snapshot: CodexMicroSnapshot?,
        agentTasks: [CanonicalAgentTask],
        lightingEnabled: Bool,
        activeKeyCount: Int,
        brightnessPercent: Int
    ) {
        self.bindingStore = bindingStore
        self.agentKeysFocused = agentKeysFocused
        self.snapshot = snapshot
        self.agentTasks = agentTasks
        self.lightingEnabled = lightingEnabled
        self.activeKeyCount = activeKeyCount
        self.brightnessPercent = brightnessPercent
    }

    var body: some View {
        GeometryReader { proxy in
            let imageRect = aspectFitRect(for: KeyboardLayout.referenceSize, in: proxy.size)
            let cameraScale = 1 + 0.12 * cameraProgress
            // Keep the number row horizontally centred, but place its vertical
            // focus slightly above centre. Centring it on both axes pushes the
            // CTRL/OPT/CMD row outside the clipped viewport at this zoom.
            let focusViewportY = 0.40
            let cameraOffsetY = imageRect.height
                * cameraScale
                * (focusViewportY - KeyboardCameraGeometry.numberRowCenterY)
                * cameraProgress
            // As soon as the vector scene takes over, slide it aside to reserve a real
            // navigation column. Entering Agent Keys naturally consumes that
            // shift while the camera moves to the number row.
            let homeCameraOffsetX = imageRect.width
                * 0.25
                * homeShiftProgress
                * (1 - cameraProgress)
            let focusCameraOffsetX = imageRect.width
                * cameraScale
                * (0.5 - KeyboardCameraGeometry.numberRowCenterX)
                * cameraProgress
            let cameraOffsetX = homeCameraOffsetX + focusCameraOffsetX
            let transformedRect = CGRect(
                x: imageRect.midX - imageRect.width * cameraScale / 2 + cameraOffsetX,
                y: imageRect.midY - imageRect.height * cameraScale / 2 + cameraOffsetY,
                width: imageRect.width * cameraScale,
                height: imageRect.height * cameraScale
            )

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
                            progress: frostProgress,
                            focusRect: KeyboardCameraGeometry.numberRowFocusRect,
                            maximumDistance: KeyboardLayout.referenceSize.height * 0.72,
                            maximumBlur: 2,
                            maximumFade: 0.32
                        )
                    )
                }
                .frame(width: imageRect.width, height: imageRect.height)
                // Flatten the 64 Canvas-backed keys into one cached texture
                // before applying the camera transform. During movement the
                // vector scene is unchanged, so the GPU only moves/scales one
                // surface instead of replaying thousands of path segments.
                .drawingGroup(opaque: true, colorMode: .nonLinear)
                .scaleEffect(cameraScale)
                .position(
                    x: imageRect.midX + cameraOffsetX,
                    y: imageRect.midY + cameraOffsetY
                )
                .allowsHitTesting(false)

                ForEach(KeyboardNumberKey.all) { key in
                    keyHotspot(key, imageRect: transformedRect)
                }
            }
            .clipped()
        }
        .background(artworkBackground)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("键盘数字键绑定")
        .onChange(of: snapshot?.selectedSlot) {
            selectionStartedAt = Date()
        }
        .onAppear { rebuildTaskLayout() }
        .onChange(of: agentTasks) { rebuildTaskLayout() }
        .onChange(of: bindingStore.bindings) { rebuildTaskLayout() }
        .onChange(of: bindingStore.takenOverKeys) { rebuildTaskLayout() }
        .task(id: agentKeysFocused) {
            interactionsEnabled = false
            if reduceMotion {
                homeShiftProgress = 1
                cameraProgress = agentKeysFocused ? 1 : 0
                frostProgress = agentKeysFocused ? 1 : 0
                interactionsEnabled = agentKeysFocused
                return
            }

            if homeShiftProgress == 0 {
                withAnimation(.timingCurve(0.20, 0.72, 0.24, 1, duration: 0.62)) {
                    homeShiftProgress = 1
                }
            }

            if agentKeysFocused {
                frostProgress = 0
                try? await Task.sleep(for: .milliseconds(80))
                guard !Task.isCancelled else { return }
                withAnimation(.timingCurve(0.22, 0.78, 0.20, 1, duration: 0.82)) {
                    cameraProgress = 1
                    frostProgress = 1
                }
                try? await Task.sleep(for: .milliseconds(820))
                guard !Task.isCancelled else { return }
                interactionsEnabled = true
            } else {
                withAnimation(.timingCurve(0.22, 0.78, 0.20, 1, duration: 0.82)) {
                    cameraProgress = 0
                    frostProgress = 0
                }
                try? await Task.sleep(for: .milliseconds(820))
            }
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
            guard bindingStore.isTakenOver(key.keyNumber) else { return nil }
            let task = task(for: key.keyNumber)
            let color = statusColor(task?.state)
            let selected = task?.provider == .codex
                && task?.sourceSlot == snapshot?.selectedSlot
                && task?.authoritativeSource == .codexMicro
            return (key.layoutID, KeyboardKeyVisualState(
                borderColor: color,
                fillColor: color.opacity(task == nil ? 0.025 : 0.10 * pulse),
                legendColor: sourceInk.opacity(bindingStore.binding(forKeyNumber: key.keyNumber) == nil ? 0.38 : 0.9),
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
        let takenOver = bindingStore.isTakenOver(key.keyNumber)

        Button {
            guard let assignment = bindingStore.activeAssignment else { return }
            bindingStore.dropAssignment(assignment, on: key.keyNumber)
        } label: {
            RoundedRectangle(cornerRadius: cornerRadius, style: .circular)
                .fill(Color.clear)
                .overlay {
                    if hoveredKeyNumber == key.keyNumber || dropTargetKeyNumber == key.keyNumber {
                        RoundedRectangle(cornerRadius: cornerRadius, style: .circular)
                            .stroke(
                                dropTargetKeyNumber == key.keyNumber ? Color.orange : Color.accentColor.opacity(0.78),
                                lineWidth: dropTargetKeyNumber == key.keyNumber ? 3 : 1.8
                            )
                    }
                }
                .overlay(alignment: .topTrailing) {
                    if agentKeysFocused, takenOver {
                        Image(systemName: task?.state.agentKeysSymbol ?? (binding == nil ? "questionmark" : "clock"))
                            .font(.system(size: max(7, rect.width * 0.09), weight: .bold))
                            .foregroundStyle(statusColor(task?.state))
                            .padding(max(5, rect.width * 0.08))
                    }
                }
                .overlay(alignment: .bottomTrailing) {
                    if agentKeysFocused, takenOver, let provider = binding?.provider.agentProvider {
                        AgentBrandIcon(provider: provider, size: min(18, rect.width * 0.22))
                            .foregroundStyle(sourceInk.opacity(0.82))
                            .padding(max(5, rect.width * 0.075))
                    }
                }
                .contentShape(RoundedRectangle(cornerRadius: cornerRadius, style: .circular))
        }
        .buttonStyle(.plain)
        .frame(width: rect.width, height: rect.height)
        .disabled(!supported || !interactionsEnabled)
        .help(keyHelp(key: key, binding: binding, task: task, takenOver: takenOver))
        .accessibilityLabel(keyAccessibilityLabel(key: key, binding: binding, task: task, takenOver: takenOver))
        .accessibilityHint("Choose an assignment above, then click this key, or drag an assignment onto it")
        .onHover { isHovering in
            if isHovering {
                hoveredKeyNumber = key.keyNumber
            } else if hoveredKeyNumber == key.keyNumber {
                hoveredKeyNumber = nil
            }
        }
        .dropDestination(for: String.self) { payloads, _ in
            guard let rawValue = payloads.first,
                  let assignment = AgentKeyDropAssignment(rawValue: rawValue) else { return false }
            bindingStore.dropAssignment(assignment, on: key.keyNumber)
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

    private func rebuildTaskLayout() {
        taskIDsByKey = AgentKeysTaskLayout.allocate(
            tasks: agentTasks,
            bindings: bindingStore.bindings,
            takenOverKeys: bindingStore.takenOverKeys,
            previous: taskIDsByKey
        )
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
        key: KeyboardNumberKey,
        binding: KeyboardKeyBinding?,
        task: CanonicalAgentTask?,
        takenOver: Bool
    ) -> String {
        guard takenOver else { return "Number \(key.label) · Keyboard default" }
        guard let binding else { return "Number \(key.label) · Taken over · Unassigned" }
        guard let task else { return "Number \(key.label) · \(binding.provider.title) · Waiting for task" }
        return "\(task.provider.displayName) · \(task.state.agentKeysTitle)\n\(task.title ?? "Untitled task")"
    }

    private func keyAccessibilityLabel(
        key: KeyboardNumberKey,
        binding: KeyboardKeyBinding?,
        task: CanonicalAgentTask?,
        takenOver: Bool
    ) -> String {
        guard takenOver else { return "Number \(key.label), keyboard default" }
        guard let binding else { return "Number \(key.label), taken over, unassigned" }
        guard let task else { return "Number \(key.label), \(binding.provider.title), waiting for task" }
        return "Number \(key.label), \(task.provider.displayName), \(task.title ?? "untitled task"), \(task.state.agentKeysTitle)"
    }

    private func aspectFitRect(for imageSize: CGSize, in containerSize: CGSize) -> CGRect {
        guard imageSize.width > 0, imageSize.height > 0,
              containerSize.width > 0, containerSize.height > 0 else { return .zero }

        let scale = min(containerSize.width / imageSize.width, containerSize.height / imageSize.height)
        let fittedSize = CGSize(width: imageSize.width * scale, height: imageSize.height * scale)
        return CGRect(
            x: (containerSize.width - fittedSize.width) / 2,
            y: (containerSize.height - fittedSize.height) / 2,
            width: fittedSize.width,
            height: fittedSize.height
        )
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
