import AppKit
import AgentLightCore
import AgentLightHID
import SwiftUI

/// Preserve the original film-to-vector introduction, then carry the same
/// keyboard through the working pages with a shared geometry transition.
struct KeyboardHomeView: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Namespace private var keyboardTransition
    @State private var introPhase = IntroPhase.movie
    @State private var videoReady = false
    @State private var interactionsReady = false
    @Bindable var model: AppModel
    @State private var bindingStore = KeyboardBindingStore()
    @State private var page = KeyboardPage.keys
    @AppStorage(AppLanguage.storageKey) private var language = AppLanguage.simplifiedChinese.rawValue

    var body: some View {
        GeometryReader { viewport in
            ZStack {
                artworkBackground
                if introPhase != .ready || page != .keys {
                    let scale = min(viewport.size.width / KeyboardLayout.referenceSize.width,
                                    viewport.size.height / KeyboardLayout.referenceSize.height)
                    KeyboardSceneView()
                        .frame(width: KeyboardLayout.referenceSize.width * scale,
                               height: KeyboardLayout.referenceSize.height * scale)
                        .drawingGroup(opaque: true, colorMode: .nonLinear)
                        .matchedGeometryEffect(id: "keyboard", in: keyboardTransition)
                        .position(x: viewport.size.width * (page == .keys ? 0.5 : 0.64),
                                  y: viewport.size.height * (page == .keys ? 0.5 : 0.66))
                        .opacity(introPhase == .movie ? 0 : (page == .keys ? 1 : 0.07))
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                }
                if introPhase == .movie {
                    if let poster = KeyboardAnimationArtwork.poster, !videoReady {
                        Image(nsImage: poster).resizable().aspectRatio(contentMode: .fit)
                            .allowsHitTesting(false)
                    }
                    transitionVideo
                }
                if introPhase == .ready {
                    mainInterface
                        .allowsHitTesting(interactionsReady)
                        .transition(.opacity)
                }
            }
            .clipped()
        }
        .background(artworkBackground)
        .preferredColorScheme(.light)
        .environment(\.locale, AppLanguage(rawValue: language)?.locale ?? AppLanguage.simplifiedChinese.locale)
        .task {
            model.setAgentKeyBindings(bindingStore.bindings)
            if reduceMotion { introPhase = .ready; interactionsReady = true }
        }
        .task(id: introPhase) {
            guard introPhase == .settling else { return }
            try? await Task.sleep(for: .milliseconds(80))
            guard !Task.isCancelled else { return }
            withAnimation(sceneAnimation) { introPhase = .ready }
        }
        .task(id: introPhase == .ready) {
            guard introPhase == .ready else { return }
            if !reduceMotion { try? await Task.sleep(for: .milliseconds(820)) }
            guard !Task.isCancelled else { return }
            interactionsReady = true
        }
        .onChange(of: bindingStore.bindings) { model.setAgentKeyBindings(bindingStore.bindings) }
        .onChange(of: page) { bindingStore.activeAssignment = nil }
    }

    private var artworkBackground: Color { Color(red: 251 / 255, green: 251 / 255, blue: 251 / 255) }
    private var sceneAnimation: Animation? {
        reduceMotion ? nil : .timingCurve(0.22, 0.78, 0.20, 1, duration: 0.82)
    }

    private var transitionVideo: some View {
        KeyboardVideoView(
            onReadyToDisplay: { videoReady = true },
            onPlaybackCompleted: finishMovie,
            onPlaybackFailed: { _ in finishMovie() }
        )
        .scaleEffect(1.012)
        .mask { Rectangle().padding(10).blur(radius: 22) }
        .overlay(alignment: .top) {
            LinearGradient(stops: [
                .init(color: artworkBackground, location: 0),
                .init(color: artworkBackground, location: 0.16),
                .init(color: artworkBackground.opacity(0.70), location: 0.48),
                .init(color: .clear, location: 1)
            ], startPoint: .top, endPoint: .bottom)
            .frame(height: 132).allowsHitTesting(false)
        }
        .opacity(videoReady ? 1 : 0)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    private func finishMovie() {
        guard introPhase == .movie else { return }
        var transaction = Transaction()
        transaction.disablesAnimations = true
        withTransaction(transaction) { introPhase = .settling }
    }

    private var mainInterface: some View {
        VStack(spacing: 0) {
            HStack(spacing: 24) {
                VStack(alignment: .leading, spacing: 3) {
                    Text("Nuphy Micro").font(.system(size: 19, weight: .semibold))
                    Text(uiText("每个键，一个任务", "A task at every key"))
                        .font(.system(size: 12)).foregroundStyle(.secondary)
                }
                Spacer()
                ForEach(KeyboardPage.allCases) { item in
                    Button { withAnimation(sceneAnimation) { page = item } } label: {
                        Text(item.title)
                            .font(.system(size: 13, weight: page == item ? .semibold : .medium))
                            .foregroundStyle(page == item ? Color.primary : .secondary)
                            .padding(.horizontal, 15).padding(.vertical, 9)
                            .background(page == item ? Color.black.opacity(0.055) : .clear, in: Capsule())
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(page == item ? .isSelected : [])
                }
            }
            .padding(.horizontal, 32).padding(.top, 28).padding(.bottom, 14)
            if page == .settings {
                HomeOptionView(model: model)
            } else {
                AgentKeysView(
                    model: model, bindingStore: bindingStore,
                    tab: Binding(get: { page == .source ? .source : .keys },
                                 set: { newTab in withAnimation(sceneAnimation) { page = newTab == .source ? .source : .keys } }),
                    onSettings: { withAnimation(sceneAnimation) { page = .settings } },
                    sceneNamespace: keyboardTransition
                )
            }
        }
    }
}

private enum IntroPhase { case movie, settling, ready }

private enum KeyboardPage: CaseIterable, Identifiable {
    case keys, source, settings
    var id: Self { self }
    var title: String {
        switch self {
        case .keys: uiText("键盘", "Keyboard")
        case .source: uiText("来源", "Sources")
        case .settings: uiText("设置", "Settings")
        }
    }
}

/// Uses the same saved language as the application menu.
func uiText(_ chinese: String, _ english: String) -> String {
    AppLanguage.current == .simplifiedChinese ? chinese : english
}

private struct HomeOptionView: View {
    @Bindable var model: AppModel
    @AppStorage(AppLanguage.storageKey) private var languageRawValue = AppLanguage.simplifiedChinese.rawValue
    @State private var launchAtLoginStatus = LaunchAtLoginStatus.disabled
    @State private var launchAtLoginError: String?

    private let launchAtLogin = LaunchAtLoginController()

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                Text(uiText("设置", "Settings"))
                    .font(.system(size: 27, weight: .semibold))
                    .padding(.bottom, 2)

                optionSection(uiText("Agent", "Agent")) {
                    optionActionRow(
                        "Codex Micro",
                        detail: codexMicroDetail,
                        actionTitle: model.codexMicroStatus.isRunning ? uiText("停止", "Stop") : uiText("启动", "Start")
                    ) {
                        model.toggleCodexMicroNativeShim()
                    }
                    if let error = model.integrationError {
                        optionError(error)
                    }
                }

                optionSection(uiText("键盘", "Keyboard")) {
                    optionActionRow(
                        model.keyboardModel ?? "NuPhy Keyboard",
                        detail: keyboardConnectionDetail,
                        actionTitle: model.hidAccessState == .denied ? uiText("允许访问", "Allow Access") : uiText("重新检测", "Check Again")
                    ) {
                        if model.hidAccessState == .denied {
                            model.requestHIDAccess()
                        } else {
                            model.refreshConnection()
                        }
                    }
                    Divider()
                    optionToggle(
                        uiText("键盘增强模式", "Keyboard enhancement"),
                        detail: uiText("允许 Nuphy Micro 控制 Agent 状态灯。", "Allow Nuphy Micro to control Agent key lighting."),
                        isOn: Binding(
                            get: { model.enhancedKeyboardEnabled },
                            set: { model.setEnhancedKeyboardEnabled($0) }
                        )
                    )
                    Divider()
                    HStack(spacing: 14) {
                        optionLabel(
                            uiText("蓝牙传输模式", "Bluetooth transmission"),
                            detail: uiText("标准模式响应更快；连接不稳定时可选择兼容模式。", "Full is faster; Safe improves compatibility with unstable links.")
                        )
                        Spacer()
                        Picker("", selection: Binding(
                            get: { model.agentWireCapability },
                            set: { model.setAgentWireCapability($0) }
                        )) {
                            Text(uiText("标准模式", "Full 8-bit")).tag(AgentWireCapability.full8Bit)
                            Text(uiText("兼容模式", "Safe 5-bit")).tag(AgentWireCapability.safe5Bit)
                        }
                        .labelsHidden()
                        .frame(width: 120)
                    }
                    .padding(.vertical, 4)
                    .disabled(!model.enhancedKeyboardEnabled)
                    .opacity(model.enhancedKeyboardEnabled ? 1 : 0.5)
                    Divider()
                    optionToggle(
                        uiText("数字键状态灯", "Number-row status lights"),
                        detail: uiText("在数字键上显示 Agent 状态。", "Show Agent state on the number row."),
                        isOn: Binding(
                            get: { model.enhancedSlotLightsEnabled },
                            set: { model.setEnhancedSlotLightsEnabled($0) }
                        ),
                        enabled: model.enhancedKeyboardEnabled
                    )
                    Divider()
                    optionToggle(
                        uiText("右侧状态灯", "Right status bar"),
                        detail: uiText("汇总显示当前任务的状态。", "Show the aggregate state of visible sessions."),
                        isOn: Binding(
                            get: { model.enhancedStatusBarEnabled },
                            set: { model.setEnhancedStatusBarEnabled($0) }
                        ),
                        enabled: model.enhancedKeyboardEnabled
                    )
                    Divider()
                    HStack(spacing: 14) {
                        optionLabel(uiText("亮度", "Brightness"), detail: uiText("同时调整数字键和右侧状态灯的亮度。", "Number-row and status-bar output."))
                        Spacer()
                        Slider(
                            value: Binding(
                                get: { Double(model.enhancedBrightnessPercent) },
                                set: { model.setEnhancedBrightnessPercent(Int($0.rounded())) }
                            ),
                            in: 0...100,
                            step: 5
                        )
                        .frame(width: 150)
                        Text("\(model.enhancedBrightnessPercent)%")
                            .font(.system(size: 11, weight: .medium, design: .monospaced))
                            .frame(width: 38, alignment: .trailing)
                    }
                    .padding(.vertical, 4)
                    .disabled(!model.enhancedKeyboardEnabled)
                    .opacity(model.enhancedKeyboardEnabled ? 1 : 0.5)

                    Divider()
                    HStack(spacing: 14) {
                        optionLabel(uiText("完成绿灯自动消失", "Clear completed green lights"),
                                    detail: uiText("完成后等待的秒数；0 表示不自动消失。长按跳转成功后立即清除。", "Seconds after completion; 0 disables the timeout. Successful long-press navigation clears immediately."))
                        Spacer()
                        TextField(uiText("秒", "Seconds"), value: Binding(
                            get: { model.completionAutoClearSeconds },
                            set: { model.setCompletionAutoClearSeconds($0) }
                        ), format: .number.grouping(.never))
                        .textFieldStyle(.roundedBorder)
                        .frame(width: 75)
                        .accessibilityLabel(uiText("完成绿灯持续秒数", "Completed green duration in seconds"))
                        Text(uiText("秒", "sec"))
                    }
                    .padding(.vertical, 4)

                    if let error = model.keyboardError {
                        Divider()
                        optionError(error)
                    }
                }

                optionSection(uiText("应用", "App")) {
                    HStack {
                        optionLabel(uiText("语言", "Language"), detail: uiText("选择应用界面语言。", "Choose the interface language."))
                        Spacer()
                        Picker("", selection: $languageRawValue) {
                            ForEach(AppLanguage.allCases) { language in
                                Text(language.nativeName).tag(language.rawValue)
                            }
                        }
                        .labelsHidden()
                        .frame(width: 128)
                    }
                    .padding(.vertical, 4)
                    Divider()
                    optionToggle(
                        uiText("登录时启动", "Launch at login"),
                        detail: launchAtLoginDetail,
                        isOn: launchAtLoginBinding
                    )
                    if let launchAtLoginError {
                        optionError(launchAtLoginError)
                    }
                }
            }
            .padding(.top, 8)
            .padding(.bottom, 32)
            .padding(.horizontal, 42)
        }
        .frame(maxWidth: 760, maxHeight: .infinity, alignment: .leading)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onChange(of: languageRawValue) {
            NotificationCenter.default.post(name: .nuphyMicroLanguageDidChange, object: nil)
        }
        .onAppear {
            launchAtLoginStatus = launchAtLogin.status
            model.refreshConnection()
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            launchAtLoginStatus = launchAtLogin.status
        }
    }

    private func optionSection<Content: View>(
        _ title: String,
        @ViewBuilder content: () -> Content
    ) -> some View {
        VStack(alignment: .leading, spacing: 9) {
            Text(title.uppercased())
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(.secondary)
                .padding(.leading, 3)
            VStack(spacing: 13) { content() }
                .padding(16)
                .background(Color.white.opacity(0.62), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                .overlay {
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .stroke(Color.black.opacity(0.07), lineWidth: 1)
                }
        }
    }

    private func optionToggle(
        _ title: String,
        detail: String,
        isOn: Binding<Bool>,
        enabled: Bool = true
    ) -> some View {
        HStack(spacing: 18) {
            optionLabel(title, detail: detail)
            Spacer()
            Toggle("", isOn: isOn).labelsHidden().toggleStyle(.switch).controlSize(.small)
        }
        .disabled(!enabled)
        .opacity(enabled ? 1 : 0.5)
    }

    private func optionActionRow(
        _ title: String,
        detail: String,
        actionTitle: String,
        action: @escaping () -> Void
    ) -> some View {
        HStack(spacing: 18) {
            optionLabel(title, detail: detail)
            Spacer()
            Button(actionTitle, action: action)
                .controlSize(.small)
        }
    }

    private func optionLabel(_ title: String, detail: String) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title).font(.system(size: 13, weight: .medium))
            Text(detail).font(.system(size: 11)).foregroundStyle(.secondary)
        }
    }

    private func optionError(_ message: String) -> some View {
        Label(message, systemImage: "exclamationmark.triangle.fill")
            .font(.system(size: 10.5))
            .foregroundStyle(.red)
            .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var codexMicroDetail: String {
        switch model.codexMicroStatus {
        case .stopped: uiText("Codex 状态来源已停止。", "Native Shim is stopped.")
        case .launching: uiText("正在启动 Codex 状态来源…", "Starting Native Shim…")
        case .waitingForChatGPT: uiText("等待 Codex 应用连接。", "Waiting for ChatGPT.")
        case .connected: uiText("已连接 Codex，可接收最多六个任务的状态。", "Connected to the native six-slot source.")
        case .incompatible: uiText("当前 Codex 版本暂不兼容。", "The current ChatGPT protocol is incompatible.")
        case .failed: uiText("Codex 状态来源启动失败。", "Native Shim failed to start.")
        }
    }

    private var keyboardConnectionDetail: String {
        if model.isConnected { return uiText("已连接兼容键盘。", "Compatible keyboard connected. ") + firmwareStatusDetail }
        return switch model.hidAccessState {
        case .unknown: uiText("正在检测兼容键盘…", "Checking for a compatible keyboard…")
        case .denied: uiText("需要输入监控权限。", "Input Monitoring access is required.")
        case .granted: uiText("未发现兼容键盘。", "No compatible keyboard found.")
        }
    }

    private var firmwareStatusDetail: String {
        switch model.enhancedKeyboardStatus {
        case .unavailable: uiText("未检测到增强固件。", "Enhanced firmware not detected.")
        case .probing: uiText("正在检测增强固件。", "Checking enhanced firmware.")
        case .ready: uiText("增强固件已就绪。", "Enhanced firmware ready.")
        case .syncing: uiText("正在同步灯光。", "Synchronizing lighting.")
        case .active: uiText("增强灯光已启用。", "Enhanced lighting active.")
        case .incompatible: uiText("固件不兼容。", "Firmware is incompatible.")
        case .failed: uiText("增强连接失败。", "Enhanced connection failed.")
        }
    }

    private var launchAtLoginDetail: String {
        if launchAtLoginStatus == .requiresApproval {
            return uiText("请在系统设置 > 登录项中允许 Nuphy Micro。", "Allow Nuphy Micro in System Settings > Login Items.")
        }
        return uiText("登录后自动启动，可从菜单栏打开。", "Keep Nuphy Micro available from the menu bar after login.")
    }

    private var launchAtLoginBinding: Binding<Bool> {
        Binding(
            get: { launchAtLoginStatus.isOn },
            set: { enabled in
                do {
                    try launchAtLogin.setEnabled(enabled)
                    launchAtLoginStatus = launchAtLogin.status
                    launchAtLoginError = nil
                } catch {
                    launchAtLoginStatus = launchAtLogin.status
                    launchAtLoginError = "Could not change launch at login: \(error.localizedDescription)"
                }
            }
        )
    }
}


private enum KeyboardAnimationArtwork {
    static let referenceSize = CGSize(width: 2560, height: 1440)

    static var poster: NSImage? {
        image(named: "keyboard-poster")
    }

    private static func image(named name: String) -> NSImage? {
        if let url = Bundle.main.url(
            forResource: name,
            withExtension: "png",
            subdirectory: "KeyboardAnimation"
        ), let image = NSImage(contentsOf: url) {
            return image
        }
        if let url = Bundle.module.url(
            forResource: name,
            withExtension: "png",
            subdirectory: "KeyboardAnimation"
        ) {
            return NSImage(contentsOf: url)
        }
        return nil
    }
}
