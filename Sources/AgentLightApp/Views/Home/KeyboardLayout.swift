import CoreGraphics
import Foundation

/// The stable, top-down coordinate system used by the approved keyboard artwork.
///
/// All frames are expressed in this coordinate space, rather than in the
/// current window's points. `KeyboardLayout.frame(of:in:)` and
/// `KeyboardLayout.key(at:in:)` perform the deterministic aspect-fit mapping
/// needed by the renderer and hit testing.
struct KeyboardLayout: Sendable {
    static let referenceSize = CGSize(width: 1_672, height: 941)

    /// The SVG contains one background rect, two case rects, and these 64 key
    /// rects. Keeping this fact explicit prevents future code from mistaking
    /// the SVG's 67 rectangles for 67 interactive keys.
    static let svgReferenceRectCount = 67
    static let expectedKeyCount = 64

    static let outerCaseFrame = CGRect(x: 55.67, y: 171.03, width: 1_552.73, height: 575.97)
    static let innerCaseFrame = CGRect(x: 77.52, y: 193.33, width: 1_509.51, height: 532.27)
    static let outerCaseCornerRadius: CGFloat = 37
    static let innerCaseCornerRadius: CGFloat = 25

    let keys: [KeyboardKey]

    init(keys: [KeyboardKey] = Self.referenceKeys) {
        self.keys = keys
    }

    static let reference = Self()

    /// The source image's complete physical key set, in visual row order.
    static let referenceKeys: [KeyboardKey] = [
        // Number/function row.
        key("escape", row: .number, x: 89.94, y: 205.25, width: 96.70, height: 91.75, primary: "ESC", via: "KC_ESC", mac: 53),
        key("digit1", row: .number, x: 196.22, y: 205.24, width: 90.60, height: 91.76, primary: "1", secondary: "!", via: "KC_1", mac: 18),
        key("digit2", row: .number, x: 296.42, y: 205.23, width: 90.75, height: 91.77, primary: "2", secondary: "@", via: "KC_2", mac: 19),
        key("digit3", row: .number, x: 397.00, y: 205.24, width: 90.02, height: 91.76, primary: "3", secondary: "#", via: "KC_3", mac: 20),
        key("digit4", row: .number, x: 496.95, y: 205.25, width: 91.05, height: 91.75, primary: "4", secondary: "$", via: "KC_4", mac: 21),
        key("digit5", row: .number, x: 597.81, y: 205.25, width: 90.23, height: 91.75, primary: "5", secondary: "%", via: "KC_5", mac: 23),
        key("digit6", row: .number, x: 698.00, y: 205.23, width: 90.76, height: 91.77, primary: "6", secondary: "^", via: "KC_6", mac: 22),
        key("digit7", row: .number, x: 798.63, y: 205.23, width: 90.40, height: 91.77, primary: "7", secondary: "&", via: "KC_7", mac: 26),
        key("digit8", row: .number, x: 899.01, y: 205.25, width: 90.97, height: 91.75, primary: "8", secondary: "*", via: "KC_8", mac: 28),
        key("digit9", row: .number, x: 999.44, y: 205.24, width: 89.53, height: 91.76, primary: "9", secondary: "(", via: "KC_9", mac: 25),
        key("digit0", row: .number, x: 1_098.58, y: 205.23, width: 90.96, height: 91.77, primary: "0", secondary: ")", via: "KC_0", mac: 29),
        key("minus", row: .number, x: 1_199.16, y: 205.23, width: 90.42, height: 91.77, primary: "-", secondary: "_", via: "KC_MINS", mac: 27),
        key("equals", row: .number, x: 1_299.00, y: 205.23, width: 90.47, height: 91.77, primary: "=", secondary: "+", via: "KC_EQL", mac: 24),
        key("backspace", row: .number, x: 1_399.00, y: 205.23, width: 175.98, height: 91.77, primary: "BACKSPACE", via: "KC_BSPC", mac: 51),

        // QWERTY row.
        key("tab", row: .qwerty, x: 89.74, y: 306.00, width: 146.01, height: 94.88, primary: "TAB", via: "KC_TAB", mac: 48),
        key("q", row: .qwerty, x: 245.00, y: 306.00, width: 90.79, height: 94.86, primary: "Q", via: "KC_Q", mac: 12),
        key("w", row: .qwerty, x: 345.41, y: 305.88, width: 89.82, height: 94.98, primary: "W", via: "KC_W", mac: 13),
        key("e", row: .qwerty, x: 445.00, y: 306.00, width: 90.00, height: 94.85, primary: "E", via: "KC_E", mac: 14),
        key("r", row: .qwerty, x: 545.00, y: 306.00, width: 90.06, height: 94.86, primary: "R", via: "KC_R", mac: 15),
        key("t", row: .qwerty, x: 645.00, y: 305.98, width: 90.89, height: 94.92, primary: "T", via: "KC_T", mac: 17),
        key("y", row: .qwerty, x: 745.21, y: 306.00, width: 91.06, height: 94.86, primary: "Y", via: "KC_Y", mac: 16),
        key("u", row: .qwerty, x: 846.00, y: 306.00, width: 90.02, height: 94.91, primary: "U", via: "KC_U", mac: 32),
        key("i", row: .qwerty, x: 945.87, y: 306.00, width: 90.69, height: 94.93, primary: "I", via: "KC_I", mac: 34),
        key("o", row: .qwerty, x: 1_046.00, y: 306.00, width: 90.28, height: 94.84, primary: "O", via: "KC_O", mac: 31),
        key("p", row: .qwerty, x: 1_146.00, y: 306.00, width: 89.33, height: 94.88, primary: "P", via: "KC_P", mac: 35),
        key("leftBracket", row: .qwerty, x: 1_245.43, y: 305.96, width: 90.12, height: 94.92, primary: "[", secondary: "{", via: "KC_LBRC", mac: 33),
        key("rightBracket", row: .qwerty, x: 1_345.57, y: 306.00, width: 89.84, height: 94.86, primary: "]", secondary: "}", via: "KC_RBRC", mac: 30),
        key("backslash", row: .qwerty, x: 1_445.00, y: 306.00, width: 130.00, height: 94.93, primary: "\\", secondary: "|", via: "KC_BSLS", mac: 42),

        // Home row.
        key("capsLock", row: .home, x: 89.71, y: 409.97, width: 169.46, height: 96.03, primary: "CAPS", via: "KC_CAPS", mac: 57),
        key("a", row: .home, x: 269.00, y: 409.97, width: 91.00, height: 96.03, primary: "A", via: "KC_A", mac: 0),
        key("s", row: .home, x: 369.58, y: 409.98, width: 89.84, height: 96.02, primary: "S", via: "KC_S", mac: 1),
        key("d", row: .home, x: 469.00, y: 409.97, width: 90.16, height: 96.03, primary: "D", via: "KC_D", mac: 2),
        key("f", row: .home, x: 569.00, y: 409.97, width: 90.00, height: 96.03, primary: "F", via: "KC_F", mac: 3),
        key("g", row: .home, x: 669.00, y: 409.97, width: 90.14, height: 96.03, primary: "G", via: "KC_G", mac: 5),
        key("h", row: .home, x: 769.09, y: 409.98, width: 89.91, height: 96.02, primary: "H", via: "KC_H", mac: 4),
        key("j", row: .home, x: 868.72, y: 409.97, width: 90.28, height: 96.03, primary: "J", via: "KC_J", mac: 38),
        key("k", row: .home, x: 968.36, y: 409.97, width: 90.64, height: 96.03, primary: "K", via: "KC_K", mac: 40),
        key("l", row: .home, x: 1_068.55, y: 409.98, width: 90.60, height: 96.02, primary: "L", via: "KC_L", mac: 37),
        key("semicolon", row: .home, x: 1_169.00, y: 409.98, width: 90.70, height: 96.02, primary: ";", secondary: ":", via: "KC_SCLN", mac: 41),
        key("quote", row: .home, x: 1_269.50, y: 409.97, width: 91.50, height: 96.03, primary: "'", secondary: "\"", via: "KC_QUOT", mac: 39),
        key("return", row: .home, x: 1_370.46, y: 409.98, width: 204.54, height: 96.02, primary: "ENTER", via: "KC_ENT", mac: 36),

        // Bottom alpha row and navigation cluster.
        key("leftShift", row: .bottomAlpha, x: 89.69, y: 515.11, width: 194.49, height: 93.99, primary: "SHIFT", via: "KC_LSFT", mac: 56),
        key("z", row: .bottomAlpha, x: 294.00, y: 515.19, width: 90.43, height: 93.97, primary: "Z", via: "KC_Z", mac: 6),
        key("x", row: .bottomAlpha, x: 394.19, y: 515.13, width: 89.81, height: 93.99, primary: "X", via: "KC_X", mac: 7),
        key("c", row: .bottomAlpha, x: 493.47, y: 515.17, width: 90.43, height: 94.00, primary: "C", via: "KC_C", mac: 8),
        key("v", row: .bottomAlpha, x: 593.26, y: 515.16, width: 90.03, height: 93.96, primary: "V", via: "KC_V", mac: 9),
        key("b", row: .bottomAlpha, x: 693.00, y: 515.16, width: 90.69, height: 93.98, primary: "B", via: "KC_B", mac: 11),
        key("n", row: .bottomAlpha, x: 793.38, y: 515.19, width: 89.16, height: 93.98, primary: "N", via: "KC_N", mac: 45),
        key("m", row: .bottomAlpha, x: 892.49, y: 515.19, width: 89.92, height: 93.93, primary: "M", via: "KC_M", mac: 46),
        key("comma", row: .bottomAlpha, x: 992.70, y: 515.18, width: 88.94, height: 93.97, primary: ",", secondary: "<", via: "KC_COMM", mac: 43),
        key("period", row: .bottomAlpha, x: 1_091.41, y: 515.15, width: 91.59, height: 93.94, primary: ".", secondary: ">", via: "KC_DOT", mac: 47),
        key("slash", row: .bottomAlpha, x: 1_192.94, y: 515.12, width: 90.06, height: 94.02, primary: "/", secondary: "?", via: "KC_SLSH", mac: 44),
        key("rightShift", row: .bottomAlpha, x: 1_292.59, y: 515.20, width: 90.41, height: 93.95, primary: "SHIFT", via: "KC_RSFT", mac: 60),
        key("upArrow", row: .bottomAlpha, x: 1_392.44, y: 515.18, width: 87.56, height: 93.96, primary: "↑", via: "KC_UP", mac: 126),
        key("delete", row: .bottomAlpha, x: 1_489.43, y: 515.15, width: 85.56, height: 94.01, primary: "DEL", via: "KC_DEL", mac: 117),

        // Modifier and arrow row.
        key("leftControl", row: .modifiers, x: 89.73, y: 618.73, width: 117.78, height: 94.66, primary: "CTRL", via: "KC_LCTL", mac: 59),
        key("leftOption", row: .modifiers, x: 217.00, y: 618.71, width: 118.42, height: 94.66, primary: "OPT", via: "KC_LOPT", mac: 58),
        key("leftCommand", row: .modifiers, x: 345.23, y: 618.71, width: 118.09, height: 94.65, primary: "CMD", via: "KC_LGUI", mac: 55),
        key("space", row: .modifiers, x: 473.00, y: 618.70, width: 608.65, height: 94.66, primary: "SPACE", via: "KC_SPC", mac: 49),
        key("rightCommand", row: .modifiers, x: 1_091.40, y: 618.68, width: 91.60, height: 94.69, primary: "CMD", via: "KC_RGUI", mac: 54),
        key("function", row: .modifiers, x: 1_192.95, y: 618.72, width: 90.05, height: 94.64, primary: "FN", via: "KC_FN"),
        key("leftArrow", row: .modifiers, x: 1_292.56, y: 618.74, width: 90.44, height: 94.63, primary: "←", via: "KC_LEFT", mac: 123),
        key("downArrow", row: .modifiers, x: 1_392.46, y: 618.70, width: 87.54, height: 94.70, primary: "↓", via: "KC_DOWN", mac: 125),
        key("rightArrow", row: .modifiers, x: 1_489.44, y: 618.68, width: 85.56, height: 94.67, primary: "→", via: "KC_RGHT", mac: 124),
    ]

    func key(withID id: KeyboardKey.ID) -> KeyboardKey? {
        keys.first { $0.id == id }
    }

    func frame(of key: KeyboardKey, in canvas: CGRect) -> CGRect {
        let scale = min(canvas.width / Self.referenceSize.width, canvas.height / Self.referenceSize.height)
        let fittedSize = CGSize(width: Self.referenceSize.width * scale, height: Self.referenceSize.height * scale)
        let fittedOrigin = CGPoint(
            x: canvas.midX - fittedSize.width / 2,
            y: canvas.midY - fittedSize.height / 2
        )
        return CGRect(
            x: fittedOrigin.x + key.frame.minX * scale,
            y: fittedOrigin.y + key.frame.minY * scale,
            width: key.frame.width * scale,
            height: key.frame.height * scale
        )
    }

    func key(at point: CGPoint, in canvas: CGRect) -> KeyboardKey? {
        keys.reversed().first { frame(of: $0, in: canvas).contains(point) }
    }

    private static func key(
        _ id: String,
        row: KeyboardKey.Row,
        x: CGFloat,
        y: CGFloat,
        width: CGFloat,
        height: CGFloat,
        primary: String,
        secondary: String? = nil,
        via: String,
        mac: UInt16? = nil
    ) -> KeyboardKey {
        KeyboardKey(
            id: id,
            row: row,
            frame: CGRect(x: x, y: y, width: width, height: height),
            cornerRadius: 12,
            legends: .init(primary: primary, secondary: secondary),
            keyCode: .init(via: via, macVirtualKeyCode: mac)
        )
    }
}

struct KeyboardKey: Identifiable, Hashable, Sendable {
    enum Row: String, CaseIterable, Hashable, Sendable {
        case number
        case qwerty
        case home
        case bottomAlpha
        case modifiers
    }

    struct Legends: Hashable, Sendable {
        let primary: String
        let secondary: String?
    }

    struct KeyCode: Hashable, Sendable {
        let via: String
        let macVirtualKeyCode: UInt16?
        let physicalPosition: UInt8?

        init(via: String, macVirtualKeyCode: UInt16? = nil, physicalPosition: UInt8? = nil) {
            self.via = via
            self.macVirtualKeyCode = macVirtualKeyCode
            self.physicalPosition = physicalPosition
        }
    }

    let id: String
    let row: Row
    let frame: CGRect
    let cornerRadius: CGFloat
    let legends: Legends
    let keyCode: KeyCode?

    var center: CGPoint { CGPoint(x: frame.midX, y: frame.midY) }
}
