import Foundation

enum EnhancedKeyboardStatus: Equatable, Sendable {
    case unavailable
    case probing
    case ready
    case syncing
    case active
    case incompatible
    case failed(String)
}

struct BluetoothEnhancedUpdateRevisions: Equatable, Sendable {
    private(set) var latest: UInt64 = 0

    mutating func enqueue() -> UInt64 {
        latest &+= 1
        return latest
    }

    func isCurrent(_ revision: UInt64) -> Bool {
        revision == latest
    }
}

struct EnhancedBrightnessControl: Equatable, Sendable {
    private(set) var userPercent: Int
    private(set) var codexPercent: Int = 100

    init(userPercent: Int) {
        self.userPercent = Self.clamped(userPercent)
    }

    mutating func setUserPercent(_ percent: Int) {
        userPercent = Self.clamped(percent)
    }

    mutating func setCodexPercent(_ percent: Int) {
        codexPercent = Self.clamped(percent)
    }

    mutating func resetCodexScale() {
        codexPercent = 100
    }

    var effectivePercent: Int {
        Int((Double(userPercent * codexPercent) / 100.0).rounded())
    }

    /// Quantizes the effective user × Codex brightness.
    var effectiveProtocolLevel: UInt8 {
        UInt8(min(15, max(0, Int((Double(effectivePercent) * 15.0 / 100.0).rounded()))))
    }

    /// Kept as the generic protocol spelling for existing callers.
    var protocolLevel: UInt8 { effectiveProtocolLevel }

    /// Bluetooth configuration frames take long enough to transmit that
    /// following Codex's transient idle dimming causes visible off/on cycles.
    /// Keep Bluetooth at the brightness explicitly chosen by the user.
    var userProtocolLevel: UInt8 {
        UInt8(min(15, max(0, Int((Double(userPercent) * 15.0 / 100.0).rounded()))))
    }

    /// A transient Codex auto-dim must not hide a task that is still active.
    /// This is the visibility policy used by the USB state channel; Bluetooth
    /// deliberately uses `userProtocolLevel` because following auto-dim over
    /// its slower LED channel caused visible whole-row off/on cycles.
    func protocolLevel(keepingActiveSlotsVisible: Bool) -> UInt8 {
        if keepingActiveSlotsVisible, userPercent > 0, codexPercent == 0 {
            return UInt8(min(15, max(1, Int((Double(userPercent) * 15.0 / 100.0).rounded()))))
        }
        return effectiveProtocolLevel
    }

    private static func clamped(_ percent: Int) -> Int {
        min(100, max(0, percent))
    }
}

/// A trigger is persisted by its Air60 V2 matrix position. The virtual key
/// code is used only while recording it from the settings window.
struct EnhancedTriggerKey: Equatable, Hashable, Sendable {
    let physicalPosition: UInt8?
    let label: String

    private init(physicalPosition: UInt8?, label: String) {
        self.physicalPosition = physicalPosition
        self.label = label
    }

    var rawValue: String {
        physicalPosition.map { "position:\($0)" } ?? "none"
    }

    static let none = Self(physicalPosition: nil, label: "—")
    static let rightCommand = key(position: 99)
    static let leftControl = key(position: 90)
    static let leftOption = key(position: 91)
    static let leftCommand = key(position: 92)
    static let capsLock = key(position: 54)

    init?(rawValue: String) {
        let legacy: [String: EnhancedTriggerKey] = [
            "none": .none,
            "rightCommand": .rightCommand,
            "leftControl": .leftControl,
            "leftOption": .leftOption,
            "leftCommand": .leftCommand,
            "capsLock": .capsLock,
        ]
        if let value = legacy[rawValue] {
            self = value
            return
        }
        guard rawValue.hasPrefix("position:"),
              let position = UInt8(rawValue.dropFirst("position:".count)),
              let value = Self.keysByPosition[position] else { return nil }
        self = value
    }

    static func recorded(macVirtualKeyCode: UInt16) -> Self? {
        keysByVirtualCode[macVirtualKeyCode]
    }

    private static func key(position: UInt8) -> Self {
        keysByPosition[position]!
    }

    private struct Entry {
        let virtualKeyCode: UInt16
        let position: UInt8
        let label: String
    }

    /// macOS ANSI virtual key codes mapped to the Air60 V2 ANSI matrix.
    /// Number keys 1–6 are deliberately omitted because they are the targets.
    private static let entries: [Entry] = [
        .init(virtualKeyCode: 53, position: 0, label: "Esc"),
        .init(virtualKeyCode: 26, position: 25, label: "7"),
        .init(virtualKeyCode: 28, position: 26, label: "8"),
        .init(virtualKeyCode: 25, position: 27, label: "9"),
        .init(virtualKeyCode: 29, position: 28, label: "0"),
        .init(virtualKeyCode: 27, position: 29, label: "−"),
        .init(virtualKeyCode: 24, position: 30, label: "="),
        .init(virtualKeyCode: 51, position: 31, label: "Delete"),
        .init(virtualKeyCode: 48, position: 36, label: "Tab"),
        .init(virtualKeyCode: 12, position: 37, label: "Q"),
        .init(virtualKeyCode: 13, position: 38, label: "W"),
        .init(virtualKeyCode: 14, position: 39, label: "E"),
        .init(virtualKeyCode: 15, position: 40, label: "R"),
        .init(virtualKeyCode: 17, position: 41, label: "T"),
        .init(virtualKeyCode: 16, position: 42, label: "Y"),
        .init(virtualKeyCode: 32, position: 43, label: "U"),
        .init(virtualKeyCode: 34, position: 44, label: "I"),
        .init(virtualKeyCode: 31, position: 45, label: "O"),
        .init(virtualKeyCode: 35, position: 46, label: "P"),
        .init(virtualKeyCode: 33, position: 47, label: "["),
        .init(virtualKeyCode: 30, position: 48, label: "]"),
        .init(virtualKeyCode: 42, position: 49, label: "\\"),
        .init(virtualKeyCode: 117, position: 50, label: "⌦"),
        .init(virtualKeyCode: 57, position: 54, label: "Caps Lock"),
        .init(virtualKeyCode: 0, position: 55, label: "A"),
        .init(virtualKeyCode: 1, position: 56, label: "S"),
        .init(virtualKeyCode: 2, position: 57, label: "D"),
        .init(virtualKeyCode: 3, position: 58, label: "F"),
        .init(virtualKeyCode: 5, position: 59, label: "G"),
        .init(virtualKeyCode: 4, position: 60, label: "H"),
        .init(virtualKeyCode: 38, position: 61, label: "J"),
        .init(virtualKeyCode: 40, position: 62, label: "K"),
        .init(virtualKeyCode: 37, position: 63, label: "L"),
        .init(virtualKeyCode: 41, position: 64, label: ";"),
        .init(virtualKeyCode: 39, position: 65, label: "'"),
        .init(virtualKeyCode: 36, position: 67, label: "Return"),
        .init(virtualKeyCode: 56, position: 72, label: "⇧ Left"),
        .init(virtualKeyCode: 6, position: 74, label: "Z"),
        .init(virtualKeyCode: 7, position: 75, label: "X"),
        .init(virtualKeyCode: 8, position: 76, label: "C"),
        .init(virtualKeyCode: 9, position: 77, label: "V"),
        .init(virtualKeyCode: 11, position: 78, label: "B"),
        .init(virtualKeyCode: 45, position: 79, label: "N"),
        .init(virtualKeyCode: 46, position: 80, label: "M"),
        .init(virtualKeyCode: 43, position: 81, label: ","),
        .init(virtualKeyCode: 47, position: 82, label: "."),
        .init(virtualKeyCode: 44, position: 83, label: "/"),
        .init(virtualKeyCode: 60, position: 85, label: "⇧ Right"),
        .init(virtualKeyCode: 126, position: 87, label: "↑"),
        .init(virtualKeyCode: 59, position: 90, label: "⌃ Left"),
        .init(virtualKeyCode: 58, position: 91, label: "⌥ Left"),
        .init(virtualKeyCode: 55, position: 92, label: "⌘ Left"),
        .init(virtualKeyCode: 49, position: 96, label: "Space"),
        .init(virtualKeyCode: 54, position: 99, label: "⌘ Right"),
        .init(virtualKeyCode: 61, position: 99, label: "⌥ Right"),
        .init(virtualKeyCode: 123, position: 104, label: "←"),
        .init(virtualKeyCode: 125, position: 105, label: "↓"),
        .init(virtualKeyCode: 124, position: 106, label: "→"),
    ]

    private static let keysByVirtualCode = Dictionary(
        uniqueKeysWithValues: entries.map {
            ($0.virtualKeyCode, Self(physicalPosition: $0.position, label: $0.label))
        }
    )

    private static let keysByPosition: [UInt8: EnhancedTriggerKey] = {
        var values: [UInt8: EnhancedTriggerKey] = [:]
        for entry in entries where values[entry.position] == nil {
            values[entry.position] = Self(physicalPosition: entry.position, label: entry.label)
        }
        return values
    }()
}
