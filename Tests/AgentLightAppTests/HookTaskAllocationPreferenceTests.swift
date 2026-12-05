import Foundation
import Testing
import AgentLightCore
@testable import AgentLightApp

@Test("Hook allocation preference persists and rejects unknown stored values")
func hookAllocationPreferenceRoundTrip() throws {
    let name = "HookTaskAllocationPreferenceTests.\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: name))
    defer { defaults.removePersistentDomain(forName: name) }
    #expect(HookTaskAllocationPreference.load(defaults: defaults) == .priority)
    HookTaskAllocationPreference.save(.recent, defaults: defaults)
    #expect(HookTaskAllocationPreference.load(defaults: defaults) == .recent)
    defaults.set("invalid", forKey: HookTaskAllocationPreference.key)
    #expect(HookTaskAllocationPreference.load(defaults: defaults) == .priority)
}

@Test("Custom task bindings validate and persist without task content")
func customTaskBindingPersistence() throws {
    let name = "CustomTaskBindingPreferenceTests.\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: name))
    defer { defaults.removePersistentDomain(forName: name) }
    #expect(CustomTaskBindingPreference.load(defaults: defaults).isEmpty)
    CustomTaskBindingPreference.save([0: "bad", 1: "a", 2: "a", 3: " ", 10: "b", 11: "bad"], defaults: defaults)
    #expect(CustomTaskBindingPreference.load(defaults: defaults) == [1: "a", 10: "b"])
    defaults.set(Data("broken".utf8), forKey: CustomTaskBindingPreference.key)
    #expect(CustomTaskBindingPreference.load(defaults: defaults).isEmpty)
    HookTaskAllocationPreference.save(.custom, defaults: defaults)
    #expect(HookTaskAllocationPreference.load(defaults: defaults) == .custom)
}
