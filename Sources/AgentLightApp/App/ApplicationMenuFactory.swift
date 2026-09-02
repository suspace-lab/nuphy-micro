import AppKit

@MainActor
enum ApplicationMenuFactory {
    static func makeMainMenu(
        language: AppLanguage = .simplifiedChinese,
        actionTarget: AnyObject? = nil,
        isCodexLaunched: Bool = false
    ) -> NSMenu {
        let mainMenu = NSMenu()

        let appItem = NSMenuItem(title: "Nuphy Micro", action: nil, keyEquivalent: "")
        let appMenu = NSMenu(title: "Nuphy Micro")
        appMenu.autoenablesItems = false
        let launchCodex = NSMenuItem(
            title: isCodexLaunched
                ? (language == .simplifiedChinese ? "Codex 已启动" : "Codex Launched")
                : (language == .simplifiedChinese ? "启动 Codex" : "Launch Codex"),
            action: #selector(AppDelegate.launchCodex(_:)),
            keyEquivalent: ""
        )
        launchCodex.target = actionTarget
        launchCodex.isEnabled = !isCodexLaunched
        appMenu.addItem(launchCodex)
        appMenu.addItem(.separator())
        let quit = NSMenuItem(
            title: language.text(.quit),
            action: #selector(NSApplication.terminate(_:)),
            keyEquivalent: "q"
        )
        quit.keyEquivalentModifierMask = .command
        appMenu.addItem(quit)
        appItem.submenu = appMenu
        mainMenu.addItem(appItem)

        let windowItem = NSMenuItem(title: language.text(.window), action: nil, keyEquivalent: "")
        let windowMenu = NSMenu(title: language.text(.window))
        let showMainWindow = NSMenuItem(
            title: language == .simplifiedChinese ? "显示主窗口" : "Show Main Window",
            action: #selector(AppDelegate.showMainWindow(_:)),
            keyEquivalent: "0"
        )
        showMainWindow.keyEquivalentModifierMask = .command
        showMainWindow.target = actionTarget
        windowMenu.addItem(showMainWindow)

        let close = NSMenuItem(
            title: language.text(.closeWindow),
            action: #selector(NSWindow.performClose(_:)),
            keyEquivalent: "w"
        )
        close.keyEquivalentModifierMask = .command
        windowMenu.addItem(close)
        windowItem.submenu = windowMenu
        mainMenu.addItem(windowItem)

        return mainMenu
    }
}
