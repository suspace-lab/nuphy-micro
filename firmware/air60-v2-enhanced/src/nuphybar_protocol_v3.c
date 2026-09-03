/* SPDX-License-Identifier: GPL-2.0-or-later */
#include "nuphybar_protocol_v3.h"

#include <string.h>

#define V3_MAGIC 0xA5u
#define V3_SNAPSHOT 1u
#define V3_HEARTBEAT 2u
#define V3_DISABLE 3u
#define V3_ACKNOWLEDGMENT 4u
#define V3_KNOWN_FEATURES 0x0Fu

static uint32_t read_u32_v3(const uint8_t *bytes) {
    return (uint32_t)bytes[0] | ((uint32_t)bytes[1] << 8) |
           ((uint32_t)bytes[2] << 16) | ((uint32_t)bytes[3] << 24);
}

static void write_u32_v3(uint8_t *bytes, uint32_t value) {
    bytes[0] = (uint8_t)value;
    bytes[1] = (uint8_t)(value >> 8);
    bytes[2] = (uint8_t)(value >> 16);
    bytes[3] = (uint8_t)(value >> 24);
}

static bool newer_v3(uint32_t candidate, uint32_t current) {
    return (int32_t)(candidate - current) > 0;
}

void nuphybar_v3_fail_open(nuphybar_v3_state_t *state) {
    state->mode = NUPHYBAR_ORDINARY;
    state->features = 0;
    state->brightness_level = 15;
    memset(state->states, NUPHYBAR_UNASSIGNED, sizeof(state->states));
    state->managed_mask = 0;
    state->selected_key = NUPHYBAR_SELECTED_NONE;
    state->aggregate_state = NUPHYBAR_UNASSIGNED;
    state->lease_deadline = 0;
}

void nuphybar_v3_state_init(nuphybar_v3_state_t *state) {
    memset(state, 0, sizeof(*state));
    nuphybar_v3_fail_open(state);
    state->has_generation = false;
}

static uint8_t aggregate_v3(const uint8_t *states, uint16_t managed_mask) {
    uint8_t aggregate = NUPHYBAR_UNASSIGNED;
    for (uint8_t key = 0; key < NUPHYBAR_V3_KEY_COUNT; key++) {
        if ((managed_mask & ((uint16_t)1u << key)) == 0) continue;
        uint8_t value = states[key];
        if (value == NUPHYBAR_ERROR) return NUPHYBAR_ERROR;
        if (value == NUPHYBAR_REQUIRES_INPUT) aggregate = NUPHYBAR_REQUIRES_INPUT;
        else if (aggregate < NUPHYBAR_REQUIRES_INPUT && value == NUPHYBAR_THINKING)
            aggregate = NUPHYBAR_THINKING;
        else if (aggregate < NUPHYBAR_THINKING && value == NUPHYBAR_COMPLETE)
            aggregate = NUPHYBAR_COMPLETE;
        else if (aggregate == NUPHYBAR_UNASSIGNED && value == NUPHYBAR_IDLE)
            aggregate = NUPHYBAR_IDLE;
    }
    return aggregate;
}

static void ack_v3(uint32_t generation, uint8_t *packet) {
    memset(packet, 0, NUPHYBAR_V3_PACKET_SIZE);
    packet[0] = V3_MAGIC;
    packet[1] = NUPHYBAR_V3_VERSION;
    packet[2] = V3_ACKNOWLEDGMENT;
    write_u32_v3(&packet[4], generation);
    packet[8] = NUPHYBAR_SELECTED_NONE;
    packet[16] = 5;
    packet[17] = NUPHYBAR_V3_KEY_COUNT;
    packet[19] = nuphybar_crc8(packet, NUPHYBAR_V3_PACKET_SIZE - 1u);
}

nuphybar_receive_result_t nuphybar_v3_receive(
    nuphybar_v3_state_t *state,
    const uint8_t packet[NUPHYBAR_V3_PACKET_SIZE],
    uint32_t now,
    uint8_t acknowledgment[NUPHYBAR_V3_PACKET_SIZE]) {
    if (packet[0] != V3_MAGIC || packet[1] != NUPHYBAR_V3_VERSION ||
        packet[19] != nuphybar_crc8(packet, NUPHYBAR_V3_PACKET_SIZE - 1u)) {
        nuphybar_v3_fail_open(state);
        return NUPHYBAR_PACKET_INVALID;
    }
    uint8_t kind = packet[2];
    uint32_t generation = read_u32_v3(&packet[4]);
    if (kind == V3_HEARTBEAT) {
        if (state->mode != NUPHYBAR_ACTIVE || !state->has_generation ||
            state->generation != generation || packet[16] == 0)
            return NUPHYBAR_PACKET_IGNORED;
        state->lease_deadline = now + (uint32_t)packet[16] * 1000u;
        ack_v3(generation, acknowledgment);
        return NUPHYBAR_PACKET_ACCEPTED;
    }
    if (kind == V3_DISABLE) {
        if (state->has_generation && !newer_v3(generation, state->generation))
            return NUPHYBAR_PACKET_IGNORED;
        nuphybar_v3_fail_open(state);
        state->generation = generation;
        state->has_generation = true;
        ack_v3(generation, acknowledgment);
        return NUPHYBAR_PACKET_ACCEPTED;
    }
    if (kind != V3_SNAPSHOT || packet[17] != NUPHYBAR_V3_KEY_COUNT ||
        packet[18] != 0 || packet[16] == 0 ||
        (packet[3] & 0x0Fu & ~V3_KNOWN_FEATURES) != 0 ||
        (packet[3] & NUPHYBAR_FEATURE_ENABLED) == 0) {
        nuphybar_v3_fail_open(state);
        return NUPHYBAR_PACKET_INVALID;
    }
    if (state->has_generation && !newer_v3(generation, state->generation))
        return NUPHYBAR_PACKET_IGNORED;

    uint32_t packed = read_u32_v3(&packet[10]);
    uint8_t decoded[NUPHYBAR_V3_KEY_COUNT];
    for (uint8_t key = 0; key < NUPHYBAR_V3_KEY_COUNT; key++) {
        decoded[key] = (uint8_t)((packed >> (key * 3u)) & 7u);
        if (decoded[key] > NUPHYBAR_ERROR) {
            nuphybar_v3_fail_open(state);
            return NUPHYBAR_PACKET_INVALID;
        }
    }
    uint16_t managed = (uint16_t)packet[14] | ((uint16_t)packet[15] << 8);
    if ((managed & ~NUPHYBAR_V3_MANAGED_MASK) != 0 ||
        packet[9] != aggregate_v3(decoded, managed) ||
        (packet[8] != NUPHYBAR_SELECTED_NONE &&
         (packet[8] >= NUPHYBAR_V3_KEY_COUNT ||
          (managed & ((uint16_t)1u << packet[8])) == 0 ||
          decoded[packet[8]] == NUPHYBAR_UNASSIGNED))) {
        nuphybar_v3_fail_open(state);
        return NUPHYBAR_PACKET_INVALID;
    }

    state->mode = NUPHYBAR_ACTIVE;
    state->generation = generation;
    state->has_generation = true;
    state->features = packet[3] & 0x0Fu;
    state->brightness_level = packet[3] >> 4;
    memcpy(state->states, decoded, sizeof(decoded));
    state->managed_mask = managed;
    state->selected_key = packet[8];
    state->aggregate_state = packet[9];
    state->lease_deadline = now + (uint32_t)packet[16] * 1000u;
    ack_v3(generation, acknowledgment);
    return NUPHYBAR_PACKET_ACCEPTED;
}

bool nuphybar_v3_tick(nuphybar_v3_state_t *state, uint32_t now) {
    if (state->mode != NUPHYBAR_ACTIVE ||
        (int32_t)(now - state->lease_deadline) < 0) return false;
    nuphybar_v3_fail_open(state);
    return true;
}

bool nuphybar_v3_key_managed(const nuphybar_v3_state_t *state, uint8_t key) {
    return state->mode == NUPHYBAR_ACTIVE && key < NUPHYBAR_V3_KEY_COUNT &&
        (state->managed_mask & ((uint16_t)1u << key)) != 0;
}

bool nuphybar_v3_key_actionable(const nuphybar_v3_state_t *state, uint8_t key) {
    return nuphybar_v3_key_managed(state, key) &&
        (state->features & NUPHYBAR_FEATURE_TASK_SWITCHING) != 0 &&
        state->states[key] != NUPHYBAR_UNASSIGNED;
}
