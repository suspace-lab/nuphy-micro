import Testing
@testable import AgentLightCore

@Test("compact Bluetooth snapshots preserve six slots and feature flags")
func bluetoothSnapshotRoundTrip() throws {
    let snapshot = try CodexMicroSnapshot(
        generation: 42,
        slots: [.unassigned, .idle, .thinking, .complete, .requiresInput, .error],
        selectedSlot: 4
    )
    let frame = try BluetoothLightingFrame.snapshot(
        snapshot,
        features: [.slotLights, .statusBar, .taskSwitching],
        sequence: 15
    )
    #expect(frame.encode().count == 5)
    #expect(try BluetoothLightingFrame.decode(frame.encode()) == frame)
    let unassignedSelection = try CodexMicroSnapshot(
        generation: 43,
        slots: [.unassigned, .idle, .thinking, .complete, .requiresInput, .error],
        selectedSlot: 0
    )
    #expect(throws: CodexMicroStateError.invalidSelectedSlot(0)) {
        try BluetoothLightingFrame.snapshot(
            unassignedSelection,
            features: [.slotLights],
            sequence: 0
        )
    }
}

@Test("compact Bluetooth configuration and disable frames are bounded")
func bluetoothControlFrames() throws {
    let configuration = try BluetoothLightingFrame.configuration(
        triggerKeyPosition: 90,
        sequence: 2
    )
    #expect(configuration.kind == .brightnessConfiguration)
    #expect(configuration.brightnessLevel == 15)
    #expect(configuration.encode().count == 4)
    #expect(try BluetoothLightingFrame.decode(configuration.encode()) == configuration)

    let dimmed = try BluetoothLightingFrame.configuration(
        triggerKeyPosition: nil,
        brightnessLevel: 9,
        sequence: 3
    )
    #expect(dimmed.encode().count == 4)
    #expect(try BluetoothLightingFrame.decode(dimmed.encode()) == dimmed)

    let off = try BluetoothLightingFrame.configuration(
        triggerKeyPosition: nil,
        brightnessLevel: 0,
        sequence: 5
    )
    #expect(try BluetoothLightingFrame.decode(off.encode()) == off)

    let restoredDefault = try BluetoothLightingFrame.configuration(
        triggerKeyPosition: nil,
        brightnessLevel: 15,
        sequence: 6
    )
    #expect(restoredDefault.kind == .brightnessConfiguration)
    #expect(try BluetoothLightingFrame.decode(restoredDefault.encode()) == restoredDefault)

    let disable = try BluetoothLightingFrame.disable(sequence: 4)
    #expect(disable.encode().count == 2)
    #expect(try BluetoothLightingFrame.decode(disable.encode()) == disable)

    #expect(throws: BluetoothLightingProtocolError.invalidTriggerPosition(19)) {
        try BluetoothLightingFrame.configuration(triggerKeyPosition: 19, sequence: 0)
    }
}

@Test("compact Bluetooth frames reject corruption and unknown kinds")
func bluetoothFramesRejectCorruption() throws {
    var bytes = try BluetoothLightingFrame.disable(sequence: 4).encode()
    bytes[1] ^= 1
    #expect(throws: BluetoothLightingProtocolError.invalidChecksum) {
        try BluetoothLightingFrame.decode(bytes)
    }

    let invalidBrightness = [UInt8((2 << 2) | 3), 0xff, 16, 0]
    var corrected = invalidBrightness
    corrected[3] = LightingPacketV2.checksum(corrected.dropLast())
    #expect(throws: LightingProtocolV2Error.invalidBrightnessLevel(16)) {
        try BluetoothLightingFrame.decode(corrected)
    }
}

@Test("USB and Bluetooth snapshots preserve the same six-state semantic payload")
func usbAndBluetoothSnapshotParity() throws {
    let snapshot = try CodexMicroSnapshot(
        generation: 99,
        slots: [.unassigned, .idle, .thinking, .complete, .requiresInput, .error],
        selectedSlot: 3
    )
    let features: LightingFeatureFlags = [.slotLights, .statusBar, .taskSwitching]
    let usb = try LightingPacketV2.snapshot(
        snapshot,
        features: features,
        activeKeyCount: 6
    )
    let bluetooth = try BluetoothLightingFrame.snapshot(
        snapshot,
        features: features,
        sequence: 4
    )
    let decodedUSB = try LightingPacketV2.decode(usb.encode())
    let decodedBluetooth = try BluetoothLightingFrame.decode(bluetooth.encode())
    #expect(decodedUSB.slots == decodedBluetooth.slots)
    #expect(decodedUSB.selectedSlot == decodedBluetooth.selectedSlot)
    #expect(decodedUSB.aggregateState == snapshot.aggregateStatus)
    #expect(decodedBluetooth.features == features)
}
