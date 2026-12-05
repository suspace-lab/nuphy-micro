import AppKit
import AgentLightCore

/// Window focus only. Never sends text, approvals or commands to an Agent.
struct LocalTaskFocusController: AgentController {
    func canHandle(task: CanonicalAgentTask, command: AgentCommand) async -> Bool {
        (command == .select || command == .open) && task.authoritativeSource != .codexMicro
            && task.localDestination != nil
    }

    func execute(task: CanonicalAgentTask, command: AgentCommand) async throws {
        guard let destination = task.localDestination else { throw AgentCommandRouterError.unsupported }
        try await MainActor.run {
            guard let app = NSRunningApplication.runningApplications(withBundleIdentifier: destination.bundleID).first else {
                throw FocusError.applicationClosed
            }
            if app.isHidden { app.unhide() }
            if let script = Self.terminalScript(bundleID: destination.bundleID, tty: destination.tty, cwd: task.cwd) {
                var error: NSDictionary?
                let reply = NSAppleScript(source: script)?.executeAndReturnError(&error)
                if let error {
                    throw Self.scriptError(code: (error[NSAppleScript.errorNumber] as? NSNumber)?.intValue ?? -1)
                }
                guard reply?.booleanValue == true else { throw FocusError.terminalNotFound }
            }
            app.activate()
        }
    }

    static func scriptError(code: Int) -> FocusError {
        code == -1743 || code == -1744 ? .automationDenied : .scriptFailed(code)
    }

    static func terminalScript(bundleID: String, tty: String?, cwd: String? = nil) -> String? {
        func literal(_ value: String) -> String {
            "\"" + value.replacingOccurrences(of: "\\", with: "\\\\")
                .replacingOccurrences(of: "\"", with: "\\\"")
                .replacingOccurrences(of: "\r", with: "\\r")
                .replacingOccurrences(of: "\n", with: "\\n") + "\""
        }
        // An available TTY is authoritative. Never fall back to a different
        // tab when that terminal has gone away. Without TTY, require exactly
        // one matching directory title rather than choosing an arbitrary tab.
        let targetTTY = literal(tty ?? "")
        let directory = literal(cwd.map { URL(fileURLWithPath: $0).lastPathComponent } ?? "")
        switch bundleID {
        case "com.apple.Terminal", "io.appmakes.otty":
            let isOtty = bundleID == "io.appmakes.otty"
            let matchDirectory = isOtty
                ? "((working directory of t as text) is " + literal(cwd ?? "") + ")"
                : "((name of t as text) contains targetDirectory)"
            // Otty's selected-tab window property is read-only. Its tab's
            // selected property is the documented writeable focus operation.
            // Otty implements tab selection itself. Its Cocoa window wrappers
            // can reject writes to miniaturized/index with -10006, preventing
            // the actual tab selection. Use the documented tab operation.
            let focusTab = isOtty ? "set selected of matchedTab to true" : """
            set miniaturized of matchedWindow to false
            set selected tab of matchedWindow to matchedTab
            set index of matchedWindow to 1
            """
            return """
            tell application id "\(bundleID)"
                set targetTty to \(targetTTY)
                set targetDirectory to \(directory)
                set matchCount to 0
                set matchedWindow to missing value
                set matchedTab to missing value
                repeat with w in windows
                    try
                        repeat with t in tabs of w
                            try
                                set matchesTarget to false
                                if targetTty is not "" then
                                    set matchesTarget to (tty of t is targetTty)
                                else if targetDirectory is not "" then
                                    set matchesTarget to \(matchDirectory)
                                end if
                                if matchesTarget then
                                    set matchCount to matchCount + 1
                                    set matchedWindow to contents of w
                                    set matchedTab to contents of t
                                end if
                            end try
                        end repeat
                    end try
                end repeat
                if matchCount is not 1 then return false
                \(focusTab)
                activate
                return true
            end tell
            """
        case "com.googlecode.iterm2":
            guard tty != nil else { return nil }
            return """
            tell application id "com.googlecode.iterm2"
                repeat with w in windows
                    try
                        repeat with t in tabs of w
                            repeat with s in sessions of t
                                if tty of s is \(targetTTY) then
                                    set miniaturized of w to false
                                    select s
                                    select t
                                    select w
                                    activate
                                    return true
                                end if
                            end repeat
                        end repeat
                    end try
                end repeat
            end tell
            return false
            """
        default: return nil
        }
    }

    enum FocusError: LocalizedError, Equatable {
        case applicationClosed, terminalNotFound, automationDenied
        case scriptFailed(Int)

        var errorDescription: String? {
            switch self {
            case .applicationClosed:
                uiText("任务所在的应用已关闭。", "The task's application is no longer running.")
            case .terminalNotFound:
                uiText("未找到唯一匹配的终端标签页。请确认原标签页仍打开，并产生一次新 Hook 事件。", "No unique terminal tab matched. Check the original tab is open and trigger a new Hook event.")
            case .automationDenied:
                uiText("请在系统设置 → 隐私与安全性 → 自动化中，允许 NuphyMicro 控制终端，然后重试。", "Allow NuphyMicro to control your terminal in System Settings → Privacy & Security → Automation, then retry.")
            case .scriptFailed(let code):
                uiText("终端定位失败（错误码 \(code)）。", "Terminal focus failed (error \(code)).")
            }
        }
    }
}
