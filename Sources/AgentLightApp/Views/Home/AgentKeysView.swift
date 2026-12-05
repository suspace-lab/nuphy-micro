import AgentLightCore
import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// Agent Keys adds only navigation and configuration chrome. The keyboard
/// rendered by `KeyboardInteractiveSurface` remains the status surface itself.
struct AgentKeysView: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Bindable var model: AppModel
    @Bindable var bindingStore: KeyboardBindingStore
    @Binding var tab: AgentKeysTab
    var onSettings: () -> Void
    var sceneNamespace: Namespace.ID? = nil
    @State private var selectedKey: Int?
    @State private var taskListPresented = false

    @State private var sourceDropTargetID: String?
    @State private var sourceBeingDragged: MonitoringSourcePriorityItem?
    @State private var nativeHooksExpanded = false
    @State private var nativeHooksShowsHistory = true

    var body: some View {
        GeometryReader { viewport in
            if tab == .keys {
                ScrollViewReader { scroll in
                ScrollView {
                    VStack(spacing: 14) {
                        connectionNotice
                        assignmentPalette
                        KeyboardInteractiveSurface(
                            bindingStore: bindingStore, selectedKey: $selectedKey,
                            agentKeysFocused: true, snapshot: model.codexMicroSnapshot,
                            agentTasks: model.agentTasks, taskIDsByKey: model.agentKeyTaskIDsByKey,
                            lightingEnabled: model.enhancedKeyboardEnabled && model.enhancedSlotLightsEnabled,
                            activeKeyCount: model.enhancedActiveKeyCount,
                            brightnessPercent: model.enhancedBrightnessPercent,
                            sceneNamespace: sceneNamespace,
                            customTaskBindings: model.hookTaskAllocationStrategy == .custom ? model.customTaskBindings : nil
                        )
                        .frame(height: max(292, viewport.size.height - 310))
                        taskSummary
                        detailPanel.id("task-detail")
                    }
                    .padding(.horizontal, 32).padding(.bottom, 24)
                }
                .onChange(of: selectedKey) {
                    guard selectedKey != nil, bindingStore.activeAssignment == nil,
                          viewport.size.height < 600 else { return }
                    withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.24)) {
                        scroll.scrollTo("task-detail", anchor: .bottom)
                    }
                }
                }
            } else {
                sourceChrome
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .padding(.horizontal, 32).padding(.bottom, 24)
            }
        }
        .onExitCommand {
            if bindingStore.activeAssignment != nil { bindingStore.activeAssignment = nil }
            else { selectedKey = nil; taskListPresented = false }
        }
        .onChange(of: tab) { bindingStore.activeAssignment = nil }
        .onChange(of: model.hookTaskAllocationStrategy) {
            bindingStore.activeAssignment = nil
            if model.hookTaskAllocationStrategy == .custom, selectedKey == nil { selectedKey = 1 }
        }
        .onDisappear { bindingStore.activeAssignment = nil }
        .sheet(isPresented: $taskListPresented) { taskList }
    }

    private var assignmentPalette: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text(uiText("Hook 任务分配", "Hook task allocation"))
                    .font(.system(size: 12, weight: .medium))
                Picker(uiText("Hook 任务分配", "Hook task allocation"), selection: Binding(
                    get: { model.hookTaskAllocationStrategy },
                    set: { model.setHookTaskAllocationStrategy($0) }
                )) {
                    Text(uiText("最近任务", "Recent tasks")).tag(HookTaskAllocationStrategy.recent)
                    Text(uiText("优先任务", "Priority tasks")).tag(HookTaskAllocationStrategy.priority)
                    Text(uiText("自定义分配", "Custom assignment")).tag(HookTaskAllocationStrategy.custom)
                }
                .labelsHidden().pickerStyle(.segmented).frame(maxWidth: 360)
                Spacer(minLength: 0)
            }
            Text(allocationStrategyDescription)
                .font(.system(size: 12)).foregroundStyle(.secondary)

            if model.hookTaskAllocationStrategy == .custom {
                CustomTaskBindingEditor(
                    tasks: model.agentTasks, bindings: model.customTaskBindings,
                    supportedKeyCount: model.agentKeySupportedCount,
                    onAssign: { model.setCustomTaskBinding($0, forKey: $1) },
                    selectedKey: $selectedKey
                )
            } else {
                HStack(spacing: 8) {
                    ForEach(AgentKeyDropAssignment.allCases) { assignment in
                        Button {
                            bindingStore.activeAssignment = bindingStore.activeAssignment == assignment ? nil : assignment
                        } label: { assignmentToken(assignment) }
                        .buttonStyle(.plain)
                        .accessibilityAddTraits(bindingStore.activeAssignment == assignment ? .isSelected : [])
                        .draggable(assignment.rawValue) { assignmentToken(assignment) }
                    }
                    Spacer(minLength: 8)
                    if bindingStore.canUndo {
                        Button(uiText("撤销", "Undo")) { bindingStore.undo() }
                            .keyboardShortcut("z", modifiers: .command)
                    }
                    if bindingStore.activeAssignment != nil {
                        Button(uiText("完成", "Done")) { bindingStore.activeAssignment = nil }
                            .buttonStyle(.borderedProminent).tint(.primary)
                            .keyboardShortcut(.cancelAction)
                    }
                }
                Text(bindingStore.activeAssignment.map {
                    uiText("正在分配 \(assignmentTitle($0)) · 点击多个数字键，按 Esc 结束", "Assigning \(assignmentTitle($0)) · Click keys, then Esc to finish")
                } ?? uiText("点击数字键查看任务；选择 Agent 或拖到键帽上以修改分配。", "Click a number key to inspect. Choose or drag an Agent to assign."))
                    .font(.system(size: 12)).foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 4)
    }

    private var allocationStrategyDescription: String {
        switch model.hookTaskAllocationStrategy {
        case .recent:
            uiText("按最近 Hook 更新时间分配，数量以可用 Agent 键为准。", "Assign by latest Hook update, up to the available Agent keys.")
        case .priority:
            uiText("等待或错误、未读完成、运行中的任务依次优先；同级按最近更新分配。", "Prioritize waiting or errors, unread completions, then running tasks; newest first within each group.")
        case .custom:
            uiText("点击数字键选择固定任务；任务不可用时保留绑定，不会自动替换。", "Choose a number key and assign a task. Unavailable tasks keep their binding without automatic replacement.")
        }
    }

    private func assignmentTitle(_ assignment: AgentKeyDropAssignment) -> String {
        assignment == .keyboardDefault ? uiText("键盘默认", "Keyboard default") : assignment.title
    }

    private func assignmentToken(_ assignment: AgentKeyDropAssignment) -> some View {
        let selected = bindingStore.activeAssignment == assignment
        return HStack(spacing: 6) {
            assignmentIcon(assignment)
            Text(assignmentTitle(assignment)).lineLimit(1)
            if selected {
                Image(systemName: "checkmark")
                    .font(.system(size: 9, weight: .bold))
            }
        }
        .font(.system(size: 12, weight: .semibold))
        .padding(.horizontal, 10)
        .frame(height: 34)
        .background(assignment.tint.opacity(selected ? 0.20 : 0.10), in: Capsule())
        .overlay {
            Capsule().stroke(
                assignment.tint.opacity(selected ? 0.85 : 0.22),
                lineWidth: selected ? 1.8 : 1
            )
        }
        .contentShape(Capsule())
        .help(uiText("点击后连续分配，或拖到一个数字键上", "Click to assign to multiple keys, or drag onto one number key"))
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
                    Text(uiText("来源优先级", "Source priority")).font(.system(size: 16, weight: .semibold))
                    Text(uiText("所有来源都对其支持的 Agent 生效。每个 Agent 独立采用最高优先级的可用来源，整组任务随来源切换。", "All sources receive events for their supported Agents. Each Agent uses the entire task set from its highest-priority available source."))
                        .font(.system(size: 11)).foregroundStyle(.secondary)
                }
                ForEach(Array(model.monitoringSourcePriority.enumerated()), id: \.element) { index, source in
                    VStack(spacing: 7) {
                        sourceRow(source: source, priority: index + 1)
                        if source == .nativeHooks && nativeHooksExpanded {
                            VStack(alignment: .leading, spacing: 12) {
                                Picker(uiText("Native Hooks 内容", "Native Hooks content"), selection: $nativeHooksShowsHistory) {
                                    Text(uiText("触发记录", "Activity")).tag(true)
                                    Text(uiText("Hook 配置", "Hook setup")).tag(false)
                                }
                                .pickerStyle(.segmented)
                                .labelsHidden()
                                .frame(width: 240)
                                if nativeHooksShowsHistory {
                                    NativeHookHistoryView(records: model.nativeHookTriggers, onClear: model.clearNativeHookTriggers)
                                } else {
                                    nativeHooksConfiguration
                                }
                            }
                            .padding(.leading, 38)
                            .transition(.opacity.combined(with: .move(edge: .top)))
                        }
                    }
                }
                Text(uiText("可用表示已有未过期的任务事件，且来源未报告断连或失败。高优先级来源不可用时自动回退，恢复后自动切回。外部来源需单独运行并配置。", "Available means fresh task events with no reported connection failure. Agents fall back when a preferred source becomes unavailable and return when it recovers. External sources require separate setup."))
                    .font(.system(size: 12)).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true).padding(.top, 8)
            }
            .padding(16)
        }
        .frame(maxWidth: 960, maxHeight: .infinity)
        .padding(.top, 4)
    }

    private func sourceRow(
        source: MonitoringSourcePriorityItem,
        priority: Int
    ) -> some View {
        let activeProviders = source.adoptedProviders(in: model.activeMonitoringSources)
        let selected = !activeProviders.isEmpty
        let lastEvent = model.sourceLastObservationAt.filter { source.contains($0.key) }.values.max()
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
            TimelineView(.periodic(from: .now, by: 30)) { _ in
                Label(sourceStatus(source: statusSource(source), lastEvent: lastEvent), systemImage: "clock")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(Color.secondary)
            }
            if source == .codexMicro {
                Button(model.codexMicroStatus.isRunning ? uiText("停止", "Stop") : uiText("启动", "Start")) {
                    model.toggleCodexMicroNativeShim()
                }.controlSize(.small)
            } else if source == .codeIsland {
                Button(uiText("复制接收地址", "Copy endpoint")) {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(model.codeIslandWebhookURL, forType: .string)
                }.controlSize(.small)
            }
            if selected {
                Text(activeLabel(activeProviders))
                    .font(.system(size: 11, weight: .medium)).foregroundStyle(Color.accentColor)
                    .frame(width: 128, alignment: .trailing)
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
                    Text(uiText("Codex + Claude Code · 记录与配置", "Codex + Claude Code · Activity & setup"))
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                }
            }
            .buttonStyle(.plain)
        } else {
            VStack(alignment: .leading, spacing: 2) {
                Text(sourceName(source)).font(.system(size: 12, weight: .semibold))
                Text("\(sourceKind(source)) · \(supportedAgents(source))")
                    .font(.system(size: 12)).foregroundStyle(.secondary)
            }
        }
    }

    private var nativeHooksConfiguration: some View {
        VStack(spacing: 0) {
            HStack {
                Text(uiText("Hook 集成", "Hook integrations"))
                    .font(.system(size: 11, weight: .semibold))
                Spacer()
                Text(uiText("只需安装你使用的 Agent", "Install only the Agents you use"))
                    .font(.system(size: 12))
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
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 7)
            }
        }
        .background(Color.white.opacity(0.48), in: RoundedRectangle(cornerRadius: 11, style: .continuous))
        .overlay { RoundedRectangle(cornerRadius: 11).stroke(Color.black.opacity(0.06)) }
    }

    private func nativeHookAgentRow(_ provider: AgentProvider) -> some View {
        let installed = model.nativeHookInstallations[provider] ?? false
        let busy = model.nativeHookOperationProvider == provider
        return HStack(spacing: 9) {
            AgentBrandIcon(provider: provider, size: 18)
            Text(nativeHookProviderName(provider))
                .font(.system(size: 12, weight: .medium))
            Spacer()
            Label(installed ? uiText("已安装", "Installed") : uiText("未安装", "Not installed"), systemImage: installed ? "checkmark.circle.fill" : "circle")
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(installed ? Color.green : Color.secondary)
                .frame(width: 92, alignment: .leading)
            Button(installed ? uiText("卸载", "Uninstall") : uiText("安装", "Install")) {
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
        uiText("当前采用 · ", "Selected · ") + providers.map(\.displayName).joined(separator: " / ")
    }

    private func sourceStatus(source: AgentObservationSource, lastEvent: Date?) -> String {
        if source == .codexMicro {
            switch model.codexMicroStatus {
            case .stopped: return uiText("已停止", "Stopped")
            case .launching: return uiText("正在启动", "Starting")
            case .waitingForChatGPT: return uiText("等待应用连接", "Waiting for app")
            case .incompatible, .failed: return uiText("需要处理", "Needs attention")
            case .connected: break
            }
        }
        if let lastEvent {
            let minutes = max(0, Int(Date().timeIntervalSince(lastEvent) / 60))
            if minutes >= 15 { return uiText("状态可能已过期", "Possibly stale") }
            return minutes == 0 ? uiText("任务刚刚更新", "Task updated just now")
                : uiText("任务更新于 \(minutes) 分钟前", "Task updated \(minutes)m ago")
        }
        if source == .nativeHooks || source == .codexMicro {
            return uiText("等待任务事件", "Waiting for task event")
        }
        return uiText("尚未验证", "Not verified")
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
        source == .codexMicro || source == .nativeHooks ? uiText("内置", "Built in") : uiText("外部", "External")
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

private extension AgentKeysView {
    var connectionNotice: some View {
        HStack(spacing: 10) {
            Image(systemName: model.isConnected ? "keyboard" : "keyboard.badge.ellipsis")
            Text(connectionMessage).lineLimit(2).fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 12)
            if !model.isConnected && model.hidAccessState != .denied {
                Button(uiText("重新检测", "Check again")) { model.refreshConnection() }
            } else if model.hidAccessState == .denied {
                Button(uiText("允许访问", "Allow access")) { model.requestHIDAccess() }
            } else if model.enhancedKeyboardStatus != .active || !model.enhancedKeyboardEnabled {
                Button(uiText("键盘设置", "Keyboard settings"), action: onSettings)
            }
        }
        .font(.system(size: 12))
        .foregroundStyle(.secondary)
        .padding(.horizontal, 14).padding(.vertical, 10)
        .background(Color.black.opacity(0.035), in: RoundedRectangle(cornerRadius: 12))
    }

    var connectionMessage: String {
        if model.hidAccessState == .denied {
            return uiText("需要输入监控权限才能识别键盘；当前仅显示软件状态。", "Input Monitoring access is needed to detect the keyboard. Showing software status.")
        }
        if !model.isConnected {
            return uiText("键盘未连接 · 当前仅显示软件状态，分配会保存在此设备。", "Keyboard disconnected · Showing software status. Assignments are saved on this Mac.")
        }
        if !model.enhancedKeyboardEnabled {
            return uiText("键盘已连接 · 增强模式未开启，当前仅显示软件状态。", "Keyboard connected · Enhancement is off. Showing software status.")
        }
        if model.agentKeySupportedCount < (bindingStore.takenOverKeys.max() ?? 0) {
            return uiText("当前固件支持前 \(model.agentKeySupportedCount) 个数字键；其余分配仅供软件预览。", "This firmware supports the first \(model.agentKeySupportedCount) number keys; other assignments are software previews.")
        }
        switch model.enhancedKeyboardStatus {
        case .active:
            return model.enhancedSlotLightsEnabled
                ? uiText("\(model.keyboardModel ?? "NuPhy") · \(model.agentKeyManagedCount) 个数字键已同步", "\(model.keyboardModel ?? "NuPhy") · \(model.agentKeyManagedCount) number keys synced")
                : uiText("键盘已连接 · 数字键状态灯已关闭", "Keyboard connected · Number-row status lights are off")
        case .failed: return uiText("灯光同步失败 · 软件状态仍可查看。", "Lighting sync failed · Software status is still available.")
        case .incompatible: return uiText("固件不兼容 · 请在设置中检查键盘。", "Firmware incompatible · Check the keyboard in Settings.")
        case .syncing, .probing: return uiText("正在同步键盘…", "Synchronizing keyboard…")
        case .ready, .unavailable: return uiText("键盘已连接 · 尚未确认灯光同步。", "Keyboard connected · Lighting sync is not yet confirmed.")
        }
    }

    var taskSummary: some View {
        HStack(spacing: 18) {
            let attention = model.agentTasks.filter { $0.state == .requiresInput || $0.state == .error }.count
            let working = model.agentTasks.filter { $0.state == .thinking }.count
            if model.agentTasks.isEmpty {
                Label(uiText("尚无任务", "No tasks yet"), systemImage: "circle.dotted")
            } else {
                Button { taskListPresented = true } label: {
                    Label(uiText("\(attention) 个待处理", "\(attention) need attention"), systemImage: "exclamationmark.circle")
                }
                .foregroundStyle(attention > 0 ? Color.orange : .secondary)
                Label(uiText("\(working) 个运行中", "\(working) working"), systemImage: "bolt")
                if model.agentKeyOverflowCount > 0 {
                    Button(uiText("\(model.agentKeyOverflowCount) 个未上键", "\(model.agentKeyOverflowCount) without a key")) {
                        taskListPresented = true
                    }
                }
            }
            Spacer()
            Button(uiText("全部任务", "All tasks")) { taskListPresented = true }
                .disabled(model.agentTasks.isEmpty)
        }
        .buttonStyle(.plain)
        .font(.system(size: 12, weight: .medium)).foregroundStyle(.secondary)
    }

    var detailPanel: some View {
        VStack(alignment: .leading, spacing: 7) {
            if let key = selectedKey {
                HStack(alignment: .top, spacing: 14) {
                    Text(key == 10 ? "0" : "\(key)")
                        .font(.system(size: 22, weight: .medium, design: .rounded))
                        .frame(width: 44, height: 44)
                        .background(Color.black.opacity(0.045), in: RoundedRectangle(cornerRadius: 10))
                    VStack(alignment: .leading, spacing: 5) {
                        if let task = selectedTask {
                            taskIdentity(task)
                            if let cwd = task.cwd, !cwd.isEmpty {
                                Label(uiText("项目：", "Project: ") + URL(fileURLWithPath: cwd).lastPathComponent, systemImage: "folder")
                                    .font(.system(size: 12)).foregroundStyle(.secondary).lineLimit(1)
                                    .help(cwd)
                            }
                        } else if model.hookTaskAllocationStrategy == .custom {
                            Text(model.customTaskBindings[key] == nil
                                 ? uiText("键盘默认", "Keyboard default")
                                 : uiText("绑定的任务暂不可用", "Assigned task is unavailable"))
                                .font(.system(size: 14, weight: .medium))
                        } else if let binding = bindingStore.binding(forKeyNumber: key) {
                            Text(binding.provider.title + " · " + uiText("尚无任务", "No task yet"))
                                .font(.system(size: 14, weight: .medium))
                            Text(sourceMessage(for: binding.provider.providerID))
                                .font(.system(size: 12)).foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        } else {
                            Text(uiText("键盘默认", "Keyboard default")).font(.system(size: 14, weight: .medium))
                            Text(uiText("此键保留原厂行为。选择上方 Agent，再点击此键即可分配。", "This key keeps its factory behavior. Choose an Agent above, then click this key to assign."))
                                .font(.system(size: 12)).foregroundStyle(.secondary)
                        }
                    }
                    Spacer(minLength: 6)
                    if let task = selectedTask { taskAction(task) }
                    else if bindingStore.binding(forKeyNumber: key) != nil {
                        Button(uiText("检查来源", "Check sources")) { tab = .source }
                    }
                    Button { selectedKey = nil } label: { Image(systemName: "xmark") }
                        .buttonStyle(.plain).foregroundStyle(.secondary)
                        .keyboardShortcut(bindingStore.activeAssignment == nil ? .cancelAction : nil)
                        .help(uiText("关闭详情", "Close details"))
                        .accessibilityLabel(uiText("关闭详情", "Close details"))
                }
            } else {
                Text(uiText("点击一个数字键，查看它的任务", "Choose a number key to inspect its task"))
                    .font(.system(size: 14, weight: .medium))
                HStack(spacing: 16) {
                    stateLegend(.thinking)
                    stateLegend(.requiresInput)
                    stateLegend(.complete)
                    stateLegend(.error)
                    Spacer()
                    Button(uiText("检查来源", "Check sources")) { tab = .source }
                }
            }
            if let task = selectedTask, let warning = sourceWarning(for: task.provider) {
                Button { tab = .source } label: {
                    Label(warning, systemImage: "exclamationmark.triangle")
                }.buttonStyle(.plain).font(.system(size: 12)).foregroundStyle(.orange)
            }
            if let error = model.integrationError {
                Text(error).font(.system(size: 12)).foregroundStyle(.red).lineLimit(2).help(error)
            }
        }
        .frame(maxWidth: .infinity, minHeight: 76, alignment: .leading)
        .padding(16)
        .background(Color.white, in: RoundedRectangle(cornerRadius: 16))
        .overlay { RoundedRectangle(cornerRadius: 16).stroke(Color.black.opacity(0.075)) }
    }

    var selectedTask: CanonicalAgentTask? {
        guard let selectedKey, let id = model.agentKeyTaskIDsByKey[selectedKey] else { return nil }
        return model.agentTasks.first { $0.id == id }
    }

    func stateLegend(_ state: UnifiedAgentState) -> some View {
        Label(state.uiTitle, systemImage: state.agentKeysSymbol)
            .font(.system(size: 12)).foregroundStyle(state.uiColor)
    }

    func sourceWarning(for provider: AgentProviderID) -> String? {
        guard model.activeMonitoringSources[provider] == .codexMicro else { return nil }
        switch model.codexMicroStatus {
        case .stopped: return uiText("Codex 来源已停止 · 检查来源", "Codex source is stopped · Check sources")
        case .incompatible, .failed: return uiText("Codex 来源不可用 · 检查来源", "Codex source is unavailable · Check sources")
        default: return nil
        }
    }

    func sourceMessage(for provider: AgentProviderID?) -> String {
        guard let provider else { return uiText("请选择 Agent。", "Choose an Agent.") }
        if let warning = sourceWarning(for: provider) { return warning }
        if model.monitoringSourcePriority.first(where: { $0.source(for: provider) != nil }) == .nativeHooks,
           model.nativeHookInstallations[provider.agentProvider] != true {
            return uiText("尚未安装此 Agent 的 Hook；请在来源页完成配置。", "This Agent's hook is not installed. Configure it in Sources.")
        }
        return uiText("尚未收到可显示的任务。启动任务后会自动显示；如无更新，请检查来源。", "No task is available yet. Start a task to see its status, or check Sources if updates do not arrive.")
    }

    func taskIdentity(_ task: CanonicalAgentTask) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 7) {
                AgentBrandIcon(provider: task.provider.agentProvider, size: 15)
                Text(task.provider.displayName)
                stateLegend(task.state)
                Text(task.updatedAt, style: .relative)
                    .foregroundStyle(.secondary).help(uiText("距最后更新", "Time since last update"))
            }.font(.system(size: 12))
            Text(task.title ?? uiText("未提供任务标题", "Task title unavailable"))
                .font(.system(size: 14, weight: .medium)).lineLimit(2)
                .help(task.title ?? "")
        }
    }

    @ViewBuilder
    func taskAction(_ task: CanonicalAgentTask) -> some View {
        if AgentTaskInteraction.canActivate(task, sourceConnected: model.codexMicroStatus == .connected) {
            Button(uiText("切换到任务", "Switch to task")) { model.activateAgentTask(task) }
                .controlSize(.regular)
        } else {
            Text(uiText("仅查看状态", "Status only"))
                .font(.system(size: 12)).foregroundStyle(.secondary)
        }
    }

    var taskList: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack {
                Text(uiText("全部任务", "All tasks")).font(.title2.weight(.semibold))
                Spacer()
                Button(uiText("完成", "Done")) { taskListPresented = false }
                    .keyboardShortcut(.cancelAction)
            }
            ScrollView {
                LazyVStack(spacing: 12) {
                    ForEach(model.agentTasks) { task in
                        HStack(spacing: 14) {
                            let key = model.agentKeyTaskIDsByKey.first { $0.value == task.id }?.key
                            Button {
                                selectedKey = key
                                taskListPresented = false
                            } label: {
                                Text(key.map { $0 == 10 ? "0" : "\($0)" } ?? "—")
                                    .font(.title3).frame(width: 36, height: 36)
                            }
                            .disabled(key == nil)
                            .help(key == nil ? uiText("暂无可用键位", "No key available") : uiText("定位键帽", "Reveal key"))
                            VStack(alignment: .leading, spacing: 5) {
                                taskIdentity(task)
                                if let cwd = task.cwd, !cwd.isEmpty {
                                    Label(uiText("项目：", "Project: ") + URL(fileURLWithPath: cwd).lastPathComponent, systemImage: "folder")
                                        .font(.system(size: 12)).foregroundStyle(.secondary).lineLimit(1).help(cwd)
                                }
                            }
                            Spacer()
                            taskAction(task)
                        }
                        .padding(12)
                        .background(Color.black.opacity(0.035), in: RoundedRectangle(cornerRadius: 12))
                    }
                    if model.agentTasks.isEmpty {
                        Text(uiText("暂无任务", "No tasks")).foregroundStyle(.secondary)
                    }
                }
            }
        }.padding(24).frame(width: 640, height: 440)
    }
}

extension UnifiedAgentState {
    var uiTitle: String {
        switch self {
        case .unassigned: uiText("未分配", "Unassigned")
        case .idle: uiText("空闲", "Idle")
        case .thinking: uiText("运行中", "Working")
        case .complete: uiText("已完成", "Done")
        case .requiresInput: uiText("等待输入", "Needs input")
        case .error: uiText("出错", "Error")
        }
    }
    var uiColor: Color {
        switch self {
        case .thinking: .blue
        case .requiresInput: .orange
        case .complete: .green
        case .error: .pink
        case .idle, .unassigned: .secondary
        }
    }
}
