import SwiftUI

struct KeyboardBindingPopover: View {
    let keyNumber: Int
    let existingBinding: KeyboardKeyBinding?
    let onSave: (KeyboardBindingPurpose, KeyboardBindingProvider) -> Void
    let onClear: () -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var purpose: KeyboardBindingPurpose
    @State private var provider: KeyboardBindingProvider

    init(
        keyNumber: Int,
        binding: KeyboardKeyBinding?,
        onSave: @escaping (KeyboardBindingPurpose, KeyboardBindingProvider) -> Void,
        onClear: @escaping () -> Void
    ) {
        self.keyNumber = keyNumber
        existingBinding = binding
        self.onSave = onSave
        self.onClear = onClear
        _purpose = State(initialValue: binding?.purpose ?? .status)
        _provider = State(initialValue: binding?.provider ?? .none)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 3) {
                Text("数字键 \(keyNumber == 10 ? 0 : keyNumber)")
                    .font(.headline)
                Text("设置这个键对应的 Agent 行为")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Form {
                Picker("用途", selection: $purpose) {
                    ForEach(KeyboardBindingPurpose.allCases) { purpose in
                        Text(purpose.title).tag(purpose)
                    }
                }

                Picker("Agent", selection: $provider) {
                    ForEach(KeyboardBindingProvider.allCases) { provider in
                        Text(provider.title).tag(provider)
                    }
                }
            }
            .formStyle(.grouped)
            .scrollDisabled(true)
            .frame(height: 100)

            HStack {
                Button("清除", role: .destructive) {
                    onClear()
                    dismiss()
                }
                .disabled(existingBinding == nil)

                Spacer()

                Button("取消") {
                    dismiss()
                }
                .keyboardShortcut(.cancelAction)

                Button("完成") {
                    if provider == .none {
                        onClear()
                    } else {
                        onSave(purpose, provider)
                    }
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(18)
        .frame(width: 320)
    }
}
