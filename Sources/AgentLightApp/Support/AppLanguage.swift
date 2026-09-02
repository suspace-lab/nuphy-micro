import Foundation
import SwiftUI

enum AppText {
    case quit
    case window
    case closeWindow
    case agentTab
    case keyboardTab
    case aboutTab
    case agentIntegrations
    case codexMicro
    case codexMicroDescription
    case codexMicroStopped
    case codexMicroLaunching
    case codexMicroWaiting
    case codexMicroConnected
    case codexMicroIncompatible
    case codexMicroStart
    case codexMicroStop
    case codexMicroReplay
    case codexMicroRecord
    case codexMicroStopRecording
    case codexHookFallback
    case codexApprovalRequired
    case unavailable
    case connect
    case pending
    case remove
    case connected
    case connectionStatus
    case lightStatus
    case bluetoothConnected
    case enhancedUSBConnected
    case checkAgain
    case allowAccess
    case nuphyKeyboard
    case checkingKeyboard
    case accessRequired
    case keyboardNotFound
    case keyboardEnhancement
    case keyboardEnhancementDescription
    case enhancementEnabled
    case sixSlotLights
    case activeKeyCount
    case enhancedStatusBar
    case taskSwitching
    case taskSwitchTrigger
    case recordTrigger
    case recordingTrigger
    case unsupportedTrigger
    case enhancementBrightness
    case enhancedUnavailable
    case enhancedProbing
    case enhancedReady
    case enhancedSyncing
    case enhancedActive
    case enhancedIncompatible
    case triggerNone
    case triggerRightCommand
    case triggerLeftControl
    case triggerLeftOption
    case triggerLeftCommand
    case triggerCapsLock
    case working
    case blueFlow
    case waiting
    case amberFlash
    case taskComplete
    case greenBreath
    case idle
    case factoryEffect
    case language
    case launchAtLogin
    case launchAtLoginApproval
    case launchAtLoginFailed
    case aboutDescription
    case diagnostics
    case diagnosticSupported
    case diagnosticUnsupported
    case beginDiagnostic
    case captureSlot
    case diagnosticDigest
    case diagnosticObservedMatches
    case diagnosticObservedFactory
    case diagnosticObservedPurple
    case exportDiagnostics
    case diagnosticPrivacy
    case diagnosticVerdict
}

enum AppLanguage: String, CaseIterable, Identifiable {
    static let storageKey = "appLanguage"

    case simplifiedChinese = "zh-Hans"
    case english = "en"

    var id: String { rawValue }

    var nativeName: String {
        switch self {
        case .simplifiedChinese: "简体中文"
        case .english: "English"
        }
    }

    var locale: Locale {
        Locale(identifier: rawValue)
    }

    static var current: AppLanguage {
        guard let rawValue = UserDefaults.standard.string(forKey: storageKey),
              let language = AppLanguage(rawValue: rawValue) else {
            return .simplifiedChinese
        }
        return language
    }

    func text(_ key: AppText) -> String {
        switch (self, key) {
        case (.simplifiedChinese, .quit): "退出"
        case (.english, .quit): "Quit"
        case (.simplifiedChinese, .window): "窗口"
        case (.english, .window): "Window"
        case (.simplifiedChinese, .closeWindow): "关闭窗口"
        case (.english, .closeWindow): "Close Window"
        case (.simplifiedChinese, .agentTab): "Agent"
        case (.english, .agentTab): "Agent"
        case (.simplifiedChinese, .keyboardTab): "键盘"
        case (.english, .keyboardTab): "Keyboard"
        case (.simplifiedChinese, .aboutTab): "关于"
        case (.english, .aboutTab): "About"
        case (.simplifiedChinese, .agentIntegrations): "Agent 接入"
        case (.english, .agentIntegrations): "Agent Integrations"
        case (.simplifiedChinese, .codexMicro): "Codex Micro Native Shim"
        case (.english, .codexMicro): "Codex Micro Native Shim"
        case (.simplifiedChinese, .codexMicroDescription):
            "启动会退出并重新打开 ChatGPT；停止后恢复普通启动。无需虚拟 HID 权限。"
        case (.english, .codexMicroDescription):
            "Starting quits and relaunches ChatGPT; stopping returns to a normal launch. No virtual HID entitlement is needed."
        case (.simplifiedChinese, .codexMicroStopped): "未启动"
        case (.english, .codexMicroStopped): "Stopped"
        case (.simplifiedChinese, .codexMicroLaunching): "正在启动…"
        case (.english, .codexMicroLaunching): "Launching…"
        case (.simplifiedChinese, .codexMicroWaiting): "等待 ChatGPT 打开合成设备"
        case (.english, .codexMicroWaiting): "Waiting for ChatGPT"
        case (.simplifiedChinese, .codexMicroConnected): "合成设备已连接"
        case (.english, .codexMicroConnected): "Synthetic device connected"
        case (.simplifiedChinese, .codexMicroIncompatible): "当前 ChatGPT 协议不兼容"
        case (.english, .codexMicroIncompatible): "Current ChatGPT protocol is incompatible"
        case (.simplifiedChinese, .codexMicroStart): "启动"
        case (.english, .codexMicroStart): "Start"
        case (.simplifiedChinese, .codexMicroStop): "停止"
        case (.english, .codexMicroStop): "Stop"
        case (.simplifiedChinese, .codexMicroReplay): "回放录制消息"
        case (.english, .codexMicroReplay): "Replay Recording"
        case (.simplifiedChinese, .codexMicroRecord): "录制消息"
        case (.english, .codexMicroRecord): "Record Messages"
        case (.simplifiedChinese, .codexMicroStopRecording): "停止录制"
        case (.english, .codexMicroStopRecording): "Stop Recording"
        case (.simplifiedChinese, .codexHookFallback): "Codex Hooks（回退）"
        case (.english, .codexHookFallback): "Codex Hooks (Fallback)"
        case (.simplifiedChinese, .codexApprovalRequired):
            "Codex Hooks 尚未获准运行。请在 Codex 的 /hooks 中确认，然后重新打开任务。"
        case (.english, .codexApprovalRequired):
            "Codex hooks need approval. Confirm them in Codex /hooks, then reopen the task."
        case (.simplifiedChinese, .unavailable): "未检测到"
        case (.english, .unavailable): "Not Found"
        case (.simplifiedChinese, .connect): "接入"
        case (.english, .connect): "Connect"
        case (.simplifiedChinese, .pending): "待确认"
        case (.english, .pending): "Pending"
        case (.simplifiedChinese, .remove): "移除"
        case (.english, .remove): "Remove"
        case (.simplifiedChinese, .connected): "已接入"
        case (.english, .connected): "Connected"
        case (.simplifiedChinese, .connectionStatus): "连接状态"
        case (.english, .connectionStatus): "Connection"
        case (.simplifiedChinese, .lightStatus): "灯光状态"
        case (.english, .lightStatus): "Light Status"
        case (.simplifiedChinese, .bluetoothConnected): "蓝牙已连接"
        case (.english, .bluetoothConnected): "Bluetooth Connected"
        case (.simplifiedChinese, .enhancedUSBConnected): "Enhanced USB 已连接"
        case (.english, .enhancedUSBConnected): "Enhanced USB Connected"
        case (.simplifiedChinese, .checkAgain): "重新检测"
        case (.english, .checkAgain): "Check Again"
        case (.simplifiedChinese, .allowAccess): "允许访问"
        case (.english, .allowAccess): "Allow Access"
        case (.simplifiedChinese, .nuphyKeyboard): "NuPhy 键盘"
        case (.english, .nuphyKeyboard): "NuPhy Keyboard"
        case (.simplifiedChinese, .checkingKeyboard): "正在检查键盘…"
        case (.english, .checkingKeyboard): "Checking keyboard…"
        case (.simplifiedChinese, .accessRequired): "需要键盘访问权限"
        case (.english, .accessRequired): "Keyboard access required"
        case (.simplifiedChinese, .keyboardNotFound): "未找到兼容的 NuPhy 键盘"
        case (.english, .keyboardNotFound): "No compatible NuPhy keyboard found"
        case (.simplifiedChinese, .keyboardEnhancement): "Air60 V2 键盘增强"
        case (.english, .keyboardEnhancement): "Air60 V2 Enhancement"
        case (.simplifiedChinese, .keyboardEnhancementDescription):
            "需要 enhanced 固件；支持 USB 与蓝牙。短按接管的数字键正常输入，长按 500ms 切换对应任务；未接管的数字键保持默认行为。"
        case (.english, .keyboardEnhancementDescription):
            "Requires enhanced firmware over USB or Bluetooth. Controlled number keys type normally on a short press and select their task after a 500 ms hold; other keys remain ordinary."
        case (.simplifiedChinese, .enhancementEnabled): "启用键盘增强"
        case (.english, .enhancementEnabled): "Enable keyboard enhancement"
        case (.simplifiedChinese, .sixSlotLights): "数字键状态灯"
        case (.english, .sixSlotLights): "Number-key status lights"
        case (.simplifiedChinese, .activeKeyCount): "接管数字键数量"
        case (.english, .activeKeyCount): "Controlled number keys"
        case (.simplifiedChinese, .enhancedStatusBar): "右侧增强状态条"
        case (.english, .enhancedStatusBar): "Enhanced status bar"
        case (.simplifiedChinese, .taskSwitching): "触发键 + 1–6 切换任务"
        case (.english, .taskSwitching): "Trigger + 1–6 task switching"
        case (.simplifiedChinese, .taskSwitchTrigger): "任务切换触发键"
        case (.english, .taskSwitchTrigger): "Task switching trigger"
        case (.simplifiedChinese, .recordTrigger): "按键录入"
        case (.english, .recordTrigger): "Record Key"
        case (.simplifiedChinese, .recordingTrigger): "请按下触发键…"
        case (.english, .recordingTrigger): "Press the trigger key…"
        case (.simplifiedChinese, .unsupportedTrigger): "这个按键无法作为 Air60 V2 触发键"
        case (.english, .unsupportedTrigger): "This key cannot be used as an Air60 V2 trigger"
        case (.simplifiedChinese, .enhancementBrightness): "接管数字键亮度"
        case (.english, .enhancementBrightness): "Controlled key brightness"
        case (.simplifiedChinese, .enhancedUnavailable): "未检测到 USB 或蓝牙 Air60 V2"
        case (.english, .enhancedUnavailable): "No USB or Bluetooth Air60 V2 found"
        case (.simplifiedChinese, .enhancedProbing): "正在验证固件协议…"
        case (.english, .enhancedProbing): "Checking firmware protocol…"
        case (.simplifiedChinese, .enhancedReady): "固件已连接，等待六槽状态"
        case (.english, .enhancedReady): "Firmware connected; waiting for slot state"
        case (.simplifiedChinese, .enhancedSyncing): "正在同步六槽状态…"
        case (.english, .enhancedSyncing): "Syncing six-slot state…"
        case (.simplifiedChinese, .enhancedActive): "增强模式已启用"
        case (.english, .enhancedActive): "Enhanced mode active"
        case (.simplifiedChinese, .enhancedIncompatible): "检测到普通或不兼容固件"
        case (.english, .enhancedIncompatible): "Ordinary or incompatible firmware detected"
        case (.simplifiedChinese, .triggerNone): "不设置"
        case (.english, .triggerNone): "None"
        case (.simplifiedChinese, .triggerRightCommand): "右 Command 位置（推荐）"
        case (.english, .triggerRightCommand): "Right Command position (Recommended)"
        case (.simplifiedChinese, .triggerLeftControl): "左 Control 位置"
        case (.english, .triggerLeftControl): "Left Control position"
        case (.simplifiedChinese, .triggerLeftOption): "左 Option 位置"
        case (.english, .triggerLeftOption): "Left Option position"
        case (.simplifiedChinese, .triggerLeftCommand): "左 Command 位置"
        case (.english, .triggerLeftCommand): "Left Command position"
        case (.simplifiedChinese, .triggerCapsLock): "Caps Lock 位置"
        case (.english, .triggerCapsLock): "Caps Lock position"
        case (.simplifiedChinese, .working): "工作中"
        case (.english, .working): "Working"
        case (.simplifiedChinese, .blueFlow): "蓝色流光"
        case (.english, .blueFlow): "Blue Flow"
        case (.simplifiedChinese, .waiting): "等待操作"
        case (.english, .waiting): "Waiting"
        case (.simplifiedChinese, .amberFlash): "琥珀闪烁"
        case (.english, .amberFlash): "Amber Flash"
        case (.simplifiedChinese, .taskComplete): "任务完成"
        case (.english, .taskComplete): "Complete"
        case (.simplifiedChinese, .greenBreath): "绿色呼吸"
        case (.english, .greenBreath): "Green Breath"
        case (.simplifiedChinese, .idle): "待机"
        case (.english, .idle): "Idle"
        case (.simplifiedChinese, .factoryEffect): "恢复原厂灯效"
        case (.english, .factoryEffect): "Factory Effect"
        case (.simplifiedChinese, .language): "语言"
        case (.english, .language): "Language"
        case (.simplifiedChinese, .launchAtLogin): "开机时自动启动"
        case (.english, .launchAtLogin): "Launch at Login"
        case (.simplifiedChinese, .launchAtLoginApproval): "需要在系统设置的登录项中允许 Nuphy Micro"
        case (.english, .launchAtLoginApproval): "Allow Nuphy Micro in System Settings > Login Items"
        case (.simplifiedChinese, .launchAtLoginFailed): "无法更改开机自启："
        case (.english, .launchAtLoginFailed): "Could not change launch at login:"
        case (.simplifiedChinese, .aboutDescription): "让 NuPhy 侧灯显示本机 Agent 状态"
        case (.english, .aboutDescription): "Show local Agent status on your NuPhy side lights"
        case (.simplifiedChinese, .diagnostics): "诊断"
        case (.english, .diagnostics): "Diagnostics"
        case (.simplifiedChinese, .diagnosticSupported): "固件诊断可用"
        case (.english, .diagnosticSupported): "Firmware diagnostics available"
        case (.simplifiedChinese, .diagnosticUnsupported): "当前固件不支持诊断帧"
        case (.english, .diagnosticUnsupported): "Diagnostic frames are not supported"
        case (.simplifiedChinese, .beginDiagnostic): "开始 60 秒诊断"
        case (.english, .beginDiagnostic): "Start 60-second capture"
        case (.simplifiedChinese, .captureSlot): "立即抓取槽位"
        case (.english, .captureSlot): "Capture slot now"
        case (.simplifiedChinese, .diagnosticDigest): "状态摘要"
        case (.english, .diagnosticDigest): "State digest"
        case (.simplifiedChinese, .diagnosticObservedMatches): "实物与渲染值一致"
        case (.english, .diagnosticObservedMatches): "Visible color matches proof"
        case (.simplifiedChinese, .diagnosticObservedFactory): "实物保持原厂灯效"
        case (.english, .diagnosticObservedFactory): "Visible output keeps factory effect"
        case (.simplifiedChinese, .diagnosticObservedPurple): "实物正在闪紫色"
        case (.english, .diagnosticObservedPurple): "Visible output flashes purple"
        case (.simplifiedChinese, .exportDiagnostics): "导出诊断包"
        case (.english, .exportDiagnostics): "Export diagnostics"
        case (.simplifiedChinese, .diagnosticPrivacy): "仅导出状态与诊断证据；不含任务内容、用户名、完整路径或普通按键。"
        case (.english, .diagnosticPrivacy): "Exports state and diagnostic evidence only; excludes task content, usernames, full paths, and ordinary keys."
        case (.simplifiedChinese, .diagnosticVerdict): "归因"
        case (.english, .diagnosticVerdict): "Verdict"
        }
    }

    func integrationSaved(providerName: String) -> String {
        switch self {
        case .simplifiedChinese: "更改已保存，请重新打开 \(providerName) 任务。"
        case .english: "Changes saved. Reopen your \(providerName) task."
        }
    }
}

private struct AppLanguageEnvironmentKey: EnvironmentKey {
    static let defaultValue = AppLanguage.simplifiedChinese
}

extension EnvironmentValues {
    var appLanguage: AppLanguage {
        get { self[AppLanguageEnvironmentKey.self] }
        set { self[AppLanguageEnvironmentKey.self] = newValue }
    }
}

extension Notification.Name {
    static let nuphyMicroLanguageDidChange = Notification.Name("NuphyMicroLanguageDidChange")
    static let nuphyMicroCodexLaunchStatusDidChange = Notification.Name(
        "NuphyMicroCodexLaunchStatusDidChange"
    )
    // Kept for source compatibility with copied clients; new code uses the
    // product-scoped notification above.
    static let nuphyBarLanguageDidChange = nuphyMicroLanguageDidChange
}
