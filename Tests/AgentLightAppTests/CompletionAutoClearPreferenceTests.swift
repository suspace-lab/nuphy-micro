import Foundation
import Testing
@testable import AgentLightApp

@Test("Completion duration defaults, persists zero and clamps invalid values")
func completionDurationPreference() throws {
    let suite = "nuphy-completion-\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    #expect(CompletionAutoClearPreference.load(defaults: defaults) == 30)
    CompletionAutoClearPreference.save(0, defaults: defaults)
    #expect(CompletionAutoClearPreference.load(defaults: defaults) == 0)
    defaults.set(10000, forKey: CompletionAutoClearPreference.key)
    #expect(CompletionAutoClearPreference.load(defaults: defaults) == 3600)
    defaults.set(-10, forKey: CompletionAutoClearPreference.key)
    #expect(CompletionAutoClearPreference.load(defaults: defaults) == 0)
}
