import AgentLightCore
import Foundation

struct AgentKeyLightingSample: Equatable, Sendable {
    let red: UInt8
    let green: UInt8
    let blue: UInt8
    let isBreathing: Bool
}

/// Mirrors the enhanced firmware's v2 number-row renderer for the Agent Keys
/// page. Keeping the integer scaling order identical makes the on-screen color
/// a useful preview of what the keyboard should currently be displaying.
enum AgentKeyLightingPreviewModel {
    static let breathingPeriodMilliseconds = 3_000
    static let breathingMinimum: UInt8 = 32

    static func samples(
        snapshot: CodexMicroSnapshot?,
        lightingEnabled: Bool,
        activeKeyCount: Int,
        brightnessPercent: Int,
        selectionElapsedMilliseconds: Int64
    ) -> [Int: AgentKeyLightingSample] {
        guard lightingEnabled, let snapshot else { return [:] }

        let activeCount = min(
            CodexMicroSnapshot.slotCount,
            max(0, activeKeyCount)
        )
        let clampedPercent = min(100, max(0, brightnessPercent))
        let brightnessLevel = UInt8(
            (Double(clampedPercent) * 15.0 / 100.0).rounded()
        )
        let brightnessScale = UInt8(brightnessLevel * 17)

        return Dictionary(uniqueKeysWithValues: snapshot.slots.enumerated().compactMap { index, state in
            guard index < activeCount, let base = baseColor(for: state) else { return nil }
            let breathing = snapshot.selectedSlot == index
            let selectionScale = breathing
                ? breathe(at: selectionElapsedMilliseconds)
                : UInt8.max

            return (index, AgentKeyLightingSample(
                red: scale(base.red, by: selectionScale, then: brightnessScale),
                green: scale(base.green, by: selectionScale, then: brightnessScale),
                blue: scale(base.blue, by: selectionScale, then: brightnessScale),
                isBreathing: breathing
            ))
        })
    }

    private static func baseColor(
        for state: CodexMicroSlotState
    ) -> (red: UInt8, green: UInt8, blue: UInt8)? {
        switch state {
        case .unassigned: nil
        case .idle: (12, 12, 12)
        case .thinking: (48, 79, 255)
        case .complete: (0, 255, 76)
        case .requiresInput: (255, 109, 0)
        case .error: (255, 0, 51)
        }
    }

    private static func breathe(at elapsedMilliseconds: Int64) -> UInt8 {
        let period = Int64(breathingPeriodMilliseconds)
        let phase = ((elapsedMilliseconds % period) + period) % period
        let half = period / 2
        let fall = phase <= half ? phase : period - phase
        return UInt8.max - UInt8(
            Int64(UInt8.max - breathingMinimum) * fall / half
        )
    }

    private static func scale(_ channel: UInt8, by first: UInt8, then second: UInt8) -> UInt8 {
        let firstPass = UInt16(channel) * UInt16(first) / UInt16(UInt8.max)
        return UInt8(firstPass * UInt16(second) / UInt16(UInt8.max))
    }
}
