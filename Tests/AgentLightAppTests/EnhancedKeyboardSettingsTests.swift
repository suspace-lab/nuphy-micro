import AgentLightCore
import AgentLightHID
import Testing
@testable import AgentLightApp

@Test("app shutdown releases takeover without forgetting the user's enabled preference")
func enhancedKeyboardShutdownPreferencePolicy() {
    #expect(EnhancedKeyboardDisableReason.user.persistsDisabledPreference)
    #expect(!EnhancedKeyboardDisableReason.appShutdown.persistsDisabledPreference)
}

@Test("enhanced trigger choices are valid distinct non-number physical positions")
func enhancedTriggerPositions() {
    let modifiers = [UInt16(54), 55, 56, 57, 58, 59, 60, 61]
        .compactMap(EnhancedTriggerKey.recorded(macVirtualKeyCode:))
    let positions = modifiers.compactMap(\.physicalPosition)
    #expect(positions.allSatisfy { $0 <= 107 })
    #expect(positions.allSatisfy { !(19...24).contains($0) })
    #expect(EnhancedTriggerKey.recorded(macVirtualKeyCode: 18) == nil)
    #expect(EnhancedTriggerKey.recorded(macVirtualKeyCode: 55) == .leftCommand)
    #expect(EnhancedTriggerKey.none.physicalPosition == nil)
}

@Test("Codex brightness scales lighting without overwriting the user's setting")
func enhancedBrightnessOwnership() {
    var brightness = EnhancedBrightnessControl(userPercent: 70)
    #expect(brightness.userPercent == 70)
    #expect(brightness.effectivePercent == 70)

    brightness.setCodexPercent(60)
    #expect(brightness.userPercent == 70)
    #expect(brightness.codexPercent == 60)
    #expect(brightness.effectivePercent == 42)
    #expect(brightness.protocolLevel == 6)

    brightness.setCodexPercent(0)
    #expect(brightness.userPercent == 70)
    #expect(brightness.effectivePercent == 0)
    #expect(brightness.effectiveProtocolLevel == 0)
    #expect(brightness.protocolLevel == 0)
    #expect(brightness.userProtocolLevel == 11)
    #expect(brightness.protocolLevel(keepingActiveSlotsVisible: true) == 11)
    #expect(brightness.protocolLevel(keepingActiveSlotsVisible: false) == 0)

    brightness.resetCodexScale()
    #expect(brightness.userPercent == 70)
    #expect(brightness.effectivePercent == 70)
}

@Test("active USB tasks and Bluetooth v2 remain visible during Codex auto-dim")
func enhancedBrightnessPreservesVisibleTasksAcrossTransports() throws {
    var brightness = EnhancedBrightnessControl(userPercent: 70)
    brightness.setCodexPercent(0)
    let snapshot = try CodexMicroSnapshot(
        generation: 1,
        slots: [.thinking, .idle, .unassigned, .unassigned, .unassigned, .unassigned],
        selectedSlot: 0
    )
    let usbLevel = brightness.protocolLevel(keepingActiveSlotsVisible: true)
    let bluetoothLevel = brightness.userProtocolLevel
    let usb = try LightingPacketV2.snapshot(
        snapshot,
        features: [.slotLights, .statusBar],
        brightnessLevel: usbLevel,
        activeKeyCount: 2
    )
    let v2 = try AgentWireV2Encoder.encodeConfiguration(
        activeKeyCount: 2,
        features: [.slotLights, .statusBar],
        brightnessLevel: bluetoothLevel
    )

    #expect(usbLevel == 11)
    #expect(bluetoothLevel == 11)
    #expect(try LightingPacketV2.decode(usb.encode()).brightnessLevel == 11)
    #expect(try AgentWireV2Encoder.decode(v2) == .configuration(
        try AgentWireV2Configuration(
            activeKeyCount: 2,
            features: [.slotLights, .statusBar],
            brightnessLevel: 11
        )
    ))
}

@Test("a live all-empty Codex remapping window preserves the assigned snapshot")
func codexMicroEmptyRemappingWindowPolicy() throws {
    let previous = try CodexMicroSnapshot(
        generation: 1,
        slots: [.thinking, .idle, .unassigned, .unassigned, .unassigned, .unassigned],
        selectedSlot: 0
    )
    let empty = try CodexMicroSnapshot(
        generation: 2,
        slots: Array(repeating: .unassigned, count: CodexMicroSnapshot.slotCount)
    )
    let partialClear = try CodexMicroSnapshot(
        generation: 3,
        slots: [.thinking, .unassigned, .unassigned, .unassigned, .unassigned, .unassigned],
        selectedSlot: 0
    )

    #expect(codexMicroShouldPreserveAssignedSnapshot(
        previous: previous, previousIsReplay: false,
        incoming: empty, isReplay: false
    ))
    #expect(!codexMicroShouldPreserveAssignedSnapshot(
        previous: previous, previousIsReplay: false,
        incoming: partialClear, isReplay: false
    ))
    #expect(!codexMicroShouldPreserveAssignedSnapshot(
        previous: previous, previousIsReplay: false,
        incoming: empty, isReplay: true
    ))
    #expect(!codexMicroShouldPreserveAssignedSnapshot(
        previous: empty, previousIsReplay: false,
        incoming: empty, isReplay: false
    ))
    #expect(!codexMicroShouldPreserveAssignedSnapshot(
        previous: previous, previousIsReplay: true,
        incoming: empty, isReplay: false
    ))
}

@Test("a committed v2 snapshot also proves its configuration")
func v2SnapshotReceiptSubsumesConfiguration() {
    #expect(agentWireV2CommitReceiptSubsumesConfiguration(6))
    #expect(!agentWireV2CommitReceiptSubsumesConfiguration(8))
}

@Test("a newer Bluetooth update invalidates a snapshot waiting behind configuration")
func bluetoothUpdateRevisionInvalidatesStaleSnapshot() {
    var revisions = BluetoothEnhancedUpdateRevisions()
    let dimmedIdle = revisions.enqueue()
    #expect(revisions.isCurrent(dimmedIdle))

    let active = revisions.enqueue()
    #expect(!revisions.isCurrent(dimmedIdle))
    #expect(revisions.isCurrent(active))
}
