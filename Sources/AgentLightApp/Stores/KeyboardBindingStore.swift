import Foundation
import Observation

enum KeyboardBindingPurpose: String, Codable, CaseIterable, Identifiable, Sendable {
    case status
    case launchAgent

    var id: Self { self }
    var title: String { self == .status ? "Display status" : "Launch Agent" }
}

enum KeyboardBindingProvider: String, Codable, CaseIterable, Identifiable, Sendable {
    case none
    case codex
    case claudeCode

    var id: Self { self }
    var title: String {
        switch self {
        case .none: "Keyboard Default"
        case .codex: "Codex"
        case .claudeCode: "Claude Code"
        }
    }
}

struct KeyboardKeyBinding: Codable, Equatable, Sendable {
    var purpose: KeyboardBindingPurpose
    var provider: KeyboardBindingProvider

    init(purpose: KeyboardBindingPurpose, provider: KeyboardBindingProvider) {
        precondition(provider != .none, "None is represented by the absence of a binding")
        self.purpose = purpose
        self.provider = provider
    }
}

enum AgentKeysPreset: String, CaseIterable, Identifiable, Sendable {
    case recommended
    case codexOnly
    case claudeOnly
    case equalSplit
    case keyboardDefaults

    var id: Self { self }
    var title: String {
        switch self {
        case .recommended: "Recommended · Codex 6 / Claude 4"
        case .codexOnly: "Codex only"
        case .claudeOnly: "Claude Code only"
        case .equalSplit: "Split equally 5 / 5"
        case .keyboardDefaults: "Restore keyboard defaults"
        }
    }
}

@MainActor
@Observable
final class KeyboardBindingStore {
    static let defaultStorageKey = "keyboard.number-row-bindings.v2"
    static let legacyStorageKey = "keyboard.number-row-bindings.v1"
    static let supportedKeyNumbers = 1...10
    static let displayedKeyNumbers = 1...10

    private(set) var bindings: [Int: KeyboardKeyBinding]
    private(set) var takenOverKeys: Set<Int>
    private(set) var canUndo = false
    private(set) var recommendsTenKeyExpansion: Bool
    var activeAssignment: AgentKeyDropAssignment?

    private let defaults: UserDefaults
    private let storageKey: String
    private var undoSnapshot: ConfigurationSnapshot?

    init(
        defaults: UserDefaults = .standard,
        storageKey: String = KeyboardBindingStore.defaultStorageKey
    ) {
        self.defaults = defaults
        self.storageKey = storageKey
        let legacyKey = storageKey == Self.defaultStorageKey ? Self.legacyStorageKey : nil
        let loaded = Self.load(from: defaults, storageKey: storageKey, legacyStorageKey: legacyKey)
        bindings = loaded.bindings
        // A key without an Agent binding is ordinary keyboard input. Normalize
        // older v2 configurations that represented that as a separate
        // "taken over but unassigned" state.
        takenOverKeys = Set(loaded.bindings.keys)
        recommendsTenKeyExpansion = loaded.migratedFromLegacy && loaded.takenOverKeys != Set(Self.supportedKeyNumbers)
        activeAssignment = nil
        if loaded.migratedFromLegacy || loaded.takenOverKeys != takenOverKeys { persist() }
    }

    func binding(forKeyNumber keyNumber: Int) -> KeyboardKeyBinding? { bindings[keyNumber] }
    func isTakenOver(_ keyNumber: Int) -> Bool { takenOverKeys.contains(keyNumber) }

    func setBinding(_ binding: KeyboardKeyBinding, forKeyNumber keyNumber: Int) {
        guard Self.supportedKeyNumbers.contains(keyNumber), binding.provider != .none else {
            clearBinding(forKeyNumber: keyNumber)
            return
        }
        mutate {
            takenOverKeys.insert(keyNumber)
            bindings[keyNumber] = binding
        }
    }

    func setBinding(
        purpose: KeyboardBindingPurpose,
        provider: KeyboardBindingProvider,
        forKeyNumber keyNumber: Int
    ) {
        guard provider != .none else {
            clearBinding(forKeyNumber: keyNumber)
            return
        }
        setBinding(KeyboardKeyBinding(purpose: purpose, provider: provider), forKeyNumber: keyNumber)
    }

    /// Removing an Agent assignment restores ordinary keyboard behavior.
    func clearBinding(forKeyNumber keyNumber: Int) {
        guard Self.supportedKeyNumbers.contains(keyNumber),
              bindings[keyNumber] != nil || takenOverKeys.contains(keyNumber) else { return }
        mutate {
            bindings.removeValue(forKey: keyNumber)
            takenOverKeys.remove(keyNumber)
        }
    }

    func setTakenOver(_ takenOver: Bool, keyNumbers: some Sequence<Int>) {
        let keys = Set(keyNumbers.filter(Self.supportedKeyNumbers.contains))
        guard !keys.isEmpty else { return }
        mutate {
            if takenOver {
                takenOverKeys.formUnion(keys)
            } else {
                takenOverKeys.subtract(keys)
                for key in keys { bindings.removeValue(forKey: key) }
            }
        }
    }

    func assign(_ provider: KeyboardBindingProvider, to keyNumbers: some Sequence<Int>) {
        let keys = Set(keyNumbers.filter { takenOverKeys.contains($0) })
        guard !keys.isEmpty else { return }
        mutate {
            for key in keys {
                if provider == .none {
                    bindings.removeValue(forKey: key)
                    takenOverKeys.remove(key)
                } else {
                    bindings[key] = KeyboardKeyBinding(purpose: .status, provider: provider)
                }
            }
        }
    }

    /// Applies one drag-and-drop assignment as one persisted configuration
    /// change, including takeover/release of the physical key.
    func dropAssignment(_ assignment: AgentKeyDropAssignment, on keyNumber: Int) {
        guard Self.supportedKeyNumbers.contains(keyNumber) else { return }
        mutate {
            switch assignment {
            case .codex, .claudeCode:
                takenOverKeys.insert(keyNumber)
                let provider: KeyboardBindingProvider = assignment == .codex ? .codex : .claudeCode
                bindings[keyNumber] = KeyboardKeyBinding(purpose: .status, provider: provider)
            case .keyboardDefault:
                takenOverKeys.remove(keyNumber)
                bindings.removeValue(forKey: keyNumber)
            }
        }
    }

    func apply(_ preset: AgentKeysPreset) {
        mutate {
            switch preset {
            case .recommended: applySplit(codexCount: 6)
            case .codexOnly: applySingleProvider(.codex)
            case .claudeOnly: applySingleProvider(.claudeCode)
            case .equalSplit: applySplit(codexCount: 5)
            case .keyboardDefaults:
                takenOverKeys.removeAll()
                bindings.removeAll()
            }
        }
    }

    func reset() { apply(.keyboardDefaults) }

    func undo() {
        guard let undoSnapshot else { return }
        let current = snapshot
        bindings = undoSnapshot.bindings
        takenOverKeys = undoSnapshot.takenOverKeys
        self.undoSnapshot = current
        canUndo = true
        persist()
    }

    private var snapshot: ConfigurationSnapshot {
        ConfigurationSnapshot(bindings: bindings, takenOverKeys: takenOverKeys)
    }

    private func mutate(_ change: () -> Void) {
        let previous = snapshot
        change()
        // There is intentionally no unassigned takeover state: ownership and
        // an Agent binding always exist together.
        takenOverKeys = Set(bindings.keys)
        guard snapshot != previous else { return }
        undoSnapshot = previous
        canUndo = true
        if takenOverKeys == Set(Self.supportedKeyNumbers) { recommendsTenKeyExpansion = false }
        persist()
    }

    private func applySplit(codexCount: Int) {
        takenOverKeys = Set(Self.supportedKeyNumbers)
        bindings = Dictionary(uniqueKeysWithValues: Self.supportedKeyNumbers.map { key in
            let provider: KeyboardBindingProvider = key <= codexCount ? .codex : .claudeCode
            return (key, KeyboardKeyBinding(purpose: .status, provider: provider))
        })
    }

    private func applySingleProvider(_ provider: KeyboardBindingProvider) {
        takenOverKeys = Set(Self.supportedKeyNumbers)
        bindings = Dictionary(uniqueKeysWithValues: Self.supportedKeyNumbers.map {
            ($0, KeyboardKeyBinding(purpose: .status, provider: provider))
        })
    }

    private func persist() {
        let payload = StoredConfiguration(
            schemaVersion: StoredConfiguration.currentSchemaVersion,
            takenOverKeys: takenOverKeys.sorted(),
            bindings: bindings.map { StoredBinding(keyNumber: $0.key, binding: $0.value) }
                .sorted { $0.keyNumber < $1.keyNumber }
        )
        guard let data = try? JSONEncoder().encode(payload) else { return }
        defaults.set(data, forKey: storageKey)
    }

    private static func load(
        from defaults: UserDefaults,
        storageKey: String,
        legacyStorageKey: String?
    ) -> ConfigurationSnapshot {
        let currentData = defaults.data(forKey: storageKey)
        let legacyData = legacyStorageKey.flatMap { defaults.data(forKey: $0) }
        guard let data = currentData ?? legacyData else {
            let initialBindings = Dictionary(uniqueKeysWithValues: supportedKeyNumbers.map { key in
                (key, KeyboardKeyBinding(purpose: .status, provider: key <= 6 ? .codex : .claudeCode))
            })
            return ConfigurationSnapshot(bindings: initialBindings, takenOverKeys: Set(supportedKeyNumbers))
        }

        if let payload = try? JSONDecoder().decode(StoredConfiguration.self, from: data) {
            let validKeys = Set(payload.takenOverKeys.filter(supportedKeyNumbers.contains))
            let validBindings = payload.bindings.reduce(into: [Int: KeyboardKeyBinding]()) {
                guard validKeys.contains($1.keyNumber), $1.binding.provider != .none else { return }
                $0[$1.keyNumber] = $1.binding
            }
            return ConfigurationSnapshot(bindings: validBindings, takenOverKeys: validKeys)
        }

        // v1 stored bindings only. Preserve that exact takeover range and do
        // not silently claim the remaining number-row keys during migration.
        if let legacy = try? JSONDecoder().decode([StoredBinding].self, from: data) {
            let valid = legacy.filter {
                supportedKeyNumbers.contains($0.keyNumber) && $0.binding.provider != .none
            }
            let bindings = Dictionary(valid.map { ($0.keyNumber, $0.binding) }, uniquingKeysWith: { _, rhs in rhs })
            return ConfigurationSnapshot(
                bindings: bindings,
                takenOverKeys: Set(bindings.keys),
                migratedFromLegacy: currentData == nil && legacyData != nil
            )
        }
        return ConfigurationSnapshot(bindings: [:], takenOverKeys: [])
    }
}

enum AgentKeyDropAssignment: String, CaseIterable, Identifiable, Sendable {
    case codex
    case claudeCode
    case keyboardDefault

    var id: Self { self }

    var title: String {
        switch self {
        case .codex: "Codex"
        case .claudeCode: "Claude Code"
        case .keyboardDefault: "Keyboard Default"
        }
    }
}

extension AgentKeysPreset {
    var shortTitle: String {
        switch self {
        case .recommended: "Recommended 6/4"
        case .codexOnly: "Codex only"
        case .claudeOnly: "Claude only"
        case .equalSplit: "Equal 5/5"
        case .keyboardDefaults: "Defaults"
        }
    }
}

private struct ConfigurationSnapshot: Equatable {
    var bindings: [Int: KeyboardKeyBinding]
    var takenOverKeys: Set<Int>
    var migratedFromLegacy = false
}

private struct StoredConfiguration: Codable {
    static let currentSchemaVersion = 2
    let schemaVersion: Int
    let takenOverKeys: [Int]
    let bindings: [StoredBinding]
}

private struct StoredBinding: Codable {
    let keyNumber: Int
    let binding: KeyboardKeyBinding
}
