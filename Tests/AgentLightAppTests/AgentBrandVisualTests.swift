@testable import AgentLightApp
import AgentLightCore
import AppKit
import SwiftUI
import Testing

@Test("every supported Agent has a visible brand mark")
@MainActor
func everySupportedAgentHasAVisibleBrandMark() throws {
    let providers: [AgentProvider] = [
        .codex,
        .claudeCode,
        .openCode,
        .grokBuild,
        .hermes,
        .openClaw,
        .antigravity,
    ]

    for provider in providers {
        let renderer = ImageRenderer(content: AgentBrandIcon(provider: provider, size: 96))
        renderer.scale = 1

        let image = try #require(renderer.nsImage)
        let bitmap = try #require(image.tiffRepresentation.flatMap(NSBitmapImageRep.init))
        let visiblePixels = (0..<bitmap.pixelsHigh).reduce(into: 0) { count, y in
            for x in 0..<bitmap.pixelsWide where (bitmap.colorAt(x: x, y: y)?.alphaComponent ?? 0) > 0.05 {
                count += 1
            }
        }

        #expect(visiblePixels > 80, "\(provider.rawValue) rendered an empty icon")
    }
}

@Test("new Agent integrations use bundled official brand assets")
func newAgentsUseOfficialBrandAssets() {
    #expect(AgentBrandAsset.forProvider(.grokBuild) == .init(name: "GrokBuild", extension: "svg"))
    #expect(AgentBrandAsset.forProvider(.hermes) == .init(name: "Hermes", extension: "png"))
    #expect(AgentBrandAsset.forProvider(.openClaw) == .init(name: "OpenClaw", extension: "png"))
    #expect(AgentBrandAsset.forProvider(.antigravity) == .init(name: "Antigravity", extension: "png"))
}
