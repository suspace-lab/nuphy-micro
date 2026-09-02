import Foundation
import Testing
@testable import AgentLightApp

@MainActor
@Test("keyboard bindings persist supported number keys")
func keyboardBindingsPersistSupportedKeys() throws {
    let suiteName = "KeyboardBindingStoreTests.\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suiteName))
    defer { defaults.removePersistentDomain(forName: suiteName) }

    let store = KeyboardBindingStore(defaults: defaults, storageKey: "bindings")
    store.setBinding(purpose: .status, provider: .codex, forKeyNumber: 1)
    store.setBinding(purpose: .launchAgent, provider: .claudeCode, forKeyNumber: 6)

    let restored = KeyboardBindingStore(defaults: defaults, storageKey: "bindings")
    #expect(restored.binding(forKeyNumber: 1) == KeyboardKeyBinding(purpose: .status, provider: .codex))
    #expect(restored.binding(forKeyNumber: 6) == KeyboardKeyBinding(purpose: .launchAgent, provider: .claudeCode))
}

@MainActor
@Test("all ten number keys are supported and keys outside the row are rejected")
func keyboardBindingsSupportTheFullNumberRow() throws {
    let suiteName = "KeyboardBindingStoreTests.\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suiteName))
    defer { defaults.removePersistentDomain(forName: suiteName) }

    let store = KeyboardBindingStore(defaults: defaults, storageKey: "bindings")
    store.setBinding(purpose: .status, provider: .codex, forKeyNumber: 7)
    store.setBinding(purpose: .status, provider: .claudeCode, forKeyNumber: 10)
    store.setBinding(purpose: .status, provider: .codex, forKeyNumber: 11)

    #expect(store.binding(forKeyNumber: 7)?.provider == .codex)
    #expect(store.binding(forKeyNumber: 10)?.provider == .claudeCode)
    #expect(store.binding(forKeyNumber: 11) == nil)
}

@MainActor
@Test("choosing no provider clears an existing binding")
func keyboardBindingNoneClearsBinding() throws {
    let suiteName = "KeyboardBindingStoreTests.\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suiteName))
    defer { defaults.removePersistentDomain(forName: suiteName) }

    let store = KeyboardBindingStore(defaults: defaults, storageKey: "bindings")
    store.setBinding(purpose: .status, provider: .codex, forKeyNumber: 3)
    store.setBinding(purpose: .launchAgent, provider: .none, forKeyNumber: 3)

    #expect(store.binding(forKeyNumber: 3) == nil)
    #expect(!store.isTakenOver(3))
}

@MainActor
@Test("new installs use the recommended ten-key six plus four layout")
func keyboardBindingsRecommendedDefaults() throws {
    let suiteName = "KeyboardBindingStoreTests.\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suiteName))
    defer { defaults.removePersistentDomain(forName: suiteName) }

    let store = KeyboardBindingStore(defaults: defaults, storageKey: "bindings")
    #expect(store.takenOverKeys == Set(1...10))
    #expect((1...6).allSatisfy { store.binding(forKeyNumber: $0)?.provider == .codex })
    #expect((7...10).allSatisfy { store.binding(forKeyNumber: $0)?.provider == .claudeCode })
}

@MainActor
@Test("batch takeover and assignment are reverted by one undo")
func keyboardBindingsBatchUndo() throws {
    let suiteName = "KeyboardBindingStoreTests.\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suiteName))
    defer { defaults.removePersistentDomain(forName: suiteName) }

    let store = KeyboardBindingStore(defaults: defaults, storageKey: "bindings")
    store.setTakenOver(false, keyNumbers: 7...10)
    #expect(store.takenOverKeys == Set(1...6))
    store.undo()
    #expect(store.takenOverKeys == Set(1...10))
    #expect(store.binding(forKeyNumber: 10)?.provider == .claudeCode)
}

@MainActor
@Test("v1 configuration keeps its takeover range and offers recommended expansion")
func keyboardBindingsMigrateLegacyRange() throws {
    let suiteName = "KeyboardBindingStoreTests.\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suiteName))
    defer { defaults.removePersistentDomain(forName: suiteName) }
    let legacy = """
    [{"keyNumber":1,"binding":{"purpose":"status","provider":"codex"}},
     {"keyNumber":6,"binding":{"purpose":"status","provider":"claudeCode"}}]
    """.data(using: .utf8)!
    defaults.set(legacy, forKey: KeyboardBindingStore.legacyStorageKey)

    let store = KeyboardBindingStore(defaults: defaults)
    #expect(store.takenOverKeys == Set([1, 6]))
    #expect(store.recommendsTenKeyExpansion)
    #expect(defaults.data(forKey: KeyboardBindingStore.defaultStorageKey) != nil)
}

@MainActor
@Test("dropping an assignment updates takeover and provider atomically")
func keyboardBindingsAcceptDropAssignments() throws {
    let suiteName = "KeyboardBindingStoreTests.\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suiteName))
    defer { defaults.removePersistentDomain(forName: suiteName) }
    let store = KeyboardBindingStore(defaults: defaults, storageKey: "bindings")

    store.dropAssignment(.keyboardDefault, on: 3)
    #expect(!store.isTakenOver(3))
    #expect(store.binding(forKeyNumber: 3) == nil)

    store.dropAssignment(.claudeCode, on: 3)
    #expect(store.isTakenOver(3))
    #expect(store.binding(forKeyNumber: 3)?.provider == .claudeCode)
    #expect(store.activeAssignment == nil)

    store.dropAssignment(.keyboardDefault, on: 3)
    #expect(!store.isTakenOver(3))
    #expect(store.binding(forKeyNumber: 3) == nil)
}

@MainActor
@Test("legacy unassigned takeover keys migrate to keyboard defaults")
func keyboardBindingsMigrateUnassignedToDefaults() throws {
    let suiteName = "KeyboardBindingStoreTests.\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suiteName))
    defer { defaults.removePersistentDomain(forName: suiteName) }
    let payload = """
    {"schemaVersion":2,"takenOverKeys":[1,2],"bindings":[
      {"keyNumber":1,"binding":{"purpose":"status","provider":"codex"}}
    ]}
    """.data(using: .utf8)!
    defaults.set(payload, forKey: "bindings")

    let store = KeyboardBindingStore(defaults: defaults, storageKey: "bindings")
    #expect(store.takenOverKeys == Set([1]))
    #expect(store.binding(forKeyNumber: 2) == nil)

    let restored = KeyboardBindingStore(defaults: defaults, storageKey: "bindings")
    #expect(restored.takenOverKeys == Set([1]))
}
