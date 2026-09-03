import AppKit
import AgentLightCore
import AgentLightHID
import SwiftUI

struct KeyboardHomeView: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Bindable var model: AppModel
    @State private var videoPresented = false
    @State private var videoReady = false
    @State private var mainInterfacePresented = false
    @State private var menuPresented = false
    @State private var destination: HomeDestination?
    @State private var introStarted = false
    @State private var bindingStore = KeyboardBindingStore()
    @State private var agentKeysTab = AgentKeysTab.keys

    init(model: AppModel) {
        self.model = model
    }

    var body: some View {
        ZStack {
            artworkBackground

            poster
                .opacity(posterIsVisible ? 1 : 0)
                .allowsHitTesting(false)

            if videoPresented {
                transitionVideo
            }

            if mainInterfacePresented {
                KeyboardInteractiveSurface(
                    bindingStore: bindingStore,
                    agentKeysFocused: destination == .agentKeys && agentKeysTab == .keys,
                    snapshot: model.codexMicroSnapshot,
                    agentTasks: model.agentTasks,
                    taskIDsByKey: model.agentKeyTaskIDsByKey,
                    lightingEnabled: model.enhancedKeyboardEnabled && model.enhancedSlotLightsEnabled,
                    activeKeyCount: model.enhancedActiveKeyCount,
                    brightnessPercent: model.enhancedBrightnessPercent
                )

                if menuPresented, destination == nil {
                    HomeGlassMenu(
                        onSelect: openDestination,
                        onLaunchCodex: model.launchCodex,
                        isCodexLaunched: model.codexMicroStatus.isRunning
                    )
                        .transition(.opacity.combined(with: .move(edge: .leading)))
                }

                if let destination {
                    destinationOverlay(destination)
                        .transition(.opacity)
                }
            }
        }
        .background(artworkBackground)
        .preferredColorScheme(.light)
        .task {
            guard !introStarted else { return }
            introStarted = true
            model.setAgentKeyBindings(bindingStore.bindings)
            await Task.yield()
            beginIntro()
        }
        .onChange(of: bindingStore.bindings) {
            model.setAgentKeyBindings(bindingStore.bindings)
        }
    }

    private var transitionVideo: some View {
        KeyboardVideoView(
            onReadyToDisplay: { videoReady = true },
            onPlaybackCompleted: enterMainInterface,
            onPlaybackFailed: { _ in enterMainInterface() }
        )
        .scaleEffect(1.012)
        .mask {
            Rectangle()
                .padding(10)
                .blur(radius: 22)
        }
        .overlay(alignment: .top) {
            LinearGradient(
                stops: [
                    .init(color: artworkBackground, location: 0),
                    .init(color: artworkBackground, location: 0.16),
                    .init(color: artworkBackground.opacity(0.70), location: 0.48),
                    .init(color: .clear, location: 1),
                ],
                startPoint: .top,
                endPoint: .bottom
            )
            .frame(height: 132)
            .allowsHitTesting(false)
        }
        .opacity(videoReady && !mainInterfacePresented ? 1 : 0)
        .allowsHitTesting(false)
    }

    @ViewBuilder
    private func destinationOverlay(_ destination: HomeDestination) -> some View {
        ZStack(alignment: .topLeading) {
            SecondaryPageHeader(title: destination.title, onBack: returnHome)
                .padding(.leading, 28)
                .padding(.top, 22)

            switch destination {
            case .agentKeys:
                AgentKeysView(model: model, bindingStore: bindingStore, tab: $agentKeysTab)
            case .viaSettings:
                ComingSoonPanel(
                    title: "VIA Settings",
                    detail: "VIA 键位与灯光配置将在这里接入。",
                    symbol: "keyboard.badge.ellipsis"
                )
            case .option:
                HomeOptionView(model: model)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    @ViewBuilder
    private var poster: some View {
        GeometryReader { proxy in
            let imageRect = aspectFitRect(
                contentSize: KeyboardAnimationArtwork.referenceSize,
                in: proxy.size
            )

            if let image = KeyboardAnimationArtwork.poster {
                Image(nsImage: image)
                    .resizable()
                    .interpolation(.high)
                    .aspectRatio(contentMode: .fit)
                    .frame(width: imageRect.width, height: imageRect.height)
                    .position(x: imageRect.midX, y: imageRect.midY)
            }
        }
    }

    private func beginIntro() {
        if reduceMotion {
            enterMainInterface()
        } else {
            videoReady = false
            videoPresented = true
        }
    }

    private func enterMainInterface() {
        guard !mainInterfacePresented else { return }
        var transaction = Transaction()
        transaction.disablesAnimations = true
        withTransaction(transaction) {
            videoPresented = false
            videoReady = false
            mainInterfacePresented = true
        }
        withAnimation(.easeOut(duration: reduceMotion ? 0 : 0.42)) {
            menuPresented = true
        }
    }

    private func openDestination(_ newDestination: HomeDestination) {
        withAnimation(.easeInOut(duration: reduceMotion ? 0 : 0.28)) {
            menuPresented = false
            destination = newDestination
        }
    }

    private func returnHome() {
        withAnimation(.easeInOut(duration: reduceMotion ? 0 : 0.28)) {
            destination = nil
        }
        Task { @MainActor in
            if !reduceMotion {
                try? await Task.sleep(for: .milliseconds(850))
            }
            guard destination == nil else { return }
            withAnimation(.easeOut(duration: reduceMotion ? 0 : 0.34)) {
                menuPresented = true
            }
        }
    }

    private var posterIsVisible: Bool {
        if videoPresented { return !videoReady }
        return !mainInterfacePresented
    }

    private var artworkBackground: Color {
        Color(red: 251.0 / 255.0, green: 251.0 / 255.0, blue: 251.0 / 255.0)
    }

    private func aspectFitRect(contentSize: CGSize, in containerSize: CGSize) -> CGRect {
        guard contentSize.width > 0, contentSize.height > 0,
              containerSize.width > 0, containerSize.height > 0 else { return .zero }
        let scale = min(containerSize.width / contentSize.width, containerSize.height / contentSize.height)
        let size = CGSize(width: contentSize.width * scale, height: contentSize.height * scale)
        return CGRect(
            x: (containerSize.width - size.width) / 2,
            y: (containerSize.height - size.height) / 2,
            width: size.width,
            height: size.height
        )
    }
}

private enum HomeDestination: String, CaseIterable, Identifiable {
    case agentKeys
    case viaSettings
    case option

    var id: String { rawValue }

    var title: String {
        switch self {
        case .agentKeys: "Agent Keys"
        case .viaSettings: "VIA Settings"
        case .option: "Option"
        }
    }

    var symbol: String {
        switch self {
        case .agentKeys: "number"
        case .viaSettings: "keyboard"
        case .option: "slider.horizontal.3"
        }
    }
}

private struct HomeGlassMenu: View {
    let onSelect: (HomeDestination) -> Void
    let onLaunchCodex: () -> Void
    let isCodexLaunched: Bool
    @State private var hoveredDestination: HomeDestination?
    @State private var launchCodexHovered = false

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            ForEach(HomeDestination.allCases) { destination in
                Button {
                    onSelect(destination)
                } label: {
                    HStack(spacing: 13) {
                        Image(systemName: destination.symbol)
                            .font(.system(size: 15, weight: .semibold))
                            .frame(width: 21)
                        Text(destination.title)
                            .font(.system(
                                size: hoveredDestination == destination ? 20 : 16,
                                weight: hoveredDestination == destination ? .semibold : .medium
                            ))
                            .animation(.spring(response: 0.24, dampingFraction: 0.78), value: hoveredDestination)
                        Spacer(minLength: 18)
                        Image(systemName: "chevron.right")
                            .font(.system(size: 10, weight: .bold))
                            .opacity(hoveredDestination == destination ? 0.72 : 0.25)
                    }
                    .foregroundStyle(Color.black.opacity(hoveredDestination == destination ? 0.88 : 0.66))
                    .padding(.horizontal, 17)
                    .frame(width: 248, height: 56, alignment: .leading)
                    .background(
                        Color.white.opacity(hoveredDestination == destination ? 0.34 : 0.08),
                        in: RoundedRectangle(cornerRadius: 15, style: .continuous)
                    )
                    .contentShape(RoundedRectangle(cornerRadius: 15, style: .continuous))
                }
                .buttonStyle(.plain)
                .onHover { hovering in
                    hoveredDestination = hovering ? destination : (hoveredDestination == destination ? nil : hoveredDestination)
                }
            }

            Divider()
                .padding(.horizontal, 9)

            Button(action: onLaunchCodex) {
                HStack(spacing: 13) {
                    Image(systemName: "sparkles")
                        .font(.system(size: 15, weight: .semibold))
                        .frame(width: 21)
                    Text(isCodexLaunched ? "Codex Launched" : "Launch Codex")
                        .font(.system(
                            size: launchCodexHovered ? 20 : 16,
                            weight: launchCodexHovered ? .semibold : .medium
                        ))
                        .animation(.spring(response: 0.24, dampingFraction: 0.78), value: launchCodexHovered)
                    Spacer(minLength: 18)
                }
                .foregroundStyle(Color.black.opacity(launchCodexHovered ? 0.88 : 0.66))
                .padding(.horizontal, 17)
                .frame(width: 248, height: 56, alignment: .leading)
                .background(
                    Color.white.opacity(launchCodexHovered ? 0.34 : 0.08),
                    in: RoundedRectangle(cornerRadius: 15, style: .continuous)
                )
                .contentShape(RoundedRectangle(cornerRadius: 15, style: .continuous))
            }
            .buttonStyle(.plain)
            .disabled(isCodexLaunched)
            .onHover { launchCodexHovered = $0 }
        }
        .padding(12)
        .frame(width: 272, alignment: .leading)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 22, style: .continuous)
                .stroke(Color.white.opacity(0.62), lineWidth: 1)
        }
        .shadow(color: .black.opacity(0.10), radius: 24, y: 10)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        .padding(.leading, 26)
    }
}

private struct SecondaryPageHeader: View {
    let title: String
    let onBack: () -> Void

    var body: some View {
        Button(action: onBack) {
            HStack(spacing: 10) {
                Image(systemName: "arrow.left")
                    .font(.system(size: 14, weight: .semibold))
                Text(title)
                    .font(.system(size: 17, weight: .semibold))
            }
            .foregroundStyle(Color.black.opacity(0.82))
            .padding(.horizontal, 13)
            .frame(height: 40)
            .background(.ultraThinMaterial, in: Capsule())
            .overlay { Capsule().stroke(Color.white.opacity(0.7), lineWidth: 1) }
            .shadow(color: .black.opacity(0.07), radius: 12, y: 5)
        }
        .buttonStyle(.plain)
        .help("返回主界面")
    }
}

private struct ComingSoonPanel: View {
    let title: String
    let detail: String
    let symbol: String

    var body: some View {
        VStack(spacing: 12) {
            Image(systemName: symbol)
                .font(.system(size: 28, weight: .medium))
            Text(title).font(.system(size: 18, weight: .semibold))
            Text(detail)
                .font(.system(size: 13))
                .foregroundStyle(.secondary)
        }
        .padding(32)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 20, style: .continuous)
                .stroke(Color.white.opacity(0.7), lineWidth: 1)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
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
                Text("Settings")
                    .font(.system(size: 27, weight: .semibold))
                    .padding(.bottom, 2)

                optionSection("Agent") {
                    optionActionRow(
                        "Codex Micro",
                        detail: codexMicroDetail,
                        actionTitle: model.codexMicroStatus.isRunning ? "Stop" : "Start"
                    ) {
                        model.toggleCodexMicroNativeShim()
                    }
                    if let error = model.integrationError {
                        optionError(error)
                    }
                }

                optionSection("Keyboard") {
                    optionActionRow(
                        model.keyboardModel ?? "NuPhy Keyboard",
                        detail: keyboardConnectionDetail,
                        actionTitle: model.hidAccessState == .denied ? "Allow Access" : "Check Again"
                    ) {
                        if model.hidAccessState == .denied {
                            model.requestHIDAccess()
                        } else {
                            model.refreshConnection()
                        }
                    }
                    Divider()
                    optionToggle(
                        "Keyboard enhancement",
                        detail: "Allow Nuphy Micro to control Agent key lighting.",
                        isOn: Binding(
                            get: { model.enhancedKeyboardEnabled },
                            set: { model.setEnhancedKeyboardEnabled($0) }
                        )
                    )
                    Divider()
                    HStack(spacing: 14) {
                        optionLabel(
                            "Bluetooth transmission",
                            detail: "Full is faster; Safe improves compatibility with unstable links."
                        )
                        Spacer()
                        Picker("", selection: Binding(
                            get: { model.agentWireCapability },
                            set: { model.setAgentWireCapability($0) }
                        )) {
                            Text("Full 8-bit").tag(AgentWireCapability.full8Bit)
                            Text("Safe 5-bit").tag(AgentWireCapability.safe5Bit)
                        }
                        .labelsHidden()
                        .frame(width: 120)
                    }
                    .padding(.vertical, 4)
                    .disabled(!model.enhancedKeyboardEnabled)
                    .opacity(model.enhancedKeyboardEnabled ? 1 : 0.5)
                    Divider()
                    optionToggle(
                        "Number-row status lights",
                        detail: "Show Agent state on the number row.",
                        isOn: Binding(
                            get: { model.enhancedSlotLightsEnabled },
                            set: { model.setEnhancedSlotLightsEnabled($0) }
                        ),
                        enabled: model.enhancedKeyboardEnabled
                    )
                    Divider()
                    optionToggle(
                        "Right status bar",
                        detail: "Show the aggregate state of visible sessions.",
                        isOn: Binding(
                            get: { model.enhancedStatusBarEnabled },
                            set: { model.setEnhancedStatusBarEnabled($0) }
                        ),
                        enabled: model.enhancedKeyboardEnabled
                    )
                    Divider()
                    HStack(spacing: 14) {
                        optionLabel("Brightness", detail: "Number-row and status-bar output.")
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

                    if let error = model.keyboardError {
                        Divider()
                        optionError(error)
                    }
                }

                optionSection("App") {
                    HStack {
                        optionLabel("Language", detail: "Choose the interface language.")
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
                        "Launch at login",
                        detail: launchAtLoginDetail,
                        isOn: launchAtLoginBinding
                    )
                    if let launchAtLoginError {
                        optionError(launchAtLoginError)
                    }
                }
            }
            .padding(.top, 92)
            .padding(.bottom, 32)
            .padding(.horizontal, 42)
        }
        .frame(maxWidth: 650, maxHeight: .infinity, alignment: .leading)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 24, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 24, style: .continuous)
                .stroke(Color.white.opacity(0.68), lineWidth: 1)
        }
        .shadow(color: .black.opacity(0.08), radius: 24, y: 10)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .trailing)
        .padding(.vertical, 22)
        .padding(.trailing, 28)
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
        case .stopped: "Native Shim is stopped."
        case .launching: "Starting Native Shim…"
        case .waitingForChatGPT: "Waiting for ChatGPT."
        case .connected: "Connected to the native six-slot source."
        case .incompatible: "The current ChatGPT protocol is incompatible."
        case .failed: "Native Shim failed to start."
        }
    }

    private var keyboardConnectionDetail: String {
        if model.isConnected { return "Compatible keyboard connected. \(firmwareStatusDetail)" }
        return switch model.hidAccessState {
        case .unknown: "Checking for a compatible keyboard…"
        case .denied: "Input Monitoring access is required."
        case .granted: "No compatible keyboard found."
        }
    }

    private var firmwareStatusDetail: String {
        switch model.enhancedKeyboardStatus {
        case .unavailable: "Enhanced firmware not detected."
        case .probing: "Checking enhanced firmware."
        case .ready: "Enhanced firmware ready."
        case .syncing: "Synchronizing lighting."
        case .active: "Enhanced lighting active."
        case .incompatible: "Firmware is incompatible."
        case .failed: "Enhanced connection failed."
        }
    }

    private var launchAtLoginDetail: String {
        if launchAtLoginStatus == .requiresApproval {
            return "Allow Nuphy Micro in System Settings > Login Items."
        }
        return "Keep Nuphy Micro available from the menu bar after login."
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
