import Foundation

struct CodexMicroShimRequest: Equatable, Sendable {
    let id: Int?
    let method: String
    let keyBrightnessPercent: Int?

    init(id: Int?, method: String, keyBrightnessPercent: Int? = nil) {
        self.id = id
        self.method = method
        self.keyBrightnessPercent = keyBrightnessPercent
    }
}

struct CodexMicroDeviceStatus: Equatable, Sendable {
    var batteryPercent = 100
    var isCharging = false
}

enum CodexMicroShimProtocolError: Error, Equatable {
    case invalidFrameLength(Int)
    case invalidChunkLength(Int)
    case bufferLimitExceeded
    case invalidJSON
}

/// The synthetic device uses the community-observed Report 6 transport. This
/// decoder retains only request ids and method names; task payloads continue
/// through the bounded CodexMicroSource decoder.
struct CodexMicroShimRequestDecoder {
    static let maximumBufferedBytes = 16 * 1024
    private var buffer = Data()

    mutating func reset() {
        buffer.removeAll(keepingCapacity: false)
    }

    mutating func feed(_ frame: [UInt8]) throws -> [CodexMicroShimRequest] {
        guard frame.count == 64, frame[0] == 6, frame[1] == 2 else {
            if frame.count != 64 {
                throw CodexMicroShimProtocolError.invalidFrameLength(frame.count)
            }
            return []
        }
        let length = Int(frame[2])
        guard length <= 61, 3 + length <= frame.count else {
            reset()
            throw CodexMicroShimProtocolError.invalidChunkLength(length)
        }
        guard buffer.count + length <= Self.maximumBufferedBytes else {
            reset()
            throw CodexMicroShimProtocolError.bufferLimitExceeded
        }
        buffer.append(contentsOf: frame[3..<(3 + length)])

        var requests: [CodexMicroShimRequest] = []
        while let object = extractFirstJSONObject() {
            guard let value = try? JSONSerialization.jsonObject(with: object),
                  let dictionary = value as? [String: Any] else {
                throw CodexMicroShimProtocolError.invalidJSON
            }
            guard let method = (dictionary["method"] ?? dictionary["m"]) as? String else {
                continue
            }
            let id = (dictionary["id"] ?? dictionary["i"]) as? NSNumber
            requests.append(.init(
                id: id?.intValue,
                method: method,
                keyBrightnessPercent: Self.keyBrightnessPercent(
                    method: method,
                    parameters: dictionary["params"] ?? dictionary["p"]
                )
            ))
        }
        return requests
    }

    private mutating func extractFirstJSONObject() -> Data? {
        var depth = 0
        var start: Int?
        var inString = false
        var escaped = false

        for (index, byte) in buffer.enumerated() {
            if inString {
                if escaped {
                    escaped = false
                } else if byte == 0x5c {
                    escaped = true
                } else if byte == 0x22 {
                    inString = false
                }
                continue
            }
            if byte == 0x22 {
                inString = true
            } else if byte == 0x7b {
                if depth == 0 { start = index }
                depth += 1
            } else if byte == 0x7d, depth > 0 {
                depth -= 1
                if depth == 0, let start {
                    let object = Data(buffer[start...index])
                    buffer.removeSubrange(...index)
                    return object
                }
            }
        }
        if let start, start > 0 {
            buffer.removeSubrange(..<start)
        } else if start == nil, buffer.count > 256 {
            buffer.removeAll(keepingCapacity: true)
        }
        return nil
    }

    private static func keyBrightnessPercent(method: String, parameters: Any?) -> Int? {
        guard method == "v.oai.rgbcfg",
              let parameters = parameters as? [String: Any],
              let keys = parameters["keys"] as? [String: Any],
              let brightness = keys["b"] as? NSNumber else { return nil }
        let value = brightness.doubleValue
        guard value.isFinite, (0...1).contains(value) else { return nil }
        return min(100, max(0, Int((value * 100).rounded())))
    }
}

enum CodexMicroShimFrameEncoder {
    static func response(
        to request: CodexMicroShimRequest,
        status: CodexMicroDeviceStatus = .init()
    ) throws -> Data? {
        guard let id = request.id else { return nil }
        let result: Any
        switch request.method {
        case "device.status":
            result = [
                // Keep the protocol-facing version stable across the product
                // rename; ChatGPT's private client may treat this as a
                // compatibility value rather than display text.
                "version": "1.0.0-nuphybar",
                "profile_index": 0,
                "layer_index": 0,
                "battery": min(100, max(0, status.batteryPercent)),
                "is_charging": status.isCharging,
            ] as [String: Any]
        case "sys.version":
            result = "1.0.0-nuphybar"
        default:
            result = true
        }
        return try frames(forJSONObject: ["id": id, "result": result])
    }

    static func agentKey(slot: Int) throws -> Data {
        precondition((0..<6).contains(slot))
        var output = Data()
        for action in [1, 0] {
            output.append(try frames(forJSONObject: [
                "m": "v.oai.hid",
                "p": ["k": "AG0\(slot)", "act": action, "ag": slot],
            ]))
        }
        return output
    }

    private static func frames(forJSONObject object: Any) throws -> Data {
        var payload = try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])
        payload.append(0x0a)
        var output = Data()
        var offset = 0
        repeat {
            let length = min(61, payload.count - offset)
            var frame = Data(repeating: 0, count: 64)
            frame[0] = 6
            frame[1] = 2
            frame[2] = UInt8(length)
            if length > 0 {
                frame.replaceSubrange(3..<(3 + length), with: payload[offset..<(offset + length)])
            }
            output.append(frame)
            offset += length
        } while offset < payload.count
        return output
    }
}
