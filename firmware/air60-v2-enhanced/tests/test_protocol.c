/* SPDX-License-Identifier: GPL-2.0-or-later */
#include "nuphybar_protocol.h"
#include "nuphybar_ble.h"
#include "agent_light_transport.h"

#include <assert.h>
#include <stdio.h>
#include <string.h>

static void set_u32(uint8_t *bytes, uint32_t value) {
    bytes[0] = (uint8_t)value;
    bytes[1] = (uint8_t)(value >> 8);
    bytes[2] = (uint8_t)(value >> 16);
    bytes[3] = (uint8_t)(value >> 24);
}

static void snapshot(uint8_t *packet, uint32_t generation) {
    memset(packet, 0, NUPHYBAR_PACKET_SIZE);
    packet[0] = 0xA5;
    packet[1] = NUPHYBAR_VERSION;
    packet[2] = 1;
    packet[3] = NUPHYBAR_FEATURE_ENABLED | NUPHYBAR_FEATURE_SLOT_LIGHTS |
                NUPHYBAR_FEATURE_STATUS_BAR | NUPHYBAR_FEATURE_TASK_SWITCHING;
    set_u32(&packet[4], generation);
    packet[8] = 2;
    packet[9] = NUPHYBAR_ERROR;
    uint32_t packed = NUPHYBAR_IDLE | (NUPHYBAR_THINKING << 3) |
        (NUPHYBAR_COMPLETE << 6) | (NUPHYBAR_REQUIRES_INPUT << 9) |
        (NUPHYBAR_ERROR << 12);
    packet[10] = (uint8_t)packed;
    packet[11] = (uint8_t)(packed >> 8);
    packet[12] = (uint8_t)(packed >> 16);
    packet[13] = 5;
    packet[14] = 90;
    packet[15] = nuphybar_crc8(packet, 15);
}

static uint8_t raw_symbol(uint8_t symbol) {
    return (symbol & 1) | ((symbol & 2) << 1);
}

static void ble_frame(
    nuphybar_ble_receiver_t *receiver,
    nuphybar_state_t *state,
    const uint8_t *bytes,
    uint8_t length,
    uint32_t *now) {
    static const uint8_t prefix[] = {0, 3, 0, 3, 1, 2};
    for (uint8_t i = 0; i < sizeof(prefix); i++) {
        *now += i < 2 ? 240 : 45;
        nuphybar_ble_observe(receiver, state, raw_symbol(prefix[i]), *now);
    }
    uint8_t clock = 1;
    for (uint8_t byte = 0; byte < length; byte++) {
        for (int8_t bit = 7; bit >= 0; bit--) {
            clock ^= 1;
            uint8_t symbol = (uint8_t)((((bytes[byte] >> bit) & 1)) | (clock << 1));
            *now += 35;
            nuphybar_ble_observe(receiver, state, raw_symbol(symbol), *now);
        }
    }
}

static uint8_t compact_snapshot(uint8_t *frame, uint8_t sequence) {
    const uint8_t states[NUPHYBAR_SLOT_COUNT] = {
        NUPHYBAR_IDLE, NUPHYBAR_THINKING, NUPHYBAR_COMPLETE,
        NUPHYBAR_REQUIRES_INPUT, NUPHYBAR_ERROR, NUPHYBAR_UNASSIGNED,
    };
    uint32_t payload = 0;
    for (uint8_t index = 0; index < NUPHYBAR_SLOT_COUNT; index++)
        payload |= (uint32_t)states[index] << (index * 3u);
    payload |= (2u << 18) | (1u << 21) | (1u << 22) | (1u << 23);
    frame[0] = (uint8_t)((sequence << 4) | (NUPHYBAR_VERSION << 2));
    frame[1] = (uint8_t)payload;
    frame[2] = (uint8_t)(payload >> 8);
    frame[3] = (uint8_t)(payload >> 16);
    frame[4] = nuphybar_crc8(frame, 4);
    return 5;
}

static uint8_t compact_snapshot_with_states(
    uint8_t *frame,
    uint8_t sequence,
    const uint8_t states[NUPHYBAR_SLOT_COUNT],
    uint8_t selected) {
    uint32_t payload = (uint32_t)(selected == 0xFFu ? 7u : selected) << 18;
    for (uint8_t index = 0; index < NUPHYBAR_SLOT_COUNT; index++)
        payload |= (uint32_t)states[index] << (index * 3u);
    payload |= (1u << 21) | (1u << 22) | (1u << 23);
    frame[0] = (uint8_t)((sequence << 4) | (NUPHYBAR_VERSION << 2));
    frame[1] = (uint8_t)payload;
    frame[2] = (uint8_t)(payload >> 8);
    frame[3] = (uint8_t)(payload >> 16);
    frame[4] = nuphybar_crc8(frame, 4);
    return 5;
}

int main(void) {
    nuphybar_selection_transition_t transition;
    nuphybar_selection_transition_reset(&transition);
    assert(nuphybar_selected_brightness(0u) == 255u);
    assert(nuphybar_selected_brightness(1500u) == NUPHYBAR_SELECTED_BREATHE_MINIMUM);
    assert(nuphybar_selected_brightness(3000u) == 255u);

    /* Selecting the first key has no outgoing fade. Moving selection captures
     * the old key's exact breathe level and restores it monotonically to full
     * brightness over 400 ms. */
    nuphybar_selection_transition_update(
        &transition, AGENT_LIGHT_SELECTED_NONE, 1u, 0u);
    assert(!transition.active);
    assert(nuphybar_slot_animation_brightness(&transition, 1u, 1u, 0u) == 255u);
    assert(nuphybar_slot_animation_brightness(&transition, 1u, 1u, 1500u) == 32u);
    nuphybar_selection_transition_update(&transition, 1u, 2u, 1500u);
    assert(nuphybar_slot_is_releasing(&transition, 1u, 1500u));
    assert(nuphybar_slot_animation_brightness(&transition, 2u, 1u, 1500u) == 32u);
    assert(nuphybar_slot_animation_brightness(&transition, 2u, 1u, 1700u) == 143u);
    assert(nuphybar_slot_animation_brightness(&transition, 2u, 1u, 1899u) == 254u);
    assert(nuphybar_slot_animation_brightness(&transition, 2u, 1u, 1900u) == 255u);
    assert(!nuphybar_slot_is_releasing(&transition, 1u, 1900u));
    assert(nuphybar_slot_animation_brightness(&transition, 2u, 2u, 1500u) == 255u);
    assert(nuphybar_slot_animation_brightness(&transition, 2u, 2u, 3000u) == 32u);

    /* A rapid second switch replaces the outgoing key deterministically; the
     * abandoned fade returns to steady rather than leaking another animation. */
    nuphybar_selection_transition_update(&transition, 2u, 3u, 1600u);
    assert(transition.outgoing_slot == 2u);
    assert(!nuphybar_slot_is_releasing(&transition, 1u, 1600u));
    assert(nuphybar_slot_is_releasing(&transition, 2u, 1600u));
    assert(nuphybar_slot_animation_brightness(&transition, 3u, 3u, 1600u) == 255u);

    /* Unsigned elapsed-time arithmetic keeps both animations correct when the
     * 32-bit keyboard timer wraps. */
    nuphybar_selection_transition_reset(&transition);
    nuphybar_selection_transition_update(
        &transition, AGENT_LIGHT_SELECTED_NONE, 0u, UINT32_MAX - 99u);
    assert(nuphybar_slot_animation_brightness(&transition, 0u, 0u, 100u) ==
        nuphybar_selected_brightness(200u));
    nuphybar_selection_transition_update(&transition, 0u, 1u, 100u);
    assert(nuphybar_slot_animation_brightness(&transition, 1u, 1u, 100u) == 255u);
    assert(nuphybar_slot_animation_brightness(&transition, 1u, 0u, 500u) == 255u);

    nuphybar_state_t selection_state;
    nuphybar_state_init(&selection_state);
    uint8_t selection_packet[NUPHYBAR_PACKET_SIZE];
    uint8_t selection_ack[NUPHYBAR_PACKET_SIZE];
    snapshot(selection_packet, 1u);
    assert(nuphybar_receive(
        &selection_state, selection_packet, 0u, selection_ack) ==
        NUPHYBAR_PACKET_ACCEPTED);
    selection_packet[8] = 1u;
    set_u32(&selection_packet[4], 2u);
    selection_packet[15] = nuphybar_crc8(selection_packet, 15);
    assert(nuphybar_receive(
        &selection_state, selection_packet, 1500u, selection_ack) ==
        NUPHYBAR_PACKET_ACCEPTED);
    nuphybar_rgb_t selection_color;
    assert(nuphybar_slot_color(
        &selection_state, 2u, 1500u, &selection_color));
    uint8_t release_start = nuphybar_selected_brightness(1500u);
    assert(selection_color.green == (uint8_t)((255u * release_start) / 255u));
    assert(selection_color.green == release_start);
    assert(nuphybar_slot_color(
        &selection_state, 2u, 1900u, &selection_color));
    assert(selection_color.green == 255u);
    assert(nuphybar_slot_color(
        &selection_state, 1u, 1500u, &selection_color));
    assert(selection_color.red == 48u);
    assert(selection_color.green == 79u);
    assert(selection_color.blue == 255u);

    /* Retired transport compatibility cases are replaced by test_wire_v3. */
    nuphybar_state_t state;
    nuphybar_state_init(&state);
    assert(state.mode == NUPHYBAR_ORDINARY);

    nuphybar_ble_receiver_t ble;
    nuphybar_ble_init(&ble);
    uint32_t ble_now = 100;
    assert(nuphybar_ble_poll_interval(&ble, ble_now) == 200);
    nuphybar_ble_observe(&ble, &state, raw_symbol(0), ble_now);
    ble_now += 240;
    nuphybar_ble_observe(&ble, &state, raw_symbol(3), ble_now);
    assert(nuphybar_ble_poll_interval(&ble, ble_now) == 30);
    assert(nuphybar_ble_poll_interval(&ble, ble_now + 6000) == 200);
    uint8_t compact[5];
    uint8_t configuration[] = {
        (uint8_t)((1 << 4) | (NUPHYBAR_VERSION << 2) | 1), 90, 0
    };
    configuration[2] = nuphybar_crc8(configuration, 2);
    ble_frame(&ble, &state, configuration, sizeof(configuration), &ble_now);
    assert(ble.trigger_position == 90);
    assert(ble.task_switching);
    assert(ble.brightness_level == 15);

    uint8_t brightness_configuration[] = {
        (uint8_t)((2 << 4) | (NUPHYBAR_VERSION << 2) | 3), 90, 9, 0
    };
    brightness_configuration[3] = nuphybar_crc8(brightness_configuration, 3);
    ble_frame(&ble, &state, brightness_configuration,
              sizeof(brightness_configuration), &ble_now);
    assert(ble.trigger_position == 90);
    assert(ble.brightness_level == 9);

    uint8_t restore_configuration[] = {
        (uint8_t)((3 << 4) | (NUPHYBAR_VERSION << 2) | 1), 90, 0
    };
    restore_configuration[2] = nuphybar_crc8(restore_configuration, 2);
    ble_frame(&ble, &state, restore_configuration,
              sizeof(restore_configuration), &ble_now);
    assert(ble.trigger_position == 90);
    assert(ble.brightness_level == 15);

    uint8_t compact_length = compact_snapshot(compact, 4);
    ble_frame(&ble, &state, compact, compact_length, &ble_now);
    assert(state.mode == NUPHYBAR_ACTIVE);
    assert(state.features & NUPHYBAR_FEATURE_SLOT_LIGHTS);
    assert(state.features & NUPHYBAR_FEATURE_STATUS_BAR);
    assert(state.features & NUPHYBAR_FEATURE_TASK_SWITCHING);
    assert(state.trigger_position == 90);
    assert(state.selected_slot == 2);
    assert(state.aggregate_state == NUPHYBAR_ERROR);
    assert(state.brightness_level == 15);
    assert(ble.compact_authoritative);

    /* A zero-brightness configuration without a legacy trigger must use the
     * dedicated 0xFE marker; 0xFF is reserved for "no trigger" and would
     * otherwise be decoded as full brightness. */
    uint8_t off_brightness_configuration[] = {
        (uint8_t)((10 << 4) | (NUPHYBAR_VERSION << 2) | 3), 0xFF, 0, 0
    };
    off_brightness_configuration[3] = nuphybar_crc8(
        off_brightness_configuration, 3);
    ble_frame(&ble, &state, off_brightness_configuration,
              sizeof(off_brightness_configuration), &ble_now);
    compact_snapshot(compact, 11);
    ble_frame(&ble, &state, compact, compact_length, &ble_now);
    assert(state.brightness_level == 0);

    uint8_t restore_brightness_configuration[] = {
        (uint8_t)((12 << 4) | (NUPHYBAR_VERSION << 2) | 1), 90, 0
    };
    restore_brightness_configuration[2] = nuphybar_crc8(
        restore_brightness_configuration, 2);
    ble_frame(&ble, &state, restore_brightness_configuration,
              sizeof(restore_brightness_configuration), &ble_now);
    compact_snapshot(compact, 13);
    ble_frame(&ble, &state, compact, compact_length, &ble_now);
    assert(state.brightness_level == 15);

    /* BLE snapshots are the authoritative six-state compatibility path.
     * Complete is a state (not a one-second event), and a reordered task must
     * clear the old physical slot in the same atomic commit. */
    const uint8_t complete_states[NUPHYBAR_SLOT_COUNT] = {
        NUPHYBAR_COMPLETE, NUPHYBAR_IDLE, NUPHYBAR_UNASSIGNED,
        NUPHYBAR_UNASSIGNED, NUPHYBAR_UNASSIGNED, NUPHYBAR_UNASSIGNED,
    };
    const uint8_t moved_complete_states[NUPHYBAR_SLOT_COUNT] = {
        NUPHYBAR_IDLE, NUPHYBAR_UNASSIGNED, NUPHYBAR_COMPLETE,
        NUPHYBAR_UNASSIGNED, NUPHYBAR_UNASSIGNED, NUPHYBAR_UNASSIGNED,
    };
    const uint8_t cleared_complete_states[NUPHYBAR_SLOT_COUNT] = {
        NUPHYBAR_IDLE, NUPHYBAR_IDLE, NUPHYBAR_UNASSIGNED,
        NUPHYBAR_UNASSIGNED, NUPHYBAR_UNASSIGNED, NUPHYBAR_UNASSIGNED,
    };
    nuphybar_rgb_t ble_color;
    uint8_t complete_frame[5];
    compact_snapshot_with_states(complete_frame, 7, complete_states, 0);
    ble_frame(&ble, &state, complete_frame, sizeof(complete_frame), &ble_now);
    assert(state.slots[0] == NUPHYBAR_COMPLETE);
    assert(nuphybar_slot_color(&state, 0, ble_now, &ble_color));
    assert(ble_color.green > ble_color.red);
    uint32_t complete_deadline = state.lease_deadline;
    /* A marker-only heartbeat arriving after the old lease deadline renews
     * the lease without changing the committed six-state snapshot. */
    uint32_t heartbeat_now = complete_deadline + 1u;
    ble_frame(&ble, &state, NULL, 0, &heartbeat_now);
    heartbeat_now += 221u;
    nuphybar_ble_tick(&ble, &state, heartbeat_now);
    assert(state.slots[0] == NUPHYBAR_COMPLETE);
    assert(state.lease_deadline > complete_deadline);

    compact_snapshot_with_states(complete_frame, 8, moved_complete_states, 2);
    ble_frame(&ble, &state, complete_frame, sizeof(complete_frame), &ble_now);
    assert(state.slots[0] == NUPHYBAR_IDLE);
    assert(state.slots[2] == NUPHYBAR_COMPLETE);
    assert(nuphybar_slot_color(&state, 0, ble_now, &ble_color));
    assert(ble_color.red == ble_color.green && ble_color.green == ble_color.blue);
    assert(nuphybar_slot_color(&state, 2, ble_now, &ble_color));
    assert(ble_color.green > ble_color.red);

    compact_snapshot_with_states(complete_frame, 9, cleared_complete_states, 0xFF);
    ble_frame(&ble, &state, complete_frame, sizeof(complete_frame), &ble_now);
    assert(state.slots[2] == NUPHYBAR_UNASSIGNED);
    assert(!nuphybar_slot_color(&state, 2, ble_now, &ble_color));

    /* A fresh BLE receiver/session accepts the new sequence and restores the
     * persistent Complete state after the old session was explicitly cleared. */
    nuphybar_fail_open(&state);
    nuphybar_ble_init(&ble);
    compact_snapshot_with_states(complete_frame, 1, complete_states, 0);
    ble_frame(&ble, &state, complete_frame, sizeof(complete_frame), &ble_now);
    assert(state.mode == NUPHYBAR_ACTIVE);
    assert(state.slots[0] == NUPHYBAR_COMPLETE);

    uint32_t old_deadline = state.lease_deadline;
    static const uint8_t heartbeat[] = {0, 3, 0, 3, 1, 2};
    for (uint8_t i = 0; i < sizeof(heartbeat); i++) {
        ble_now += i < 2 ? 240 : 45;
        nuphybar_ble_observe(&ble, &state, raw_symbol(heartbeat[i]), ble_now);
    }
    ble_now += 221;
    nuphybar_ble_tick(&ble, &state, ble_now);
    assert(state.lease_deadline > old_deadline);

    compact_snapshot(compact, 5);
    compact[4] ^= 1;
    uint32_t generation_before_corruption = state.generation;
    uint32_t deadline_before_corruption = state.lease_deadline;
    ble_frame(&ble, &state, compact, compact_length, &ble_now);
    assert(state.mode == NUPHYBAR_ACTIVE);
    assert(state.generation == generation_before_corruption);
    assert(state.lease_deadline == deadline_before_corruption);

    compact_snapshot(compact, 6);
    ble_frame(&ble, &state, compact, compact_length, &ble_now);
    assert(state.mode == NUPHYBAR_ACTIVE);
    uint8_t disable[] = {
        (uint8_t)((7 << 4) | (NUPHYBAR_VERSION << 2) | 2), 0
    };
    disable[1] = nuphybar_crc8(disable, 1);
    ble_frame(&ble, &state, disable, sizeof(disable), &ble_now);
    assert(state.mode == NUPHYBAR_ORDINARY);
    assert(!ble.compact_authoritative);

    /* Start the USB protocol assertions in a fresh generation domain; BLE
     * snapshots intentionally allocate their own monotonically increasing
     * firmware generations. */
    state.has_generation = false;
    state.generation = 0;

    uint8_t packet[NUPHYBAR_PACKET_SIZE];
    uint8_t acknowledgment[NUPHYBAR_PACKET_SIZE];
    snapshot(packet, 7);
    assert(nuphybar_receive(&state, packet, 1000, acknowledgment) ==
           NUPHYBAR_PACKET_ACCEPTED);
    assert(state.mode == NUPHYBAR_ACTIVE);
    assert(state.generation == 7);
    assert(state.trigger_position == 90);
    assert(state.brightness_level == 15);
    assert(acknowledgment[2] == 4);
    assert(acknowledgment[15] == nuphybar_crc8(acknowledgment, 15));

    nuphybar_state_t invalid_selected_state;
    nuphybar_state_init(&invalid_selected_state);
    uint8_t invalid_selected_packet[NUPHYBAR_PACKET_SIZE];
    snapshot(invalid_selected_packet, 1);
    invalid_selected_packet[8] = 5; /* slot 6 is unassigned in snapshot() */
    invalid_selected_packet[15] = nuphybar_crc8(invalid_selected_packet, 15);
    assert(nuphybar_receive(
        &invalid_selected_state, invalid_selected_packet, 1000, acknowledgment) ==
        NUPHYBAR_PACKET_INVALID);
    assert(invalid_selected_state.mode == NUPHYBAR_ORDINARY);

    /* A selected slot outside the controlled prefix must fail closed even if
     * the packed six-state payload still marks that slot as assigned. */
    nuphybar_state_init(&invalid_selected_state);
    snapshot(invalid_selected_packet, 1);
    invalid_selected_packet[8] = 4; /* assigned error slot, but outside prefix */
    invalid_selected_packet[14] = 0x72; /* active prefix is slots 0...2 */
    invalid_selected_packet[15] = nuphybar_crc8(invalid_selected_packet, 15);
    assert(nuphybar_receive(
        &invalid_selected_state, invalid_selected_packet, 1000, acknowledgment) ==
        NUPHYBAR_PACKET_INVALID);
    assert(invalid_selected_state.mode == NUPHYBAR_ORDINARY);

    /* 0xC0 is the legacy zero-brightness encoding for trigger position 64.
     * It must not be mistaken for the new active-prefix marker. */
    nuphybar_state_t legacy_dimmed_state;
    nuphybar_state_init(&legacy_dimmed_state);
    uint8_t legacy_dimmed_packet[NUPHYBAR_PACKET_SIZE];
    snapshot(legacy_dimmed_packet, 1);
    legacy_dimmed_packet[14] = 0xC0;
    legacy_dimmed_packet[15] = nuphybar_crc8(legacy_dimmed_packet, 15);
    assert(nuphybar_receive(
        &legacy_dimmed_state, legacy_dimmed_packet, 1000, acknowledgment) ==
        NUPHYBAR_PACKET_ACCEPTED);
    assert(legacy_dimmed_state.active_key_count == NUPHYBAR_SLOT_COUNT);
    assert(legacy_dimmed_state.trigger_position == 64);
    assert(legacy_dimmed_state.brightness_level == 0);

    nuphybar_rgb_t color;
    assert(nuphybar_slot_color(&state, 0, 1000, &color));
    assert(color.red > 0 && color.green > 0 && color.blue > 0);
    assert(!nuphybar_slot_color(&state, 5, 1000, &color));
    assert(nuphybar_status_color(&state, 0, 1000, &color));
    assert(color.red > 0 && color.blue > 0);
    nuphybar_rgb_t stock_dimmed = color;
    nuphybar_apply_stock_side_brightness(&stock_dimmed, 0);
    assert(stock_dimmed.red == 0 && stock_dimmed.green == 0 && stock_dimmed.blue == 0);
    stock_dimmed = color;
    nuphybar_apply_stock_side_brightness(&stock_dimmed, 144);
    assert((unsigned)stock_dimmed.red + stock_dimmed.green + stock_dimmed.blue <
           (unsigned)color.red + color.green + color.blue);
    stock_dimmed = color;
    nuphybar_apply_stock_side_brightness(&stock_dimmed, 255);
    assert(stock_dimmed.red == color.red && stock_dimmed.green == color.green &&
           stock_dimmed.blue == color.blue);
    assert(nuphybar_battery_segments(0) == 0);
    assert(nuphybar_battery_segments(1) == 1);
    assert(nuphybar_battery_segments(20) == 1);
    assert(nuphybar_battery_segments(21) == 2);
    assert(nuphybar_battery_segments(80) == 4);
    assert(nuphybar_battery_segments(100) == 5);
    assert(nuphybar_battery_segments(0xff) == 5);
    nuphybar_rgb_t full_status;
    assert(nuphybar_status_color(&state, 0, 1050, &full_status));

    snapshot(packet, 8);
    packet[3] |= (uint8_t)(8u << 4);
    packet[14] = 0x72; /* new long-press mode, controlled prefix 1...3 */
    packet[15] = nuphybar_crc8(packet, 15);
    assert(nuphybar_receive(&state, packet, 1050, acknowledgment) ==
           NUPHYBAR_PACKET_ACCEPTED);
    assert(state.brightness_level == 8);
    assert(state.active_key_count == 3);
    assert(state.trigger_position == 0xFF);
    assert(nuphybar_slot_color(&state, 0, 1050, &color));
    assert(color.red < 48 && color.green < 48 && color.blue < 48);
    /* Assigned payload values beyond the configured prefix must not regain
     * control merely because a malformed/legacy sender left them populated. */
    assert(!nuphybar_slot_color(&state, 3, 1050, &color));
    assert(nuphybar_status_color(&state, 0, 1050, &color));
    assert(color.red == full_status.red && color.green == full_status.green &&
           color.blue == full_status.blue);

    assert(nuphybar_receive(&state, packet, 1100, acknowledgment) ==
           NUPHYBAR_PACKET_IGNORED);
    packet[15] ^= 1;
    assert(nuphybar_receive(&state, packet, 1200, acknowledgment) ==
           NUPHYBAR_PACKET_INVALID);
    assert(state.mode == NUPHYBAR_ORDINARY);

    snapshot(packet, 9);
    assert(nuphybar_receive(&state, packet, 2000, acknowledgment) ==
           NUPHYBAR_PACKET_ACCEPTED);
    assert(!nuphybar_tick(&state, 6999));
    assert(nuphybar_tick(&state, 7000));
    assert(state.mode == NUPHYBAR_ORDINARY);

    snapshot(packet, 10);
    assert(nuphybar_receive(&state, packet, 8000, acknowledgment) ==
           NUPHYBAR_PACKET_ACCEPTED);
    memset(packet, 0, sizeof(packet));
    packet[0] = 0xA5;
    packet[1] = NUPHYBAR_VERSION;
    packet[2] = 3;
    set_u32(&packet[4], 11);
    packet[8] = 0xFF;
    packet[13] = 5;
    packet[14] = 0xFF;
    packet[15] = nuphybar_crc8(packet, 15);
    assert(nuphybar_receive(&state, packet, 8100, acknowledgment) ==
           NUPHYBAR_PACKET_ACCEPTED);
    assert(state.mode == NUPHYBAR_ORDINARY);

    snapshot(packet, 12);
    packet[14] = (uint8_t)(90u | 0x80u);
    packet[15] = nuphybar_crc8(packet, 15);
    assert(nuphybar_receive(&state, packet, 8200, acknowledgment) ==
           NUPHYBAR_PACKET_ACCEPTED);
    assert(state.brightness_level == 0);
    assert(nuphybar_slot_color(&state, 0, 8200, &color));
    assert(color.red == 0 && color.green == 0 && color.blue == 0);
    assert(nuphybar_status_color(&state, 0, 8200, &color));
    assert(color.red > 0 || color.green > 0 || color.blue > 0);

    puts("enhanced protocol tests passed");
    return 0;
}
