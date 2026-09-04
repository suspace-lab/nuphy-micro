/* SPDX-License-Identifier: GPL-2.0-or-later */
#pragma once

#include "nuphybar_protocol.h"

#define NUPHYBAR_V3_PACKET_SIZE 20u
#define NUPHYBAR_V3_VERSION 3u
#define NUPHYBAR_V3_KEY_COUNT 10u
#define NUPHYBAR_V3_MANAGED_MASK 0x03FFu

typedef struct {
    nuphybar_mode_t mode;
    uint32_t generation;
    bool has_generation;
    uint8_t features;
    uint8_t brightness_level;
    uint8_t states[NUPHYBAR_V3_KEY_COUNT];
    uint16_t managed_mask;
    uint8_t selected_key;
    uint8_t aggregate_state;
    uint32_t lease_deadline;
    nuphybar_selection_transition_t selection_transition;
} nuphybar_v3_state_t;

void nuphybar_v3_state_init(nuphybar_v3_state_t *state);
void nuphybar_v3_fail_open(nuphybar_v3_state_t *state);
nuphybar_receive_result_t nuphybar_v3_receive(
    nuphybar_v3_state_t *state,
    const uint8_t packet[NUPHYBAR_V3_PACKET_SIZE],
    uint32_t now,
    uint8_t acknowledgment[NUPHYBAR_V3_PACKET_SIZE]);
bool nuphybar_v3_tick(nuphybar_v3_state_t *state, uint32_t now);
bool nuphybar_v3_key_managed(const nuphybar_v3_state_t *state, uint8_t key);
bool nuphybar_v3_key_actionable(const nuphybar_v3_state_t *state, uint8_t key);
bool nuphybar_v3_key_color(
    const nuphybar_v3_state_t *state,
    uint8_t key,
    uint32_t now,
    nuphybar_rgb_t *color);
bool nuphybar_v3_status_color(
    const nuphybar_v3_state_t *state,
    uint8_t pixel,
    uint32_t now,
    nuphybar_rgb_t *color);
