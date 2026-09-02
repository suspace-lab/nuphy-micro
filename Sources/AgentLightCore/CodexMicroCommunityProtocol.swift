import Foundation

/// Community-observed Codex Micro Report 6 framing. These values are not an
/// official OpenAI API and must remain isolated from NuphyBar's own lighting v2.
public enum CodexMicroCommunityProtocol {
    public static let reportID: UInt8 = 6
    public static let dataOpcode: UInt8 = 2
    public static let reportPayloadBytes = 63
    public static let maximumChunkBytes = 61
    public static let maximumBufferedBytes = 16 * 1024
    public static let threadStatusMethod = "v.oai.thstatus"

    public static let idleColor: UInt32 = 0xffffff
    public static let thinkingColor: UInt32 = 0x304ffe
    public static let completeColor: UInt32 = 0x00ff4c
    public static let requiresInputColor: UInt32 = 0xff6d00
    public static let errorColor: UInt32 = 0xff0033
}

public enum CodexMicroCommunityProtocolError: Error, Equatable, Sendable {
    case invalidReportLength(Int)
    case invalidChunkLength(Int)
    case bufferLimitExceeded
    case invalidMessage
    case incompleteSnapshot(Int)
    case duplicateSlot(Int)
    case invalidSlot(Int)
    case invalidColor(UInt32)
    case invalidEffect(Int)
    case invalidBrightness
}

public struct CodexMicroCommunityMessage: Equatable, Sendable {
    public let method: String
    public let parameters: AnySendableJSON

    public init(method: String, parameters: AnySendableJSON) {
        self.method = method
        self.parameters = parameters
    }
}

/// A small Sendable JSON tree used so decoding never retains arbitrary task
/// model objects or executes transport messages.
public enum AnySendableJSON: Equatable, Sendable {
    case null
    case bool(Bool)
    case number(Double)
    case string(String)
    case array([Self])
    case object([String: Self])

    fileprivate init?(_ value: Any) {
        switch value {
        case is NSNull: self = .null
        case let value as NSNumber:
            if CFGetTypeID(value) == CFBooleanGetTypeID() {
                self = .bool(value.boolValue)
            } else {
                self = .number(value.doubleValue)
            }
        case let value as String: self = .string(value)
        case let value as [Any]:
            var converted: [Self] = []
            for item in value {
                guard let item = Self(item) else { return nil }
                converted.append(item)
            }
            self = .array(converted)
        case let value as [String: Any]:
            var converted: [String: Self] = [:]
            for (key, item) in value {
                guard let item = Self(item) else { return nil }
                converted[key] = item
            }
            self = .object(converted)
        default:
            return nil
        }
    }

    fileprivate var integer: Int? {
        guard case .number(let value) = self,
              value.isFinite, value.rounded() == value,
              value >= Double(Int.min), value <= Double(Int.max) else { return nil }
        return Int(value)
    }

    fileprivate var double: Double? {
        guard case .number(let value) = self, value.isFinite else { return nil }
        return value
    }
}

/// Reassembles Report 6 frames into bounded JSON messages. It accepts the
/// 63-byte payload shape and the 64-byte shape prefixed by report ID 6.
public struct CodexMicroReportDecoder: Sendable {
    private var buffer = Data()

    public init() {}

    public mutating func reset() {
        buffer.removeAll(keepingCapacity: false)
    }

    public mutating func feed(_ report: [UInt8]) throws -> [CodexMicroCommunityMessage] {
        guard report.count == 63 || report.count == 64 else {
            throw CodexMicroCommunityProtocolError.invalidReportLength(report.count)
        }

        let start: Int
        if report.count == 64,
           report[0] == CodexMicroCommunityProtocol.reportID,
           report[1] == CodexMicroCommunityProtocol.dataOpcode {
            start = 1
        } else if report.count == 63,
                  report[0] == CodexMicroCommunityProtocol.dataOpcode {
            start = 0
        } else {
            return []
        }

        let length = Int(report[start + 1])
        guard length <= CodexMicroCommunityProtocol.maximumChunkBytes,
              start + 2 + length <= report.count else {
            reset()
            throw CodexMicroCommunityProtocolError.invalidChunkLength(length)
        }
        guard buffer.count + length <= CodexMicroCommunityProtocol.maximumBufferedBytes else {
            reset()
            throw CodexMicroCommunityProtocolError.bufferLimitExceeded
        }
        buffer.append(contentsOf: report[(start + 2)..<(start + 2 + length)])

        var messages: [CodexMicroCommunityMessage] = []
        while let objectData = extractFirstJSONObject() {
            guard let object = try? JSONSerialization.jsonObject(with: objectData) as? [String: Any],
                  let method = (object["m"] ?? object["method"]) as? String,
                  let parameters = AnySendableJSON(object["p"] ?? object["params"] ?? NSNull())
            else { continue }
            messages.append(Self.sanitized(method: method, parameters: parameters))
        }
        return messages
    }

    /// Some Desktop builds terminate RPC objects with CRLF while others can
    /// concatenate complete JSON objects. Brace framing accepts both without
    /// retaining any payload after the object has been sanitized.
    private mutating func extractFirstJSONObject() -> Data? {
        var depth = 0
        var start: Int?
        var inString = false
        var escaped = false
        for (index, byte) in buffer.enumerated() {
            if inString {
                if escaped { escaped = false }
                else if byte == 0x5c { escaped = true }
                else if byte == 0x22 { inString = false }
                continue
            }
            if byte == 0x22 { inString = true }
            else if byte == 0x7b {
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
        if let start, start > 0 { buffer.removeSubrange(..<start) }
        return nil
    }

    /// Only the method and parameters needed for coarse device state survive.
    /// Unknown messages keep their method but discard their payload.
    private static func sanitized(
        method: String,
        parameters: AnySendableJSON
    ) -> CodexMicroCommunityMessage {
        if method == CodexMicroCommunityProtocol.threadStatusMethod {
            return CodexMicroCommunityMessage(method: method, parameters: parameters)
        }
        return CodexMicroCommunityMessage(method: method, parameters: .null)
    }
}

public enum CodexMicroThreadStatusDecoder {
    public static func snapshot(
        from message: CodexMicroCommunityMessage,
        generation: UInt32,
        previous: CodexMicroSnapshot? = nil
    ) throws -> CodexMicroSnapshot? {
        guard message.method == CodexMicroCommunityProtocol.threadStatusMethod else { return nil }
        guard case .array(let entries) = message.parameters else {
            throw CodexMicroCommunityProtocolError.invalidMessage
        }
        guard !entries.isEmpty, entries.count <= CodexMicroSnapshot.slotCount else {
            throw CodexMicroCommunityProtocolError.incompleteSnapshot(entries.count)
        }

        var slots = previous?.slots
            ?? Array(repeating: CodexMicroSlotState.unassigned, count: CodexMicroSnapshot.slotCount)
        var selectedSlot = previous?.selectedSlot
        var updatedSlots = Set<Int>()
        var selectedSlotInMessage: Int?
        for entry in entries {
            guard case .object(let fields) = entry,
                  let index = fields["id"]?.integer else {
                throw CodexMicroCommunityProtocolError.invalidMessage
            }
            guard slots.indices.contains(index) else {
                throw CodexMicroCommunityProtocolError.invalidSlot(index)
            }
            guard updatedSlots.insert(index).inserted else {
                throw CodexMicroCommunityProtocolError.duplicateSlot(index)
            }
            guard let colorValue = fields["c"]?.integer,
                  colorValue >= 0, colorValue <= 0xffffff,
                  let enabledOrLegacyEffect = fields["e"]?.integer else {
                throw CodexMicroCommunityProtocolError.invalidMessage
            }
            let color = UInt32(colorValue)

            // Current Desktop builds use `e` for enabled/selected (0/1/4)
            // and `m` for the visual effect. Older community captures used
            // `b` for brightness and overloaded `e` as the effect. Presence
            // of `m`, or absence of `b`, distinguishes the current schema.
            let usesCurrentSchema = fields["m"] != nil || fields["b"] == nil
            if usesCurrentSchema {
                guard fields["m"] == nil || fields["m"]?.integer != nil else {
                    throw CodexMicroCommunityProtocolError.invalidMessage
                }
                guard enabledOrLegacyEffect == 0
                        || enabledOrLegacyEffect == 1
                        || enabledOrLegacyEffect == 4 else {
                    throw CodexMicroCommunityProtocolError.invalidEffect(enabledOrLegacyEffect)
                }
                slots[index] = try currentState(color: color, enabled: enabledOrLegacyEffect)
                /* Current Desktop reports are incremental. A selected slot can
                 * therefore receive an ordinary enabled update (`e = 1`)
                 * between selected updates (`e = 4`). Treating that partial
                 * update as an explicit deselection makes every selected-key
                 * breathe flicker back to steady. Only an unassignment, a new
                 * selected slot, or a complete six-slot snapshot can clear
                 * the retained selection. */
                if selectedSlot == index, slots[index] == .unassigned {
                    selectedSlot = nil
                }
                if enabledOrLegacyEffect == 4 {
                    guard selectedSlotInMessage == nil else {
                        throw CodexMicroCommunityProtocolError.invalidEffect(enabledOrLegacyEffect)
                    }
                    selectedSlotInMessage = index
                    selectedSlot = index
                }
            } else {
                guard let brightness = fields["b"]?.double,
                      brightness >= 0, brightness <= 1 else {
                    throw CodexMicroCommunityProtocolError.invalidBrightness
                }
                slots[index] = try legacyState(
                    color: color,
                    brightness: brightness,
                    effect: enabledOrLegacyEffect
                )
                if selectedSlot == index, slots[index] == .unassigned {
                    selectedSlot = nil
                }
                if enabledOrLegacyEffect == 4, brightness > 0 {
                    guard selectedSlotInMessage == nil else {
                        throw CodexMicroCommunityProtocolError.invalidEffect(enabledOrLegacyEffect)
                    }
                    selectedSlotInMessage = index
                    selectedSlot = index
                } else if enabledOrLegacyEffect != 0 && enabledOrLegacyEffect != 1 {
                    throw CodexMicroCommunityProtocolError.invalidEffect(enabledOrLegacyEffect)
                }
            }
        }

        /* Current Desktop full snapshots are authoritative for slot state,
         * but not reliably for focus: some selected tasks are emitted with
         * e=1 for every entry and never produce e=4. Retain the last explicit
         * selection until that slot is unassigned or another e=4 arrives.
         * Treating "six entries without e=4" as deselection caused selected
         * breathing to disappear and reappear with otherwise identical state. */

        return try CodexMicroSnapshot(
            generation: generation,
            slots: slots,
            selectedSlot: selectedSlot
        )
    }

    private static func currentState(color: UInt32, enabled: Int) throws -> CodexMicroSlotState {
        if enabled == 0 || color == 0 { return .unassigned }
        return try state(for: color)
    }

    private static func legacyState(
        color: UInt32,
        brightness: Double,
        effect: Int
    ) throws -> CodexMicroSlotState {
        if brightness == 0 || effect == 0 {
            guard color == 0 else {
                throw CodexMicroCommunityProtocolError.invalidBrightness
            }
            return .unassigned
        }
        return try state(for: color)
    }

    private static func state(for color: UInt32) throws -> CodexMicroSlotState {
        switch color {
        case CodexMicroCommunityProtocol.idleColor: return .idle
        case CodexMicroCommunityProtocol.thinkingColor: return .thinking
        case CodexMicroCommunityProtocol.completeColor: return .complete
        case CodexMicroCommunityProtocol.requiresInputColor: return .requiresInput
        case CodexMicroCommunityProtocol.errorColor: return .error
        default: throw CodexMicroCommunityProtocolError.invalidColor(color)
        }
    }
}
