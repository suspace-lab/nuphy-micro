import AgentLightCore
import SwiftUI

struct NativeHookHistoryView: View {
    let records: [NativeHookTriggerRecord]
    let onClear: () -> Void
    @State private var providerFilter = ""

    private var filteredRecords: [NativeHookTriggerRecord] {
        records.filter { providerFilter.isEmpty || $0.provider.rawValue == providerFilter }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text(uiText("最近触发 · \(records.count)/100", "Recent activity · \(records.count)/100"))
                    .font(.system(size: 13, weight: .semibold))
                Spacer()
                Picker(uiText("Agent 筛选", "Filter Agent"), selection: $providerFilter) {
                    Text(uiText("全部 Agent", "All Agents")).tag("")
                    ForEach(Array(Set(records.map { $0.provider.rawValue })).sorted(), id: \.self) { provider in
                        Text(providerTitle(provider)).tag(provider)
                    }
                }.labelsHidden().frame(width: 150)
                Button(uiText("清空记录", "Clear history"), action: onClear).disabled(records.isEmpty)
            }
            Text(uiText("仅保留本次运行中最近 100 条接收记录。未映射事件也会显示；记录不代表该来源当前被采用。", "The latest 100 receipts from this app run, including unmapped events. A receipt does not mean this source is currently selected."))
                .font(.system(size: 12)).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            if filteredRecords.isEmpty {
                Label(records.isEmpty
                    ? uiText("尚未收到触发。请在已配置 Hook 的 Agent 中启动一个任务。", "No triggers received. Start a task in an Agent with hooks configured.")
                    : uiText("此 Agent 暂无记录。", "No records for this Agent."), systemImage: "bolt.horizontal.circle")
                    .font(.system(size: 12)).foregroundStyle(.secondary)
                    .padding(.vertical, 18)
            } else {
                ScrollView {
                    LazyVStack(spacing: 8) {
                        ForEach(filteredRecords) { record in
                            DisclosureGroup {
                                Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: 7) {
                                    if let title = record.title { detail(uiText("任务标题", "Task title"), title) }
                                    detail(uiText("接收时间", "Received"), record.receivedAt.formatted(date: .abbreviated, time: .standard))
                                    detail(uiText("事件时间", "Event time"), record.eventAt.formatted(date: .abbreviated, time: .standard))
                                    detail(uiText("会话", "Session"), record.sessionID)
                                    if let turn = record.turnID { detail(uiText("轮次", "Turn"), turn) }
                                    if let tool = record.toolName { detail(uiText("工具", "Tool"), tool) }
                                    if let cwd = record.cwd { detail(uiText("项目路径", "Project path"), cwd) }
                                    if record.mappedState == nil {
                                        detail(uiText("处理结果", "Result"), uiText("事件已收到，当前未映射为任务状态。", "Received; this event is not currently mapped to a task state."))
                                    }
                                }
                                .font(.system(size: 12)).textSelection(.enabled)
                                .padding(.top, 10).padding(.bottom, 4)
                                .frame(maxWidth: .infinity, alignment: .leading)
                            } label: {
                                HStack(spacing: 10) {
                                    VStack(alignment: .leading, spacing: 4) {
                                        Text(providerTitle(record.provider.rawValue) + " · " + record.eventName)
                                            .font(.system(size: 12, weight: .medium)).lineLimit(1)
                                            .help(record.eventName)
                                        if let title = record.title {
                                            Text(title).font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1).help(title)
                                        }
                                        if let cwd = record.cwd, !cwd.isEmpty {
                                            Label(uiText("项目：", "Project: ") + URL(fileURLWithPath: cwd).lastPathComponent, systemImage: "folder")
                                                .font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1)
                                                .help(cwd)
                                        }
                                    }
                                    Spacer(minLength: 8)
                                    if let state = record.mappedState {
                                        Label(state.uiTitle, systemImage: state.agentKeysSymbol)
                                            .foregroundStyle(state.uiColor)
                                    } else {
                                        Text(uiText("未映射", "Unmapped")).foregroundStyle(.secondary)
                                    }
                                    Text(record.receivedAt, format: .dateTime.hour().minute().second())
                                        .monospacedDigit().foregroundStyle(.secondary)
                                }.font(.system(size: 12))
                            }
                            .padding(10)
                            .background(Color.black.opacity(0.025), in: RoundedRectangle(cornerRadius: 10))
                        }
                    }
                }.frame(height: 320)
            }
        }
        .padding(14)
        .background(Color.white.opacity(0.85), in: RoundedRectangle(cornerRadius: 12))
        .overlay { RoundedRectangle(cornerRadius: 12).stroke(Color.black.opacity(0.06)) }
        .onChange(of: records) {
            if !providerFilter.isEmpty && !records.contains(where: { $0.provider.rawValue == providerFilter }) {
                providerFilter = ""
            }
        }
    }

    private func detail(_ label: String, _ value: String) -> some View {
        GridRow(alignment: .top) {
            Text(label).foregroundStyle(.secondary)
            Text(value).frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func providerTitle(_ raw: String) -> String {
        switch AgentProvider(rawValue: raw) {
        case .codex: "Codex"
        case .claudeCode: "Claude Code"
        case .openCode: "OpenCode"
        case .grokBuild: "Grok Build"
        case .hermes: "Hermes"
        case .openClaw: "OpenClaw"
        case .antigravity: "Antigravity"
        case nil: raw
        }
    }
}
