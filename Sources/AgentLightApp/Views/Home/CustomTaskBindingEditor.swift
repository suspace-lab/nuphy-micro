import AgentLightCore
import SwiftUI

struct CustomTaskBindingEditor: View {
    let tasks: [CanonicalAgentTask]
    let bindings: [Int: String]
    let supportedKeyCount: Int
    var onAssign: (String?, Int) -> Void
    @Binding var selectedKey: Int?

    private var key: Int { selectedKey ?? 1 }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Picker(uiText("按键", "Key"), selection: Binding(
                    get: { key }, set: { selectedKey = $0 }
                )) {
                    ForEach(1...10, id: \.self) { number in
                        Text(number == 10 ? "0" : "\(number)").tag(number)
                    }
                }.frame(width: 100)
                Picker(uiText("任务", "Task"), selection: Binding(
                    get: { bindings[key] ?? "" },
                    set: { onAssign($0.isEmpty ? nil : $0, key) }
                )) {
                    Text(uiText("键盘默认（不绑定）", "Keyboard default (unbound)")).tag("")
                    if let id = bindings[key], !tasks.contains(where: { $0.id == id }) {
                        Text(uiText("已绑定任务（暂不可用）", "Assigned task (unavailable)")).tag(id)
                    }
                    ForEach(tasks) { task in
                        Text(task.provider.displayName + " · " + (task.title ?? task.cwd.map { URL(fileURLWithPath: $0).lastPathComponent } ?? task.sessionID))
                            .tag(task.id)
                    }
                }
                .frame(maxWidth: .infinity)
            }
            Text(uiText("同一任务只能绑定一个键；选到其他键会移动绑定。自动分配布局单独保留。", "Each task uses one key; selecting it on another key moves the binding. Automatic layouts are saved separately."))
                .font(.system(size: 11)).foregroundStyle(.secondary)
            if key > supportedKeyCount {
                Text(uiText("当前设备仅支持前 \(supportedKeyCount) 个键，此绑定会保存到支持的设备使用。", "This device supports the first \(supportedKeyCount) keys. This binding is saved for a supported device."))
                    .font(.system(size: 11)).foregroundStyle(.orange)
            }
        }
    }
}
