/* SPDX-License-Identifier: GPL-2.0-or-later */
#pragma once

#include "nuphybar_protocol.h"

#define NUPHYBAR_BLE_TRIGGER_NONE 0xFF

typedef struct {
    bool has_symbol;
    bool receiving;
    bool has_sequence;
    /* True after a compact v2 snapshot has claimed the BLE LED channel. It
     * lets the keymap keep a legacy Agent Wire peer visible until the first
     * compact snapshot arrives, while preventing compact-state expiry from
     * falling back to stale Agent data. */
    bool compact_authoritative;
    bool task_switching;
    uint8_t last_symbol;
    uint8_t marker[4];
    uint8_t marker_count;
    uint8_t bytes[5];
    uint8_t bit_count;
    uint8_t expected_bits;
    uint8_t last_sequence;
    uint8_t trigger_position;
    uint8_t brightness_level;
    uint32_t last_wire_activity;
} nuphybar_ble_receiver_t;

void nuphybar_ble_init(nuphybar_ble_receiver_t *receiver);
void nuphybar_ble_observe(
    nuphybar_ble_receiver_t *receiver,
    nuphybar_state_t *state,
    uint8_t keyboard_leds,
    uint32_t now);
void nuphybar_ble_tick(
    nuphybar_ble_receiver_t *receiver,
    nuphybar_state_t *state,
    uint32_t now);
uint16_t nuphybar_ble_poll_interval(
    const nuphybar_ble_receiver_t *receiver,
    uint32_t now);
