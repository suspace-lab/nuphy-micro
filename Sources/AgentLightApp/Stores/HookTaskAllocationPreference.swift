import AgentLightCore
import Foundation

enum HookTaskAllocationPreference {
    static let key = "hookTaskAllocationStrategy"

    static func load(defaults: UserDefaults = .standard) -> HookTaskAllocationStrategy {
        defaults.string(forKey: key).flatMap(HookTaskAllocationStrategy.init(rawValue:)) ?? .default
    }

    static func save(_ strategy: HookTaskAllocationStrategy, defaults: UserDefaults = .standard) {
        defaults.set(strategy.rawValue, forKey: key)
    }
}

/// User-facing key numbers (1...10); no task content is stored.
enum CustomTaskBindingPreference {
    static let key = "hookCustomTaskBindings.v1"

    static func validated(_ bindings: [Int: String]) -> [Int: String] {
        var seen = Set<String>()
        return bindings.keys.sorted().reduce(into: [:]) { result, key in
            guard (1...10).contains(key), let id = bindings[key],
                  !id.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  seen.insert(id).inserted else { return }
            result[key] = id
        }
    }

    static func load(defaults: UserDefaults = .standard) -> [Int: String] {
        guard let data = defaults.data(forKey: key),
              let bindings = try? JSONDecoder().decode([Int: String].self, from: data) else { return [:] }
        return validated(bindings)
    }

    static func save(_ bindings: [Int: String], defaults: UserDefaults = .standard) {
        guard let data = try? JSONEncoder().encode(validated(bindings)) else { return }
        defaults.set(data, forKey: key)
    }
}
