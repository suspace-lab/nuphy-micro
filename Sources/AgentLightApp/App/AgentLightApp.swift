import AppKit
import AgentLightCore
import SwiftUI

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    let model = AppModel()
    private var statusItemController: StatusItemController?
    private var didPresentInputMonitoringAlert = false

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)
        installNativeMonitoringHooksIfBundled()
        refreshApplicationMenu()
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(applicationMenuStateDidChange(_:)),
            name: .nuphyMicroLanguageDidChange,
            object: nil
        )
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(applicationMenuStateDidChange(_:)),
            name: .nuphyMicroCodexLaunchStatusDidChange,
            object: nil
        )
        statusItemController = StatusItemController(
            mainRootView: { [model] in
                AnyView(KeyboardHomeView(model: model))
            },
            launchCodex: { [model] in
                model.launchCodex()
            },
            isCodexLaunched: { [model] in
                model.codexMicroStatus.isRunning
            }
        )
        // Present on the next run-loop turn, after the accessory application
        // has finished installing its menu and status item. This makes a cold
        // launch reliably bring the main window to the front.
        DispatchQueue.main.async { [weak self] in
            self?.statusItemController?.showMainWindow()
        }
        model.checkHIDAccessOnLaunch()
    }

    private func installNativeMonitoringHooksIfBundled() {
        let helperURL = Bundle.main.bundleURL
            .appending(path: "Contents/Helpers/nuphy-hook-bridge")
        guard FileManager.default.isExecutableFile(atPath: helperURL.path) else { return }
        let installer = IntegrationInstaller(helperPath: helperURL.path)
        let claudeRoot = FileManager.default.homeDirectoryForCurrentUser.appending(path: ".claude")
        for provider in AgentProvider.allCases {
            let storedPreference = NativeHookPreference.storedValue(for: provider)
            let shouldInstall = storedPreference ?? (
                provider == .codex
                    || (provider == .claudeCode
                        && FileManager.default.fileExists(atPath: claudeRoot.path))
            )
            guard shouldInstall, !installer.isInstalled(provider) else { continue }
            do {
                try installer.install(provider)
            } catch {
                NSLog(
                    "NuphyMicro native %@ hook install unavailable: %@",
                    provider.rawValue,
                    error.localizedDescription
                )
            }
        }
    }

    func applicationDidBecomeActive(_ notification: Notification) {
        model.refreshHIDAccessAfterActivation()
        presentInputMonitoringAlertIfNeeded()
    }

    func applicationWillTerminate(_ notification: Notification) {
        model.shutdown()
    }

    func applicationShouldHandleReopen(
        _ sender: NSApplication,
        hasVisibleWindows flag: Bool
    ) -> Bool {
        statusItemController?.showMainWindow()
        return true
    }

    @objc func showMainWindow(_ sender: Any?) {
        statusItemController?.showMainWindow()
    }

    @objc func launchCodex(_ sender: Any?) {
        model.launchCodex()
    }

    @objc private func applicationMenuStateDidChange(_ notification: Notification) {
        refreshApplicationMenu()
    }

    private func refreshApplicationMenu() {
        let language = AppLanguage.current
        let mainMenu = ApplicationMenuFactory.makeMainMenu(
            language: language,
            actionTarget: self,
            isCodexLaunched: model.codexMicroStatus.isRunning
        )
        NSApp.mainMenu = mainMenu
        NSApp.windowsMenu = mainMenu.item(withTitle: language.text(.window))?.submenu
    }

    private func presentInputMonitoringAlertIfNeeded() {
        guard model.hidAccessState == .denied,
              !didPresentInputMonitoringAlert else { return }
        didPresentInputMonitoringAlert = true

        let alert = NSAlert()
        alert.alertStyle = .informational
        alert.messageText = "Nuphy Micro 需要输入监控权限"
        alert.informativeText = "该权限用于识别兼容键盘并接收保留的任务选择按键。Nuphy Micro 不会记录或保存普通按键。首次拒绝后，macOS 只能在系统设置中重新授权。"
        alert.addButton(withTitle: "打开系统设置")
        alert.addButton(withTitle: "稍后")

        NSApp.activate(ignoringOtherApps: true)
        if alert.runModal() == .alertFirstButtonReturn {
            model.openInputMonitoringSettings()
        }
    }
}

@main
@MainActor
enum NuphyMicroApp {
    private static let appDelegate = AppDelegate()

    static func main() {
        let application = NSApplication.shared
        application.delegate = appDelegate
        application.run()
    }
}
