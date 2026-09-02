import AppKit
import SwiftUI

@MainActor
final class StatusItemController: NSObject {
    private let statusItem: NSStatusItem
    private let contextMenu = NSMenu()
    private let mainWindowController: MainWindowController
    private let launchCodex: () -> Void
    private let isCodexLaunched: () -> Bool

    init(
        mainRootView: @escaping () -> AnyView,
        launchCodex: @escaping () -> Void,
        isCodexLaunched: @escaping () -> Bool
    ) {
        mainWindowController = MainWindowController(rootView: mainRootView)
        self.launchCodex = launchCodex
        self.isCodexLaunched = isCodexLaunched
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        super.init()

        contextMenu.autoenablesItems = false
        configureStatusButton()
        configureContextMenu()
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(menuStateDidChange(_:)),
            name: .nuphyBarLanguageDidChange,
            object: nil
        )
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(menuStateDidChange(_:)),
            name: .nuphyMicroCodexLaunchStatusDidChange,
            object: nil
        )
    }

    private func configureStatusButton() {
        guard let button = statusItem.button else { return }
        button.image = menuBarIcon
        button.imagePosition = .imageOnly
        button.toolTip = "Nuphy Micro"
    }

    private func configureContextMenu() {
        let language = AppLanguage.current
        contextMenu.removeAllItems()
        let openMainWindow = NSMenuItem(
            title: language == .simplifiedChinese ? "打开 Nuphy Micro" : "Open Nuphy Micro",
            action: #selector(handleMainWindowMenuItem(_:)),
            keyEquivalent: ""
        )
        openMainWindow.target = self
        contextMenu.addItem(openMainWindow)

        let codexLaunched = isCodexLaunched()
        let launchCodex = NSMenuItem(
            title: codexLaunched
                ? (language == .simplifiedChinese ? "Codex 已启动" : "Codex Launched")
                : (language == .simplifiedChinese ? "启动 Codex" : "Launch Codex"),
            action: #selector(handleLaunchCodexMenuItem(_:)),
            keyEquivalent: ""
        )
        launchCodex.target = self
        launchCodex.isEnabled = !codexLaunched
        contextMenu.addItem(launchCodex)
        contextMenu.addItem(.separator())

        let quit = NSMenuItem(
            title: language.text(.quit),
            action: #selector(quitApplication),
            keyEquivalent: ""
        )
        quit.target = self
        contextMenu.addItem(quit)
        statusItem.menu = contextMenu
    }

    @objc private func menuStateDidChange(_ notification: Notification) {
        configureContextMenu()
    }

    @objc private func handleMainWindowMenuItem(_ sender: NSMenuItem) {
        showMainWindow()
    }

    @objc private func handleLaunchCodexMenuItem(_ sender: NSMenuItem) {
        launchCodex()
    }

    func showMainWindow() {
        mainWindowController.present()
    }

    @objc private func quitApplication() {
        NSApp.terminate(nil)
    }

    private var menuBarIcon: NSImage {
        guard let url = Bundle.main.url(
            forResource: "NuphyMicroMenuBarIcon",
            withExtension: "png"
        ), let image = NSImage(contentsOf: url) else {
            return NSImage(systemSymbolName: "keyboard", accessibilityDescription: "Nuphy Micro")!
        }
        image.isTemplate = true
        image.size = NSSize(width: 18, height: 18)
        return image
    }
}
