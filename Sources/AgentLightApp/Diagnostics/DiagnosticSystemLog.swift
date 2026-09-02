import Foundation
import OSLog

enum DiagnosticSystemLog {
    private static let allowedMarkers = [
        "Agent wire", "Bluetooth", "Diagnostic", "HID", "Keyboard",
        "Mac woke", "NuPhy", "Sending", "Sent ", "Queueing",
    ]

    static func capture(lastSeconds: TimeInterval = 10 * 60) -> String {
        do {
            let store = try OSLogStore(scope: .currentProcessIdentifier)
            let uptime = ProcessInfo.processInfo.systemUptime
            let position = store.position(
                timeIntervalSinceLatestBoot: max(0, uptime - lastSeconds)
            )
            let predicate = NSPredicate(
                format: "subsystem == %@ AND category == %@",
                "com.qiaosu.NuphyMicro", "HID"
            )
            let lines = try store.getEntries(at: position, matching: predicate)
                .compactMap { entry -> String? in
                    guard let log = entry as? OSLogEntryLog,
                          allowedMarkers.contains(where: log.composedMessage.contains) else {
                        return nil
                    }
                    return "\(entry.date.ISO8601Format()) \(log.level) \(log.composedMessage)"
                }
            return sanitizeForExport(lines.joined(separator: "\n")) + "\n"
        } catch {
            return "OSLog unavailable; timeline.jsonl remains authoritative.\n"
        }
    }

    static func sanitizeForExport(_ text: String) -> String {
        var output = text
        let patterns = [
            #"(?:file://)?/(?:Users|Volumes|private|tmp)/[^\s\"']+"#,
            #"[A-Z0-9._%+-]+@[A-Z0-9.-]+\.[A-Z]{2,}"#,
        ]
        for pattern in patterns {
            output = output.replacingOccurrences(
                of: pattern,
                with: "<redacted>",
                options: [.regularExpression, .caseInsensitive]
            )
        }
        return output.split(separator: "\n", omittingEmptySubsequences: false)
            .map { String($0.prefix(1_024)) }
            .joined(separator: "\n")
    }
}
