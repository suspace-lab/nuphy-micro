import Foundation

public protocol VIAReportTransport: Sendable {
    func request(_ report: [UInt8], timeout: Duration) async throws -> [UInt8]
}

enum VIACommand {
    static let getProtocolVersion: UInt8 = 0x01
    static let getKeycode: UInt8 = 0x04
    static let setKeycode: UInt8 = 0x05
    static let customSet: UInt8 = 0x07
    static let customGet: UInt8 = 0x08
    static let customSave: UInt8 = 0x09
    static let macroGetCount: UInt8 = 0x0C
    static let macroGetBufferSize: UInt8 = 0x0D
    static let macroGetBuffer: UInt8 = 0x0E
    static let macroSetBuffer: UInt8 = 0x0F
    static let macroReset: UInt8 = 0x10
    static let getLayerCount: UInt8 = 0x11
    static let getKeymapBuffer: UInt8 = 0x12
    static let setKeymapBuffer: UInt8 = 0x13
    static let unhandled: UInt8 = 0xFF
}

enum VIAFrame {
    static let size = 32
    static let maximumBufferPayload = 28
    static let rgbMatrixChannel: UInt8 = 3

    static func make(_ bytes: [UInt8]) -> [UInt8] {
        if bytes.count >= size { return Array(bytes.prefix(size)) }
        return bytes + Array(repeating: 0, count: size - bytes.count)
    }

    static func bufferCommand(_ command: UInt8, offset: Int, bytes: [UInt8]) -> [UInt8] {
        precondition((0...0xFFFF).contains(offset))
        precondition(bytes.count <= maximumBufferPayload)
        return make([
            command, UInt8((offset >> 8) & 0xFF), UInt8(offset & 0xFF), UInt8(bytes.count),
        ] + bytes)
    }

    static func bufferRequest(_ command: UInt8, offset: Int, count: Int) -> [UInt8] {
        precondition(count <= maximumBufferPayload)
        return bufferCommand(command, offset: offset, bytes: Array(repeating: 0, count: count))
    }

    static func responseMatches(_ response: [UInt8], request: [UInt8]) -> Bool {
        guard response.count == size, request.count == size else { return false }
        if response[0] == VIACommand.unhandled { return true }
        guard response[0] == request[0] else { return false }
        let prefixLength: Int = switch request[0] {
        case VIACommand.getKeycode: 4
        case VIACommand.setKeycode: 6
        case VIACommand.customSet, VIACommand.customGet: 3
        case VIACommand.customSave: 2
        case VIACommand.macroGetBuffer, VIACommand.macroSetBuffer,
             VIACommand.getKeymapBuffer, VIACommand.setKeymapBuffer: 4
        default: 1
        }
        return response.prefix(prefixLength).elementsEqual(request.prefix(prefixLength))
    }
}
