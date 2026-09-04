import AgentLightCore
import Foundation

/// Encodes compact Bluetooth lighting frames over the Num Lock and Scroll Lock
/// LED bits. Logical bit 0 is Num Lock; logical bit 1 becomes Scroll Lock.
public enum BluetoothLEDWireCodec {
    public static let wakeSymbols: [UInt8] = [0, 3]
    public static let markerSymbols: [UInt8] = [0, 3, 1, 2]

    public static func dataSymbols(_ bytes: [UInt8]) -> [UInt8] {
        var clock: UInt8 = markerSymbols.last! >> 1
        var symbols: [UInt8] = []
        symbols.reserveCapacity(bytes.count * 8)
        for byte in bytes {
            for shift in stride(from: 7, through: 0, by: -1) {
                clock ^= 1
                let data = (byte >> UInt8(shift)) & 1
                symbols.append(data | (clock << 1))
            }
        }
        return symbols
    }

    public static func ledMask(symbol: UInt8, capsLockOn: Bool) -> UInt8 {
        let numLock = symbol & 1
        let scrollLock = (symbol & 2) << 1
        return numLock | scrollLock | (capsLockOn ? 0x02 : 0)
    }
}

/// Timing shared by the host-side sender and the enhanced firmware's dynamic
/// RF polling profile. The wake interval must remain above the ordinary
/// 200 ms poll, while data symbols only need to clear the stock 30 ms fast poll.
public enum BluetoothLEDWireTiming {
    // The stock RF status path can take slightly longer than its nominal
    // 200 ms cadence to expose a new LED level. Hold both bootstrap levels for
    // the same 450 ms used by Agent Wire LONG WAKE so a cold receiver cannot
    // miss the transition and remain on its slow sampler.
    public static let wakeInterval: TimeInterval = 0.450
    // Once the receiver is warm it polls every 30 ms. A 35 ms symbol left only
    // 5 ms for BLE/nRF and task-scheduling jitter, so one missed clock edge
    // invalidated the complete CRC frame. Sixty milliseconds guarantees two
    // nominal fast polls per marker/data level without changing framing.
    public static let markerInterval: TimeInterval = 0.060
    public static let dataInterval: TimeInterval = 0.060

    public static func transmissionDuration(byteCount: Int) -> TimeInterval {
        let wake = Double(BluetoothLEDWireCodec.wakeSymbols.count) * wakeInterval
        let marker = Double(BluetoothLEDWireCodec.markerSymbols.count) * markerInterval
        guard byteCount > 0 else { return wake + marker }
        // The receiver needs spacing between symbols, not after the final bit.
        return wake + marker + Double(byteCount * 8 - 1) * dataInterval
    }
}

public enum BluetoothAgentKeyUsage {
    // Keep these within the stock BLE descriptor's Usage Maximum (0xA4).
    public static let base: UInt8 = 0x87
    public static let activeAcknowledgment: UInt8 = 0x97
    public static let disableAcknowledgment: UInt8 = 0x98
    public static let revision3ActiveAcknowledgment: UInt8 = 0x99
    public static let revision4ActiveAcknowledgment: UInt8 = 0x9A
    public static let revision5ActiveAcknowledgment: UInt8 = 0x9B
    public static let keyPathProbe: UInt8 = 0x9C
    public static let diagnosticBase: UInt8 = 0x9D
    public static let diagnosticLast: UInt8 = 0xA4

    public static func slots(in report: [UInt8]) -> Set<Int> {
        Set(report.compactMap { usage in
            // Legacy v2 battery digits start at 0x8D. Keys 7–0 must use a
            // future framed event, never extend this raw usage range.
            guard (base...(base + UInt8(CodexMicroSnapshot.slotCount - 1))).contains(usage) else {
                return nil
            }
            return Int(usage - base)
        })
    }

    public static func acknowledgment(in report: [UInt8]) -> Bool? {
        if report.contains(revision5ActiveAcknowledgment) { return true }
        if report.contains(revision4ActiveAcknowledgment) { return true }
        if report.contains(revision3ActiveAcknowledgment) { return true }
        if report.contains(activeAcknowledgment) { return true }
        if report.contains(disableAcknowledgment) { return false }
        return nil
    }

    public static func diagnosticCode(in report: [UInt8]) -> UInt8? {
        report.first(where: { (diagnosticBase...diagnosticLast).contains($0) })
            .map { $0 - diagnosticBase }
    }

    public static func diagnosticDescription(code: UInt8) -> String {
        switch code {
        case 0: "unsynced"
        case 1: "metadata-empty"
        case 2: "slot-feature-missing"
        case 3: "status-bar-feature-missing"
        case 4: "synced-all-off"
        case 5: "synced-working"
        case 6: "synced-waiting-or-attention"
        case 7: "synced-event"
        default: "invalid"
        }
    }
}

/// Suppresses a second rising edge that cannot represent another deliberate
/// 500 ms long press. BLE report interleaving can briefly release and then
/// re-expose the same inert usage; forwarding both edges makes Codex focus and
/// immediately toggle away again. Keep this below the firmware hold threshold:
/// it rejects one duplicated event but still permits a later deliberate hold.
/// The transport resets the history whenever its input monitor is reset.
struct BluetoothAgentKeyDebouncer: Sendable {
    static let duplicateWindow: TimeInterval = 0.400
    private var lastAcceptedAt = [TimeInterval](
        repeating: -.infinity,
        count: PhysicalAgentKeySnapshot.keyCount
    )

    mutating func shouldAccept(slot: Int, at timestamp: TimeInterval) -> Bool {
        guard lastAcceptedAt.indices.contains(slot) else { return false }
        guard timestamp - lastAcceptedAt[slot] >= Self.duplicateWindow else {
            return false
        }
        lastAcceptedAt[slot] = timestamp
        return true
    }
}

public struct NuPhyBatteryState: Equatable, Sendable {
    public let percent: Int
    public let isCharging: Bool

    public init(percent: Int, isCharging: Bool) {
        self.percent = min(100, max(0, percent))
        self.isCharging = isCharging
    }
}

/// Battery telemetry follows an active ACK as four separate, released key
/// usages: hundreds, tens, ones, then charging (0/1). The digit range is made
/// from ANSI-inert international/language usages inside the stock 0xA4 limit.
public struct BluetoothBatteryTelemetryDecoder: Sendable {
    public static let digitBase: UInt8 = 0x8d
    private var digits: [Int] = []

    public init() {}

    public mutating func ingest(_ report: [UInt8]) -> NuPhyBatteryState? {
        if report.contains(BluetoothAgentKeyUsage.activeAcknowledgment) ||
            report.contains(BluetoothAgentKeyUsage.revision3ActiveAcknowledgment) ||
            report.contains(BluetoothAgentKeyUsage.revision4ActiveAcknowledgment) ||
            report.contains(BluetoothAgentKeyUsage.revision5ActiveAcknowledgment) {
            digits.removeAll(keepingCapacity: true)
            return nil
        }
        guard !digits.isEmpty || awaitingFirstDigit,
              let usage = report.first(where: {
                  (Self.digitBase...(Self.digitBase + 9)).contains($0)
              }) else { return nil }
        digits.append(Int(usage - Self.digitBase))
        awaitingFirstDigit = false
        guard digits.count == 4 else { return nil }
        defer {
            digits.removeAll(keepingCapacity: true)
            awaitingFirstDigit = false
        }
        let percent = digits[0] * 100 + digits[1] * 10 + digits[2]
        guard percent <= 100, digits[3] <= 1 else { return nil }
        return NuPhyBatteryState(percent: percent, isCharging: digits[3] == 1)
    }

    private var awaitingFirstDigit = false

    public mutating func observeAcknowledgment(_ report: [UInt8]) {
        if report.contains(BluetoothAgentKeyUsage.activeAcknowledgment) ||
            report.contains(BluetoothAgentKeyUsage.revision3ActiveAcknowledgment) ||
            report.contains(BluetoothAgentKeyUsage.revision4ActiveAcknowledgment) ||
            report.contains(BluetoothAgentKeyUsage.revision5ActiveAcknowledgment) {
            digits.removeAll(keepingCapacity: true)
            awaitingFirstDigit = true
        }
    }
}
