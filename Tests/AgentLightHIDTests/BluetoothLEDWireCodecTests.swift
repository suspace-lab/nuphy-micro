import Testing
@testable import AgentLightHID

@Test("Bluetooth v2 battery digits never decode as extended Agent Keys")
func bluetoothAgentKeyDoesNotConsumeBatteryDigits() {
    let usages = (0..<6).map { BluetoothAgentKeyUsage.base + UInt8($0) }
    #expect(BluetoothAgentKeyUsage.slots(in: usages) == Set(0..<6))
    for digit in UInt8(0)...9 {
        #expect(BluetoothAgentKeyUsage.slots(in: [
            BluetoothBatteryTelemetryDecoder.digitBase + digit,
        ]).isEmpty)
    }
}

@Test("firmware Agent-state diagnostic usages decode all internal states")
func agentStateDiagnosticUsages() {
    for code in UInt8(0)...7 {
        let report = [UInt8(0), BluetoothAgentKeyUsage.diagnosticBase + code]
        #expect(BluetoothAgentKeyUsage.diagnosticCode(in: report) == code)
        #expect(BluetoothAgentKeyUsage.diagnosticDescription(code: code) != "invalid")
    }
    #expect(BluetoothAgentKeyUsage.diagnosticCode(in: [0, 1, 2]) == nil)
}

@Test("Bluetooth LED wire encoding toggles its clock on every data bit")
func bluetoothWireClock() {
    let symbols = BluetoothLEDWireCodec.dataSymbols([0xA5, 0x5A])
    #expect(symbols.count == 16)
    for index in 1..<symbols.count {
        #expect((symbols[index] & 2) != (symbols[index - 1] & 2))
    }
}

@Test("Bluetooth LED wire encoding always preserves Caps Lock")
func bluetoothWirePreservesCapsLock() {
    for symbol in UInt8(0)...UInt8(3) {
        #expect(BluetoothLEDWireCodec.ledMask(symbol: symbol, capsLockOn: true) & 0x02 != 0)
        #expect(BluetoothLEDWireCodec.ledMask(symbol: symbol, capsLockOn: false) & 0x02 == 0)
    }
}

@Test("Bluetooth enhanced frames hold every level across the RF poll window")
func bluetoothWireTiming() {
    let snapshotDuration = BluetoothLEDWireTiming.transmissionDuration(byteCount: 5)
    let configurationDuration = BluetoothLEDWireTiming.transmissionDuration(byteCount: 4)
    #expect(snapshotDuration < 3.6)
    #expect(configurationDuration < 3.1)
    #expect(BluetoothLEDWireTiming.wakeInterval >= 0.45)
    #expect(BluetoothLEDWireTiming.markerInterval >= 0.06)
    #expect(BluetoothLEDWireTiming.dataInterval >= 0.06)
    #expect(BluetoothLEDWireTiming.dataInterval > 0.030)
}

@Test("Bluetooth Agent Key decoding ignores every ordinary keyboard usage")
func bluetoothAgentKeyUsages() {
    #expect(BluetoothAgentKeyUsage.slots(in: [0x00, 0x04, 0x68, 0xA4]).isEmpty)
    #expect(BluetoothAgentKeyUsage.slots(in: [0x87, 0x89, 0x8C]) == Set([0, 2, 5]))
    #expect(BluetoothAgentKeyUsage.slots(in: [0x87, 0x87]) == Set([0]))
    #expect(BluetoothAgentKeyUsage.acknowledgment(in: [0x97]) == true)
    #expect(BluetoothAgentKeyUsage.acknowledgment(in: [0x98]) == false)
    #expect(BluetoothAgentKeyUsage.acknowledgment(in: [0x99]) == true)
    #expect(BluetoothAgentKeyUsage.acknowledgment(in: [0x9A]) == true)
    #expect(BluetoothAgentKeyUsage.acknowledgment(in: [0x9B]) == true)
    #expect(BluetoothAgentKeyUsage.acknowledgment(in: [0x04]) == nil)
}

@Test("Bluetooth Agent Key duplicate edges are suppressed within one long press")
func bluetoothAgentKeyDuplicateDebounce() {
    var debouncer = BluetoothAgentKeyDebouncer()
    let first = debouncer.shouldAccept(slot: 0, at: 10.000)
    let duplicate = debouncer.shouldAccept(slot: 0, at: 10.089)
    let otherSlot = debouncer.shouldAccept(slot: 1, at: 10.100)
    let later = debouncer.shouldAccept(slot: 0, at: 10.500)
    let tenthSlot = debouncer.shouldAccept(slot: 9, at: 10.100)
    let invalid = debouncer.shouldAccept(slot: 10, at: 11.000)
    #expect(first)
    #expect(!duplicate)
    #expect(otherSlot)
    #expect(tenthSlot)
    #expect(later)
    #expect(!invalid)
}

@Test("Bluetooth telemetry reassembles exact battery and charging state after active ACK")
func bluetoothBatteryTelemetry() {
    var decoder = BluetoothBatteryTelemetryDecoder()
    decoder.observeAcknowledgment([BluetoothAgentKeyUsage.activeAcknowledgment])
    #expect(decoder.ingest([BluetoothAgentKeyUsage.activeAcknowledgment]) == nil)
    for digit in [0, 7, 3] {
        #expect(decoder.ingest([BluetoothBatteryTelemetryDecoder.digitBase + UInt8(digit)]) == nil)
        #expect(decoder.ingest([0]) == nil)
    }
    #expect(decoder.ingest([BluetoothBatteryTelemetryDecoder.digitBase + 1]) == .init(
        percent: 73,
        isCharging: true
    ))
}
