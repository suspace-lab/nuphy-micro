/* SPDX-License-Identifier: GPL-2.0-or-later */
#include "nuphybar_ble.h"

#include <string.h>

#define BLE_KIND_SNAPSHOT 0
#define BLE_KIND_CONFIGURATION 1
#define BLE_KIND_DISABLE 2
#define BLE_KIND_BRIGHTNESS_CONFIGURATION 3
#define BLE_LEASE_SECONDS 15
#define BLE_FAST_POLL_MS 30
#define BLE_NORMAL_POLL_MS 200
#define BLE_FAST_WINDOW_MS 6000
#define BLE_FRAME_GAP_MS 220

static const uint8_t marker[4] = {0, 3, 1, 2};

static uint8_t logical_symbol(uint8_t keyboard_leds) {
    return (keyboard_leds & 0x01) | ((keyboard_leds & 0x04) >> 1);
}

static void reset_frame(nuphybar_ble_receiver_t *receiver) {
    receiver->receiving = false;
    receiver->bit_count = 0;
    receiver->expected_bits = 0;
    memset(receiver->bytes, 0, sizeof(receiver->bytes));
}

void nuphybar_ble_init(nuphybar_ble_receiver_t *receiver) {
    memset(receiver, 0, sizeof(*receiver));
    receiver->trigger_position = NUPHYBAR_BLE_TRIGGER_NONE;
    receiver->brightness_level = 15;
}

static bool marker_matches(const nuphybar_ble_receiver_t *receiver) {
    return receiver->marker_count == 4 && memcmp(receiver->marker, marker, 4) == 0;
}

static void push_marker(nuphybar_ble_receiver_t *receiver, uint8_t symbol) {
    if (receiver->marker_count < 4) {
        receiver->marker[receiver->marker_count++] = symbol;
    } else {
        memmove(receiver->marker, receiver->marker + 1, 3);
        receiver->marker[3] = symbol;
    }
}

static void write_u32(uint8_t *bytes, uint32_t value) {
    bytes[0] = (uint8_t)value;
    bytes[1] = (uint8_t)(value >> 8);
    bytes[2] = (uint8_t)(value >> 16);
    bytes[3] = (uint8_t)(value >> 24);
}

static uint32_t next_generation(const nuphybar_state_t *state) {
    return state->has_generation ? state->generation + 1u : 1u;
}

static void accept_frame(nuphybar_ble_receiver_t *receiver, nuphybar_state_t *state, uint32_t now) {
    uint8_t byte_count = receiver->expected_bits / 8;
    if (byte_count < 2 || receiver->bytes[byte_count - 1] !=
            nuphybar_crc8(receiver->bytes, (uint8_t)(byte_count - 1))) {
        return;
    }

    uint8_t header = receiver->bytes[0];
    uint8_t sequence = header >> 4;
    uint8_t kind = header & 0x03;
    if (receiver->has_sequence && sequence == receiver->last_sequence) return;
    receiver->has_sequence = true;
    receiver->last_sequence = sequence;

    if (kind == BLE_KIND_CONFIGURATION || kind == BLE_KIND_BRIGHTNESS_CONFIGURATION) {
        uint8_t trigger = receiver->bytes[1];
        bool trigger_valid = trigger <= 107 && !(trigger >= 19 && trigger <= 24);
        bool trigger_disabled = kind == BLE_KIND_BRIGHTNESS_CONFIGURATION &&
            trigger == NUPHYBAR_BLE_TRIGGER_NONE;
        if (!trigger_valid && !trigger_disabled) {
            return;
        }
        if (kind == BLE_KIND_BRIGHTNESS_CONFIGURATION) {
            uint8_t brightness = receiver->bytes[2];
            if (brightness > 15) return;
            receiver->brightness_level = brightness;
        } else receiver->brightness_level = 15;
        receiver->trigger_position = trigger_disabled ? NUPHYBAR_BLE_TRIGGER_NONE : trigger;
        receiver->task_switching = !trigger_disabled;
        return;
    }

    uint8_t packet[NUPHYBAR_PACKET_SIZE] = {0};
    uint8_t acknowledgment[NUPHYBAR_PACKET_SIZE];
    packet[0] = 0xA5;
    packet[1] = NUPHYBAR_VERSION;
    packet[2] = kind == BLE_KIND_DISABLE ? 3 : 1;
    write_u32(&packet[4], next_generation(state));
    packet[8] = 0xFF;
    packet[13] = BLE_LEASE_SECONDS;
    packet[14] = NUPHYBAR_BLE_TRIGGER_NONE;

    if (kind == BLE_KIND_SNAPSHOT) {
        uint32_t payload = (uint32_t)receiver->bytes[1] |
            ((uint32_t)receiver->bytes[2] << 8) |
            ((uint32_t)receiver->bytes[3] << 16);
        uint32_t slots = payload & 0x3FFFFu;
        uint8_t selected = (uint8_t)((payload >> 18) & 0x07);
        if (selected == 6) return;
        packet[3] = NUPHYBAR_FEATURE_ENABLED |
            (uint8_t)(receiver->brightness_level << 4);
        if (payload & (1u << 21)) packet[3] |= NUPHYBAR_FEATURE_SLOT_LIGHTS;
        if (payload & (1u << 22)) packet[3] |= NUPHYBAR_FEATURE_STATUS_BAR;
        /* Agent-key task switching is implemented by the enhanced keymap's
         * long-press path.  The compact snapshot is authoritative for the
         * feature flag even when the legacy trigger configuration is absent;
         * gating this bit on receiver->task_switching made the BLE path
         * disagree with USB after the App moved to long-press selection. */
        if (payload & (1u << 23)) {
            packet[3] |= NUPHYBAR_FEATURE_TASK_SWITCHING;
            if (receiver->task_switching)
                packet[14] = receiver->trigger_position;
        }
        if (receiver->brightness_level == 0) {
            /* 0xFF means "no trigger" in the v2 packet and would make a
             * zero high-nibble look like full brightness. Only use the
             * legacy bit-7 trigger encoding when configuration actually
             * supplied a trigger; long-press task switching has no trigger
             * and must use the unambiguous 0xFE brightness-off marker. */
            packet[14] = (packet[3] & NUPHYBAR_FEATURE_TASK_SWITCHING) &&
                receiver->task_switching &&
                receiver->trigger_position != NUPHYBAR_BLE_TRIGGER_NONE
                ? (uint8_t)(receiver->trigger_position | 0x80u) : 0xFE;
        }
        packet[8] = selected == 7 ? 0xFF : selected;
        packet[10] = (uint8_t)slots;
        packet[11] = (uint8_t)(slots >> 8);
        packet[12] = (uint8_t)(slots >> 16);

        uint8_t aggregate = NUPHYBAR_UNASSIGNED;
        for (uint8_t i = 0; i < NUPHYBAR_SLOT_COUNT; i++) {
            uint8_t slot = (uint8_t)((slots >> (i * 3)) & 0x07);
            if (slot > NUPHYBAR_ERROR) return;
            if (slot == NUPHYBAR_ERROR) aggregate = NUPHYBAR_ERROR;
            else if (aggregate != NUPHYBAR_ERROR && slot == NUPHYBAR_REQUIRES_INPUT)
                aggregate = NUPHYBAR_REQUIRES_INPUT;
            else if (aggregate < NUPHYBAR_REQUIRES_INPUT && slot == NUPHYBAR_THINKING)
                aggregate = NUPHYBAR_THINKING;
            else if (aggregate != NUPHYBAR_THINKING && aggregate < NUPHYBAR_COMPLETE &&
                     slot == NUPHYBAR_COMPLETE) aggregate = NUPHYBAR_COMPLETE;
            else if (aggregate == NUPHYBAR_UNASSIGNED && slot == NUPHYBAR_IDLE)
                aggregate = NUPHYBAR_IDLE;
        }
        packet[9] = aggregate;
    } else if (kind != BLE_KIND_DISABLE) return;

    packet[15] = nuphybar_crc8(packet, 15);
    nuphybar_state_t candidate = *state;
    if (nuphybar_receive(&candidate, packet, now, acknowledgment) ==
        NUPHYBAR_PACKET_ACCEPTED) {
        *state = candidate;
        receiver->compact_authoritative = kind == BLE_KIND_SNAPSHOT;
    }
}

void nuphybar_ble_observe(
    nuphybar_ble_receiver_t *receiver,
    nuphybar_state_t *state,
    uint8_t keyboard_leds,
    uint32_t now) {
    uint8_t symbol = logical_symbol(keyboard_leds);
    if (!receiver->has_symbol) {
        receiver->has_symbol = true;
        receiver->last_symbol = symbol;
        push_marker(receiver, symbol);
        return;
    }
    if (symbol == receiver->last_symbol) return;

    uint8_t previous = receiver->last_symbol;
    receiver->last_symbol = symbol;
    receiver->last_wire_activity = now;

    if (!receiver->receiving) {
        push_marker(receiver, symbol);
        if (marker_matches(receiver)) {
            receiver->receiving = true;
            receiver->bit_count = 0;
            receiver->expected_bits = 0;
            memset(receiver->bytes, 0, sizeof(receiver->bytes));
        }
        return;
    }

    if ((symbol & 0x02) == (previous & 0x02)) {
        reset_frame(receiver);
        return;
    }
    uint8_t bit = symbol & 1;
    uint8_t byte_index = receiver->bit_count / 8;
    receiver->bytes[byte_index] = (uint8_t)((receiver->bytes[byte_index] << 1) | bit);
    receiver->bit_count++;

    if (receiver->bit_count == 8) {
        uint8_t version = (receiver->bytes[0] >> 2) & 0x03;
        uint8_t kind = receiver->bytes[0] & 0x03;
        if (version != NUPHYBAR_VERSION || kind > BLE_KIND_BRIGHTNESS_CONFIGURATION) {
            reset_frame(receiver);
            return;
        }
        receiver->expected_bits = kind == BLE_KIND_SNAPSHOT ? 40 :
            (kind == BLE_KIND_CONFIGURATION ? 24 :
             (kind == BLE_KIND_BRIGHTNESS_CONFIGURATION ? 32 : 16));
    }
    if (receiver->expected_bits && receiver->bit_count == receiver->expected_bits) {
        accept_frame(receiver, state, now);
        reset_frame(receiver);
    }
}

void nuphybar_ble_tick(
    nuphybar_ble_receiver_t *receiver,
    nuphybar_state_t *state,
    uint32_t now) {
    if (!receiver->receiving || (uint32_t)(now - receiver->last_wire_activity) < BLE_FRAME_GAP_MS)
        return;
    if (receiver->bit_count == 0)
        nuphybar_renew_lease(state, now, BLE_LEASE_SECONDS);
    reset_frame(receiver);
}

uint16_t nuphybar_ble_poll_interval(
    const nuphybar_ble_receiver_t *receiver,
    uint32_t now) {
    if (receiver->last_wire_activity != 0 &&
        (uint32_t)(now - receiver->last_wire_activity) < BLE_FAST_WINDOW_MS)
        return BLE_FAST_POLL_MS;
    return BLE_NORMAL_POLL_MS;
}
