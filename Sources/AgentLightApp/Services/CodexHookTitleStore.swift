import Foundation

/// Resolves Codex display names independently of the source that owns task state.
/// Like CodeIsland's SessionTitleStore, joins session_index.jsonl by session ID.
struct CodexHookTitleStore {
    let indexURL: URL
    private var modificationDate: Date?
    private var fileSize: Int?
    private var cached: [String: String] = [:]

    init(environment: [String: String] = ProcessInfo.processInfo.environment,
         home: URL = FileManager.default.homeDirectoryForCurrentUser) {
        let root = environment["CODEX_HOME"].flatMap { $0.isEmpty ? nil : URL(fileURLWithPath: $0) }
            ?? home.appending(path: ".codex")
        indexURL = root.appending(path: "session_index.jsonl")
    }

    mutating func titles() -> [String: String] {
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: indexURL.path) else { return cached }
        let date = attributes[.modificationDate] as? Date
        let size = attributes[.size] as? Int
        guard date != modificationDate || size != fileSize else { return cached }
        guard let data = try? Data(contentsOf: indexURL), let contents = String(data: data, encoding: .utf8) else { return cached }
        cached = Self.parse(contents)
        modificationDate = date
        fileSize = size
        return cached
    }

    static func parse(_ contents: String) -> [String: String] {
        struct Entry: Decodable { let id: String; let thread_name: String?; let updated_at: String? }
        let decoder = JSONDecoder()
        let seconds = ISO8601DateFormatter()
        let fractions = ISO8601DateFormatter()
        fractions.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        var entries: [String: (Date, String)] = [:]
        for line in contents.split(whereSeparator: \.isNewline) {
            guard let entry = try? decoder.decode(Entry.self, from: Data(line.utf8)),
                  let title = entry.thread_name?.trimmingCharacters(in: .whitespacesAndNewlines), !title.isEmpty else { continue }
            let date = entry.updated_at.flatMap { fractions.date(from: $0) ?? seconds.date(from: $0) } ?? .distantPast
            if let previous = entries[entry.id], previous.0 > date { continue }
            entries[entry.id] = (date, title)
        }
        return entries.mapValues { $0.1 }
    }
}
