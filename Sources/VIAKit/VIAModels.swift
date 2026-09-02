import Foundation

public struct VIADeviceDefinition: Equatable, Sendable {
    public let name: String
    public let vendorID: Int
    public let productID: Int
    public let matrixRows: Int
    public let matrixColumns: Int
    public let keys: [VIAKeyPosition]

    public init(
        name: String,
        vendorID: Int,
        productID: Int,
        matrixRows: Int,
        matrixColumns: Int,
        keys: [VIAKeyPosition]
    ) {
        self.name = name
        self.vendorID = vendorID
        self.productID = productID
        self.matrixRows = matrixRows
        self.matrixColumns = matrixColumns
        self.keys = keys
    }

    public static let air60V2 = VIADeviceDefinition(
        name: "NuPhy Air60 V2 ANSI",
        vendorID: 0x19F5,
        productID: 0x3255,
        matrixRows: 6,
        matrixColumns: 17,
        keys: [
            .init("Esc", 0, 0), .init("1", 1, 1), .init("2", 1, 2),
            .init("3", 1, 3), .init("4", 1, 4), .init("5", 1, 5),
            .init("6", 1, 6), .init("7", 1, 7), .init("8", 1, 8),
            .init("9", 1, 9), .init("0", 1, 10), .init("-", 1, 11),
            .init("=", 1, 12), .init("Backspace", 1, 13),
            .init("Tab", 2, 0), .init("Q", 2, 1), .init("W", 2, 2),
            .init("E", 2, 3), .init("R", 2, 4), .init("T", 2, 5),
            .init("Y", 2, 6), .init("U", 2, 7), .init("I", 2, 8),
            .init("O", 2, 9), .init("P", 2, 10), .init("[", 2, 11),
            .init("]", 2, 12), .init("\\", 2, 13),
            .init("Caps Lock", 3, 0), .init("A", 3, 1), .init("S", 3, 2),
            .init("D", 3, 3), .init("F", 3, 4), .init("G", 3, 5),
            .init("H", 3, 6), .init("J", 3, 7), .init("K", 3, 8),
            .init("L", 3, 9), .init(";", 3, 10), .init("'", 3, 11),
            .init("Enter", 3, 13),
            .init("Left Shift", 4, 0), .init("Z", 4, 2), .init("X", 4, 3),
            .init("C", 4, 4), .init("V", 4, 5), .init("B", 4, 6),
            .init("N", 4, 7), .init("M", 4, 8), .init(",", 4, 9),
            .init(".", 4, 10), .init("/", 4, 11), .init("Right Shift", 4, 13),
            .init("Up", 4, 15), .init("Delete", 2, 14),
            .init("Left Control", 5, 0), .init("Left Option", 5, 1),
            .init("Left Command", 5, 2), .init("Space", 5, 6),
            .init("Right Command", 5, 9), .init("Fn", 5, 10),
            .init("Left", 5, 14), .init("Down", 5, 15), .init("Right", 5, 16),
        ]
    )
}

public struct VIAKeyPosition: Hashable, Sendable {
    public let label: String
    public let row: Int
    public let column: Int

    public init(_ label: String, _ row: Int, _ column: Int) {
        self.label = label
        self.row = row
        self.column = column
    }
}

public struct VIACapabilities: Equatable, Sendable {
    public let protocolVersion: UInt16
    public let layerCount: Int
    public let macroCount: Int
    public let macroBufferSize: Int
}

public struct VIAKeymap: Equatable, Sendable {
    public let definition: VIADeviceDefinition
    public let layerCount: Int
    /// Layer-major matrix storage. Unused matrix cells are retained so the
    /// buffer can be written back without losing firmware-owned values.
    public private(set) var keycodes: [UInt16]

    public init(
        definition: VIADeviceDefinition,
        layerCount: Int,
        keycodes: [UInt16]
    ) throws {
        let expected = layerCount * definition.matrixRows * definition.matrixColumns
        guard layerCount > 0, keycodes.count == expected else {
            throw VIAError.invalidKeymapSize(expected: expected, actual: keycodes.count)
        }
        self.definition = definition
        self.layerCount = layerCount
        self.keycodes = keycodes
    }

    public subscript(layer: Int, row: Int, column: Int) -> UInt16 {
        get { keycodes[index(layer: layer, row: row, column: column)] }
        set { keycodes[index(layer: layer, row: row, column: column)] = newValue }
    }

    private func index(layer: Int, row: Int, column: Int) -> Int {
        precondition((0..<layerCount).contains(layer))
        precondition((0..<definition.matrixRows).contains(row))
        precondition((0..<definition.matrixColumns).contains(column))
        return layer * definition.matrixRows * definition.matrixColumns
            + row * definition.matrixColumns + column
    }
}

public struct VIARGBState: Equatable, Sendable {
    public var brightness: UInt8
    public var effect: UInt8
    public var speed: UInt8
    public var hue: UInt8
    public var saturation: UInt8

    public init(brightness: UInt8, effect: UInt8, speed: UInt8, hue: UInt8, saturation: UInt8) {
        self.brightness = brightness
        self.effect = effect
        self.speed = speed
        self.hue = hue
        self.saturation = saturation
    }
}

public enum VIAError: Error, LocalizedError, Equatable, Sendable {
    case deviceNotConnected
    case transportFailed(Int32)
    case timedOut
    case unsupportedCommand(UInt8)
    case malformedResponse(command: UInt8)
    case unsupportedProtocol(UInt16)
    case invalidKeymapSize(expected: Int, actual: Int)
    case macroBufferTooLarge(maximum: Int, actual: Int)

    public var errorDescription: String? {
        switch self {
        case .deviceNotConnected: "未找到 USB 连接的 NuPhy Air60 V2 VIA 设备"
        case .transportFailed(let code): "VIA USB 报告发送失败（\(code)）"
        case .timedOut: "VIA 设备响应超时"
        case .unsupportedCommand(let command): "固件不支持 VIA 命令 0x\(String(command, radix: 16))"
        case .malformedResponse: "VIA 设备返回了无效响应"
        case .unsupportedProtocol(let version): "不支持 VIA Protocol \(version)"
        case .invalidKeymapSize(let expected, let actual): "键位数据长度错误：需要 \(expected)，实际 \(actual)"
        case .macroBufferTooLarge(let maximum, let actual): "宏数据超过容量：最多 \(maximum) 字节，实际 \(actual)"
        }
    }
}
