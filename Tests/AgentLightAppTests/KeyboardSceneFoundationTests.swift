@testable import AgentLightApp
import AgentLightCore
import CoreGraphics
import Testing

@Test("reference geometry distinguishes 67 SVG rectangles from 64 keys")
func referenceGeometryHasExpectedCounts() {
    let layout = KeyboardLayout.reference

    #expect(KeyboardLayout.svgReferenceRectCount == 67)
    #expect(layout.keys.count == KeyboardLayout.expectedKeyCount)
    #expect(Set(layout.keys.map(\.id)).count == layout.keys.count)
}

@Test("Air60 rows preserve the source top-view key ordering")
func referenceRowsHaveExpectedCounts() {
    let layout = KeyboardLayout.reference
    let counts = KeyboardKey.Row.allCases.map { row in
        layout.keys.filter { $0.row == row }.count
    }

    #expect(counts == [14, 14, 13, 14, 9])
    #expect(layout.keys.map(\.row).isStrictlyIncreasingBySourceOrder())
}

@Test("number row has stable legends and measured source geometry")
func numberRowGeometryAndLegends() throws {
    let layout = KeyboardLayout.reference
    let numberRow = layout.keys.filter { $0.row == .number }
    let keys = numberRow.dropFirst().dropLast(3)

    #expect(numberRow.map(\.id) == [
        "escape", "digit1", "digit2", "digit3", "digit4", "digit5", "digit6",
        "digit7", "digit8", "digit9", "digit0", "minus", "equals", "backspace",
    ])
    #expect(keys.map { $0.legends.primary } == Array("1234567890").map(String.init))
    #expect(keys.map(\.legends.secondary) == ["!", "@", "#", "$", "%", "^", "&", "*", "(", ")"])

    let digit1 = try #require(layout.key(withID: "digit1"))
    let digit0 = try #require(layout.key(withID: "digit0"))
    #expect(abs(digit1.frame.minX - 196.22) < 0.01)
    #expect(abs(digit0.frame.maxX - 1_189.54) < 0.02)
    #expect(abs(digit1.frame.minY - digit0.frame.minY) < 0.02)
    #expect(abs(digit1.frame.height - digit0.frame.height) < 0.02)
}

@Test("every key is inside the inner case and has a valid hit-test frame")
func sceneGeometryIsContainedAndHitTestable() throws {
    let layout = KeyboardLayout.reference
    let canvas = CGRect(origin: .zero, size: KeyboardLayout.referenceSize)

    for key in layout.keys {
        let frame = layout.frame(of: key, in: canvas)
        #expect(KeyboardLayout.innerCaseFrame.contains(frame))
        #expect(frame.width > 0)
        #expect(frame.height > 0)
        #expect(layout.key(at: frame.center, in: canvas)?.id == key.id)
        #expect(key.cornerRadius <= min(frame.width, frame.height) / 2)
    }
}

@Test("layout coordinate mapping remains deterministic when aspect fitted")
func fittedCoordinatesRemainStable() throws {
    let layout = KeyboardLayout.reference
    let canvas = CGRect(x: 13, y: 29, width: 1_000, height: 700)
    let key = try #require(layout.key(withID: "digit5"))

    let first = layout.frame(of: key, in: canvas)
    let second = layout.frame(of: key, in: canvas)
    #expect(first == second)
    #expect(layout.key(at: first.center, in: canvas)?.id == key.id)
}

@Test("native scene visual state exposes independent effect controls")
func visualStateClampsEffectControls() {
    var state = KeyboardKeyVisualState(
        opacity: 2,
        scale: 0,
        blurAmount: 100,
        frostAmount: -1
    )

    #expect(state.clampedOpacity == 1)
    #expect(state.clampedScale > 0)
    #expect(state.clampedBlurAmount == 80)
    #expect(state.clampedFrostAmount == 0)

    state.frostAmount = 0.5
    #expect(state.clampedFrostAmount == 0.5)

}

@Test("Agent Key preview mirrors firmware colors and selected breathing")
func agentKeyPreviewMirrorsFirmwareRenderer() throws {
    let snapshot = try CodexMicroSnapshot(
        generation: 1,
        slots: [.idle, .thinking, .complete, .requiresInput, .error, .unassigned],
        selectedSlot: 1
    )

    let peak = AgentKeyLightingPreviewModel.samples(
        snapshot: snapshot,
        lightingEnabled: true,
        activeKeyCount: 6,
        brightnessPercent: 100,
        selectionElapsedMilliseconds: 0
    )
    let low = AgentKeyLightingPreviewModel.samples(
        snapshot: snapshot,
        lightingEnabled: true,
        activeKeyCount: 6,
        brightnessPercent: 100,
        selectionElapsedMilliseconds: 1_500
    )

    #expect(peak[0] == AgentKeyLightingSample(red: 12, green: 12, blue: 12, isBreathing: false))
    #expect(peak[1] == AgentKeyLightingSample(red: 48, green: 79, blue: 255, isBreathing: true))
    #expect(low[1] == AgentKeyLightingSample(red: 6, green: 9, blue: 32, isBreathing: true))
    #expect(peak[2] == AgentKeyLightingSample(red: 0, green: 255, blue: 76, isBreathing: false))
    #expect(peak[3] == AgentKeyLightingSample(red: 255, green: 109, blue: 0, isBreathing: false))
    #expect(peak[4] == AgentKeyLightingSample(red: 255, green: 0, blue: 51, isBreathing: false))
    #expect(peak[5] == nil)
}

@Test("Agent Key preview respects ownership range, settings, and quantized brightness")
func agentKeyPreviewRespectsConfiguration() throws {
    let snapshot = try CodexMicroSnapshot(
        generation: 1,
        slots: [.thinking, .complete, .error, .idle, .idle, .idle],
        selectedSlot: 0
    )
    let dimmed = AgentKeyLightingPreviewModel.samples(
        snapshot: snapshot,
        lightingEnabled: true,
        activeKeyCount: 2,
        brightnessPercent: 50,
        selectionElapsedMilliseconds: 0
    )

    #expect(dimmed[0] == AgentKeyLightingSample(red: 25, green: 42, blue: 136, isBreathing: true))
    #expect(dimmed[1] == AgentKeyLightingSample(red: 0, green: 136, blue: 40, isBreathing: false))
    #expect(dimmed[2] == nil)
    #expect(AgentKeyLightingPreviewModel.samples(
        snapshot: snapshot,
        lightingEnabled: false,
        activeKeyCount: 6,
        brightnessPercent: 100,
        selectionElapsedMilliseconds: 800
    ).isEmpty)
}

@Test("approved SVG vector path splits into key glyphs and functional LED strips")
func vectorArtworkSplitsIntoExpectedLayers() {
    let artwork = KeyboardVectorArtwork.shared

    #expect(artwork.sourceSubpathCount == 173)
    #expect(artwork.glyphsByKey.count == 63)
    #expect(artwork.glyphsByKey["space"] == nil)
    #expect(artwork.leftLED.count == 2)
    #expect(artwork.rightLED.count == 2)
    #expect(artwork.glyphsByKey.values.reduce(0) { $0 + $1.count } == 169)
}

@Test("LED state exposes bounded animation controls")
func ledStateClampsAnimationControls() {
    let state = KeyboardLEDVisualState(intensity: 2, glowRadius: 80)

    #expect(state.clampedIntensity == 1)
    #expect(state.clampedGlowRadius == 40)
}

@Test("spatial effect is zero in focus and increases linearly by distance")
func spatialEffectUsesOneLinearFieldForEveryComponent() {
    let effect = KeyboardSpatialEffect(
        progress: 0.5,
        focusRect: CGRect(x: 100, y: 100, width: 200, height: 80),
        maximumDistance: 200
    )

    #expect(effect.strength(at: CGPoint(x: 200, y: 140)) == 0)
    #expect(abs(effect.strength(at: CGPoint(x: 200, y: 230)) - 0.125) < 0.000_001)
    #expect(abs(effect.strength(at: CGPoint(x: 200, y: 280)) - 0.25) < 0.000_001)
    #expect(effect.strength(at: CGPoint(x: 200, y: 580)) == 0.5)
    #expect(
        effect.strength(at: CGPoint(x: 50, y: 140))
            == effect.strength(at: CGPoint(x: 350, y: 140))
    )
}

private extension Array where Element == KeyboardKey.Row {
    func isStrictlyIncreasingBySourceOrder() -> Bool {
        zip(self, self.dropFirst()).allSatisfy { lhs, rhs in
            guard let lhsIndex = KeyboardKey.Row.allCases.firstIndex(of: lhs),
                  let rhsIndex = KeyboardKey.Row.allCases.firstIndex(of: rhs) else { return false }
            return lhsIndex <= rhsIndex
        }
    }
}

private extension CGRect {
    var center: CGPoint { CGPoint(x: midX, y: midY) }
}
