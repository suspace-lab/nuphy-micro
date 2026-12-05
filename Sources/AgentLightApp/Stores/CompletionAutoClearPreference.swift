import Foundation

enum CompletionAutoClearPreference {
    static let key = "completionAutoClearSeconds"
    static let defaultSeconds = 30
    static let range = 0...3600

    static func clamp(_ seconds: Int) -> Int { min(range.upperBound, max(range.lowerBound, seconds)) }
    static func load(defaults: UserDefaults = .standard) -> Int {
        guard let value = defaults.object(forKey: key) as? NSNumber,
              value.doubleValue.isFinite else { return defaultSeconds }
        return Int(min(Double(range.upperBound), max(0, value.doubleValue)))
    }
    static func save(_ seconds: Int, defaults: UserDefaults = .standard) {
        defaults.set(clamp(seconds), forKey: key)
    }
}
