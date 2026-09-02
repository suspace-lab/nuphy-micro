import AppKit
import AgentLightCore
import Foundation

enum CodexMicroShimLauncherError: Error, LocalizedError {
    case chatGPTNotFound
    case executableNotFound
    case preloadNotFound
    case chatGPTDidNotQuit

    var errorDescription: String? {
        switch self {
        case .chatGPTNotFound: "未找到 ChatGPT.app"
        case .executableNotFound: "无法确定 ChatGPT 可执行文件"
        case .preloadNotFound: "Nuphy Micro 未包含 Codex Micro shim 资源"
        case .chatGPTDidNotQuit: "ChatGPT 未能在启动 Native Shim 前退出"
        }
    }
}

@MainActor
final class CodexMicroShimLauncher {
    private(set) var process: Process?

    func launch(socketPath: String) async throws {
        let appURL = try chatGPTApplicationURL()
        let executableURL = try chatGPTExecutableURL(appURL: appURL)
        let preloadURL = try preloadURL()

        let running = NSRunningApplication.runningApplications(
            withBundleIdentifier: "com.openai.codex"
        )
        for application in running { application.terminate() }
        let deadline = Date().addingTimeInterval(8)
        while running.contains(where: { !$0.isTerminated }), Date() < deadline {
            try await Task.sleep(for: .milliseconds(100))
        }
        guard running.allSatisfy(\.isTerminated) else {
            throw CodexMicroShimLauncherError.chatGPTDidNotQuit
        }

        let logDirectory = NuphyMicroPaths.applicationSupportDirectory
        try FileManager.default.createDirectory(at: logDirectory, withIntermediateDirectories: true)
        let logURL = NuphyMicroPaths.shimLogURL

        let process = Process()
        process.executableURL = executableURL
        var environment = ProcessInfo.processInfo.environment
        environment["NUPHYMICRO_CODEX_MICRO_SOCKET"] = socketPath
        environment["NUPHYMICRO_CODEX_MICRO_SHIM_LOG"] = logURL.path
        let previousNodeOptions = environment["NODE_OPTIONS"] ?? ""
        environment["NUPHYMICRO_PREVIOUS_NODE_OPTIONS"] = previousNodeOptions
        environment["NODE_OPTIONS"] = [
            "--require=\"\(preloadURL.path)\"",
            previousNodeOptions,
        ].filter { !$0.isEmpty }.joined(separator: " ")
        process.environment = environment
        try process.run()
        self.process = process

        try await Task.sleep(for: .milliseconds(750))
        NSRunningApplication(processIdentifier: process.processIdentifier)?
            .activate()
    }

    func stop(reopenNormally: Bool) async {
        if let process, process.isRunning {
            process.terminate()
            let deadline = Date().addingTimeInterval(5)
            while process.isRunning, Date() < deadline {
                try? await Task.sleep(for: .milliseconds(100))
            }
        }
        process = nil
        guard reopenNormally, let appURL = try? chatGPTApplicationURL() else { return }
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = true
        _ = try? await NSWorkspace.shared.openApplication(
            at: appURL,
            configuration: configuration
        )
    }

    func terminateImmediately() {
        if let process, process.isRunning { process.terminate() }
        process = nil
    }

    private func chatGPTApplicationURL() throws -> URL {
        if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.openai.codex") {
            return url
        }
        let fallback = URL(fileURLWithPath: "/Applications/ChatGPT.app")
        guard FileManager.default.fileExists(atPath: fallback.path) else {
            throw CodexMicroShimLauncherError.chatGPTNotFound
        }
        return fallback
    }

    private func chatGPTExecutableURL(appURL: URL) throws -> URL {
        guard let bundle = Bundle(url: appURL),
              let executableName = bundle.object(forInfoDictionaryKey: "CFBundleExecutable") as? String
        else { throw CodexMicroShimLauncherError.executableNotFound }
        let url = appURL.appending(path: "Contents/MacOS/\(executableName)")
        guard FileManager.default.isExecutableFile(atPath: url.path) else {
            throw CodexMicroShimLauncherError.executableNotFound
        }
        return url
    }

    private func preloadURL() throws -> URL {
        let bundled = Bundle.main.resourceURL?
            .appending(path: "CodexMicroShim/preload.cjs")
        if let bundled, FileManager.default.fileExists(atPath: bundled.path) {
            return bundled
        }
        let sourceFallback = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appending(path: "Resources/CodexMicroShim/preload.cjs")
        guard FileManager.default.fileExists(atPath: sourceFallback.path) else {
            throw CodexMicroShimLauncherError.preloadNotFound
        }
        return sourceFallback
    }
}
