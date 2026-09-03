import AgentLightCore
import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// Agent Keys adds only navigation and configuration chrome. The keyboard
/// rendered by `KeyboardInteractiveSurface` remains the status surface itself.
struct AgentKeysView: View {
    @Bindable var model: AppModel
    @Bindable var bindingStore: KeyboardBindingStore
    @Binding var tab: AgentKeysTab

    @State private var sourceDropTargetID: String?
    @State private var sourceBeingDragged: MonitoringSourcePriorityItem?
    @State private var nativeHooksExpanded = false

    var body: some View {
        ZStack(alignment: .top) {
            topBar

            if tab == .keys {
                keysChrome
            } else {
                sourceChrome
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }

    private var topBar: some View {
        HStack(spacing: 16) {
            Picker("Section", selection: $tab) {
                ForEach(AgentKeysTab.allCases) { item in Text(item.title).tag(item) }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .frame(width: 190)

            Spacer()
            if tab == .keys {
                Text("Choose an Agent, then click one or more keys")
                    .font(.system(size: 10.5)).foregroundStyle(.secondary)
            }
            Label(model.agentKeySyncText, systemImage: syncStatusSymbol)
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(syncStatusColor)
        }
        .padding(.horizontal, 13)
        .frame(height: 43)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 15, style: .continuous))
        .overlay { RoundedRectangle(cornerRadius: 15).stroke(Color.white.opacity(0.75)) }
        .shadow(color: .black.opacity(0.07), radius: 12, y: 5)
        .padding(.leading, 190)
        .padding(.trailing, 28)
        .padding(.top, 22)
    }

    private var keysChrome: some View {
        VStack {
            assignmentPalette
                .padding(.horizontal, 72)
                .padding(.top, 112)
            Spacer()
        }
    }

    private var assignmentPalette: some View {
        HStack(spacing: 9) {
            VStack(alignment: .leading, spacing: 1) {
                Text("1  Choose assignment").font(.system(size: 11, weight: .semibold))
                Text("2  Click multiple keys, or drag once").font(.system(size: 9.5)).foregroundStyle(.secondary)
            }
            .frame(width: 170, alignment: .leading)

            ForEach(AgentKeyDropAssignment.allCases) { assignment in
                assignmentToken(assignment)
                    .draggable(assignment.rawValue) {
                        assignmentToken(assignment).frame(width: 145)
                    }
                    .onTapGesture {
                        withAnimation(.easeInOut(duration: 0.15)) {
                            bindingStore.activeAssignment = bindingStore.activeAssignment == assignment
                                ? nil : assignment
                        }
                    }
            }
            if bindingStore.canUndo {
                Button("Undo") { bindingStore.undo() }
                    .controlSize(.small)
            }
            if model.agentKeyOverflowCount > 0 {
                Text("\(model.agentKeyOverflowCount) more tasks")
                    .font(.system(size: 9.5, weight: .medium))
                    .foregroundStyle(.orange)
            }
            Spacer()
        }
        .padding(.horizontal, 14)
        .frame(height: 52)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay { RoundedRectangle(cornerRadius: 16).stroke(Color.white.opacity(0.8)) }
        .shadow(color: .black.opacity(0.08), radius: 14, y: 6)
    }

    private func assignmentToken(_ assignment: AgentKeyDropAssignment) -> some View {
        let selected = bindingStore.activeAssignment == assignment
        return HStack(spacing: 6) {
            assignmentIcon(assignment)
            Text(assignment.title).lineLimit(1)
            if selected {
                Image(systemName: "checkmark")
                    .font(.system(size: 9, weight: .bold))
            }
        }
        .font(.system(size: 10.5, weight: .semibold))
        .padding(.horizontal, 10)
        .frame(height: 31)
        .background(assignment.tint.opacity(selected ? 0.20 : 0.10), in: Capsule())
        .overlay {
            Capsule().stroke(
                assignment.tint.opacity(selected ? 0.85 : 0.22),
                lineWidth: selected ? 1.8 : 1
            )
        }
        .contentShape(Capsule())
        .help("Click to assign \(assignment.title) to multiple keys, or drag it onto one key")
    }

    @ViewBuilder
    private func assignmentIcon(_ assignment: AgentKeyDropAssignment) -> some View {
        switch assignment {
        case .codex:
            AgentBrandIcon(provider: .codex, size: 15)
        case .claudeCode:
            AgentBrandIcon(provider: .claudeCode, size: 15)
        case .keyboardDefault:
            Image(systemName: "keyboard").foregroundStyle(.secondary)
        }
    }

    private var sourceChrome: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                VStack(alignment: .leading, spacing: 3) {
                    Text("Source priority").font(.system(size: 16, weight: .semibold))
                    Text("Drag to reorder. Each Agent uses the first compatible source in this list.")
                        .font(.system(size: 11)).foregroundStyle(.secondary)
                }
                ForEach(Array(model.monitoringSourcePriority.enumerated()), id: \.element) { index, source in
                    VStack(spacing: 7) {
                        sourceRow(source: source, priority: index + 1)
                        if source == .nativeHooks && nativeHooksExpanded {
                            nativeHooksConfiguration
                                .transition(.opacity.combined(with: .move(edge: .top)))
                        }
                    }
                }
            }
            .padding(16)
        }
        .frame(maxWidth: 800, maxHeight: 370)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
        .overlay { RoundedRectangle(cornerRadius: 20).stroke(Color.white.opacity(0.75)) }
        .shadow(color: .black.opacity(0.09), radius: 20, y: 9)
        .padding(.top, 80)
    }

    private func sourceRow(
        source: MonitoringSourcePriorityItem,
        priority: Int
    ) -> some View {
        let activeProviders = [AgentProviderID.codex, .claudeCode].filter {
            model.activeMonitoringSources[$0] == source.source(for: $0)
        }
        let selected = !activeProviders.isEmpty
        let tasks = model.agentTasks.filter { source.contains($0.authoritativeSource) }
        let lastEvent = tasks.map(\.updatedAt).max()
        let rowID = source.rawValue
        return HStack(spacing: 11) {
            Image(systemName: "line.3.horizontal")
                .font(.system(size: 12, weight: .semibold)).foregroundStyle(.tertiary)
                .frame(width: 17)
            Text("\(priority)")
                .font(.system(size: 11, weight: .bold, design: .rounded))
                .foregroundStyle(selected ? Color.white : Color.secondary)
                .frame(width: 24, height: 24)
                .background(selected ? Color.accentColor : Color.black.opacity(0.055), in: Circle())
            sourceIcon(source)
                .frame(width: 20)
            sourceIdentity(source)
            Spacer()
            Label(sourceStatus(source: statusSource(source), lastEvent: lastEvent), systemImage: lastEvent == nil ? "clock" : "checkmark.circle.fill")
                .font(.system(size: 10, weight: .medium))
                .foregroundStyle(lastEvent == nil ? Color.secondary : Color.green)
            if source == .codexMicro {
                Button(model.codexMicroStatus.isRunning ? "Stop" : "Start") {
                    model.toggleCodexMicroNativeShim()
                }.controlSize(.small)
            } else if source == .codeIsland {
                Button("Copy endpoint") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(model.codeIslandWebhookURL, forType: .string)
                }.controlSize(.small)
            }
            if selected {
                Text(activeLabel(activeProviders))
                    .font(.system(size: 8.5, weight: .bold)).foregroundStyle(Color.accentColor)
                    .frame(width: 104, alignment: .trailing)
            }
        }
        .padding(.horizontal, 11)
        .frame(height: 48)
        .background(
            sourceDropTargetID == rowID
                ? Color.orange.opacity(0.10)
                : (selected ? Color.accentColor.opacity(0.07) : Color.white.opacity(0.66)),
            in: RoundedRectangle(cornerRadius: 12, style: .continuous)
        )
        .overlay {
            RoundedRectangle(cornerRadius: 12)
                .stroke(
                    sourceDropTargetID == rowID ? Color.orange.opacity(0.8) : Color.black.opacity(0.06),
                    lineWidth: sourceDropTargetID == rowID ? 1.8 : 1
                )
        }
        .contentShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .onDrag {
            sourceBeingDragged = source
            return NSItemProvider(object: source.rawValue as NSString)
        }
        .onDrop(
            of: [UTType.text],
            delegate: SourcePriorityDropDelegate(
                target: source,
                dragged: $sourceBeingDragged,
                targetedID: $sourceDropTargetID
            ) { dragged, target in
                withAnimation(.easeInOut(duration: 0.16)) {
                    model.moveMonitoringSource(dragged, onto: target)
                }
            }
        )
    }

    @ViewBuilder
    private func sourceIdentity(_ source: MonitoringSourcePriorityItem) -> some View {
        if source == .nativeHooks {
            Button {
                model.refreshNativeHookInstallations()
                withAnimation(.easeInOut(duration: 0.18)) {
                    nativeHooksExpanded.toggle()
                }
            } label: {
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 5) {
                        Text("Native Hooks")
                        Image(systemName: nativeHooksExpanded ? "chevron.up" : "chevron.down")
                            .font(.system(size: 8, weight: .bold))
                    }
                    .font(.system(size: 12, weight: .semibold))
                    Text("Built in · Click to configure Agent hooks")
                        .font(.system(size: 9.5))
                        .foregroundStyle(.secondary)
                }
            }
            .buttonStyle(.plain)
        } else {
            VStack(alignment: .leading, spacing: 2) {
                Text(sourceName(source)).font(.system(size: 12, weight: .semibold))
                Text("\(sourceKind(source)) · \(supportedAgents(source))")
                    .font(.system(size: 9.5)).foregroundStyle(.secondary)
            }
        }
    }

    private var nativeHooksConfiguration: some View {
        VStack(spacing: 0) {
            HStack {
                Text("Hook integrations")
                    .font(.system(size: 11, weight: .semibold))
                Spacer()
                Text("Install only the Agents you use")
                    .font(.system(size: 9.5))
                    .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)

            Divider().opacity(0.55)

            ForEach(AgentProvider.allCases, id: \.self) { provider in
                nativeHookAgentRow(provider)
                if provider != AgentProvider.allCases.last { Divider().padding(.leading, 42).opacity(0.4) }
            }

            if let message = model.nativeHookConfigurationMessage {
                Divider().opacity(0.55)
                Text(message)
                    .font(.system(size: 9.5))
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 7)
            }
        }
        .background(Color.white.opacity(0.48), in: RoundedRectangle(cornerRadius: 11, style: .continuous))
        .overlay { RoundedRectangle(cornerRadius: 11).stroke(Color.black.opacity(0.06)) }
        .padding(.leading, 38)
    }

    private func nativeHookAgentRow(_ provider: AgentProvider) -> some View {
        let installed = model.nativeHookInstallations[provider] ?? false
        let busy = model.nativeHookOperationProvider == provider
        return HStack(spacing: 9) {
            AgentBrandIcon(provider: provider, size: 18)
            Text(nativeHookProviderName(provider))
                .font(.system(size: 10.5, weight: .medium))
            Spacer()
            Label(installed ? "Installed" : "Not installed", systemImage: installed ? "checkmark.circle.fill" : "circle")
                .font(.system(size: 9.5, weight: .medium))
                .foregroundStyle(installed ? Color.green : Color.secondary)
                .frame(width: 92, alignment: .leading)
            Button(installed ? "Uninstall" : "Install") {
                model.setNativeHookInstalled(!installed, for: provider)
            }
            .controlSize(.small)
            .disabled(model.nativeHookOperationProvider != nil)
            .opacity(busy ? 0.55 : 1)
            .frame(width: 74)
        }
        .padding(.horizontal, 12)
        .frame(height: 35)
    }

    private func nativeHookProviderName(_ provider: AgentProvider) -> String {
        switch provider {
        case .codex: "Codex"
        case .claudeCode: "Claude Code"
        case .openCode: "OpenCode"
        case .grokBuild: "Grok Build"
        case .hermes: "Hermes"
        case .openClaw: "OpenClaw"
        case .antigravity: "Antigravity"
        }
    }

    @ViewBuilder
    private func sourceIcon(_ source: MonitoringSourcePriorityItem) -> some View {
        switch source {
        case .codexMicro: AgentBrandIcon(provider: .codex, size: 17)
        case .nativeHooks: Image(systemName: "bolt.horizontal.circle")
        case .externalCCAM: Image(systemName: "network")
        case .codeIsland: Image(systemName: "link.circle")
        }
    }

    private func activeLabel(_ providers: [AgentProviderID]) -> String {
        providers.count == 2 ? "ACTIVE · BOTH" : "ACTIVE · \(providers[0].displayName.uppercased())"
    }

    private var syncStatusSymbol: String {
        if !model.isConnected { return "keyboard" }
        if model.agentKeySyncText.contains("supports") || model.agentKeySyncText.contains("failed") {
            return "exclamationmark.triangle.fill"
        }
        return model.enhancedKeyboardStatus == .active ? "checkmark.circle.fill" : "keyboard.fill"
    }

    private var syncStatusColor: Color {
        if !model.isConnected { return .secondary }
        if model.agentKeySyncText.contains("supports") || model.agentKeySyncText.contains("failed") {
            return .orange
        }
        return model.enhancedKeyboardStatus == .active ? .green : .secondary
    }

    private func sourceStatus(source: AgentObservationSource, lastEvent: Date?) -> String {
        if let lastEvent {
            let seconds = max(0, Int(Date().timeIntervalSince(lastEvent)))
            if seconds < 10 { return "Receiving · just now" }
            if seconds < 60 { return "Receiving · \(seconds)s ago" }
            return seconds < 900 ? "Receiving · \(seconds / 60)m ago" : "Possibly stale"
        }
        if source == .codexMicro {
            return switch model.codexMicroStatus {
            case .stopped: "Unavailable"
            case .launching: "Preparing receiver"
            case .waitingForChatGPT, .connected: "Waiting for event"
            case .incompatible, .failed: "Needs attention"
            }
        }
        return source == .nativeHooks ? "Waiting for event" : "Setup required"
    }

    private func sourceName(_ source: MonitoringSourcePriorityItem) -> String {
        switch source {
        case .codexMicro: "Codex Micro"
        case .nativeHooks: "Native Hooks"
        case .externalCCAM: "External CCAM"
        case .codeIsland: "CodeIsland"
        }
    }

    private func sourceKind(_ source: MonitoringSourcePriorityItem) -> String {
        source == .codexMicro || source == .nativeHooks ? "Built in" : "External"
    }

    private func supportedAgents(_ source: MonitoringSourcePriorityItem) -> String {
        source == .codexMicro ? "Codex" : "Codex + Claude Code"
    }

    private func statusSource(_ source: MonitoringSourcePriorityItem) -> AgentObservationSource {
        source.source(for: .codex) ?? source.source(for: .claudeCode) ?? .nativeHooks
    }

}

enum AgentKeysTab: String, CaseIterable, Identifiable {
    case keys
    case source
    var id: Self { self }
    var title: String { rawValue.capitalized }
}

private struct SourcePriorityDropDelegate: DropDelegate {
    let target: MonitoringSourcePriorityItem
    @Binding var dragged: MonitoringSourcePriorityItem?
    @Binding var targetedID: String?
    let move: (MonitoringSourcePriorityItem, MonitoringSourcePriorityItem) -> Void

    func dropEntered(info: DropInfo) {
        targetedID = target.rawValue
        guard let dragged, dragged != target else { return }
        move(dragged, target)
    }

    func dropUpdated(info: DropInfo) -> DropProposal? {
        DropProposal(operation: .move)
    }

    func dropExited(info: DropInfo) {
        if targetedID == target.rawValue { targetedID = nil }
    }

    func performDrop(info: DropInfo) -> Bool {
        dragged = nil
        targetedID = nil
        return true
    }
}

private extension AgentKeyDropAssignment {
    var tint: Color {
        switch self {
        case .codex: Color.primary
        case .claudeCode: Color.orange
        case .keyboardDefault: Color.secondary
        }
    }
}
