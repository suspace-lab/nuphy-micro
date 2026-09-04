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
    nuphybar_selection_transition_reset(&state->selection_transition);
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
        packet[19] != nuphybar_crc8(packet, NUPHYBAR_V3_PACKET_SIZE - 1u) ||
        packet[2] < V3_SNAPSHOT || packet[2] > V3_DISABLE ||
        packet[17] != NUPHYBAR_V3_KEY_COUNT || packet[18] != 0 ||
        packet[16] == 0 || (packet[13] & 0xC0u) != 0) {
        return NUPHYBAR_PACKET_INVALID;
    }
    uint8_t kind = packet[2];
    uint32_t generation = read_u32_v3(&packet[4]);
    if (kind != V3_SNAPSHOT &&
        ((packet[3] & 0x0Fu) != 0 || packet[8] != NUPHYBAR_SELECTED_NONE ||
         packet[9] != 0 || read_u32_v3(&packet[10]) != 0 ||
         packet[14] != 0 || packet[15] != 0)) return NUPHYBAR_PACKET_INVALID;
    // Even a valid heartbeat must not resurrect an already-expired lease.
    nuphybar_v3_tick(state, now);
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
        return NUPHYBAR_PACKET_INVALID;
    }
    if (state->has_generation && !newer_v3(generation, state->generation))
        return NUPHYBAR_PACKET_IGNORED;

    uint32_t packed = read_u32_v3(&packet[10]);
    uint8_t decoded[NUPHYBAR_V3_KEY_COUNT];
    for (uint8_t key = 0; key < NUPHYBAR_V3_KEY_COUNT; key++) {
        decoded[key] = (uint8_t)((packed >> (key * 3u)) & 7u);
        if (decoded[key] > NUPHYBAR_ERROR) {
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
        return NUPHYBAR_PACKET_INVALID;
    }

    state->mode = NUPHYBAR_ACTIVE;
    state->generation = generation;
    state->has_generation = true;
    state->features = packet[3] & 0x0Fu;
    state->brightness_level = packet[3] >> 4;
    memcpy(state->states, decoded, sizeof(decoded));
    state->managed_mask = managed;
    nuphybar_selection_transition_update(
        &state->selection_transition, state->selected_key, packet[8], now);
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

static nuphybar_rgb_t v3_state_color(uint8_t state) {
    switch (state) {
        case NUPHYBAR_IDLE: return (nuphybar_rgb_t){12, 12, 12};
        case NUPHYBAR_THINKING: return (nuphybar_rgb_t){48, 79, 255};
        case NUPHYBAR_COMPLETE: return (nuphybar_rgb_t){0, 255, 76};
        case NUPHYBAR_REQUIRES_INPUT: return (nuphybar_rgb_t){255, 109, 0};
        case NUPHYBAR_ERROR: return (nuphybar_rgb_t){255, 0, 51};
        default: return (nuphybar_rgb_t){0, 0, 0};
    }
}

static uint8_t v3_triangle(uint32_t now, uint16_t period, uint8_t minimum) {
    uint16_t phase = (uint16_t)(now % period);
    uint16_t half = period / 2u;
    uint16_t rise = phase <= half ? phase : (uint16_t)(period - phase);
    return (uint8_t)(minimum + ((uint16_t)(255u - minimum) * rise) / half);
}

static void v3_scale(nuphybar_rgb_t *color, uint8_t brightness) {
    color->red = (uint8_t)(((uint16_t)color->red * brightness) / 255u);
    color->green = (uint8_t)(((uint16_t)color->green * brightness) / 255u);
    color->blue = (uint8_t)(((uint16_t)color->blue * brightness) / 255u);
}

bool nuphybar_v3_key_color(
    const nuphybar_v3_state_t *state,
    uint8_t key,
    uint32_t now,
    nuphybar_rgb_t *color) {
    if (!nuphybar_v3_key_managed(state, key) ||
        (state->features & NUPHYBAR_FEATURE_SLOT_LIGHTS) == 0 ||
        state->states[key] == NUPHYBAR_UNASSIGNED) return false;
    *color = v3_state_color(state->states[key]);
    v3_scale(color, nuphybar_slot_animation_brightness(
        &state->selection_transition, state->selected_key, key, now));
    v3_scale(color, (uint8_t)((uint16_t)state->brightness_level * 17u));
    return true;
}

bool nuphybar_v3_status_color(
    const nuphybar_v3_state_t *state,
    uint8_t pixel,
    uint32_t now,
    nuphybar_rgb_t *color) {
    if (state->mode != NUPHYBAR_ACTIVE ||
        (state->features & NUPHYBAR_FEATURE_STATUS_BAR) == 0 || pixel >= 5u ||
        state->aggregate_state == NUPHYBAR_UNASSIGNED ||
        state->aggregate_state == NUPHYBAR_IDLE) return false;
    *color = v3_state_color(state->aggregate_state);
    uint8_t brightness;
    if (state->aggregate_state == NUPHYBAR_THINKING) {
        brightness = v3_triangle(now + (uint32_t)pixel * 120u, 1000u, 32u);
    } else if (state->aggregate_state == NUPHYBAR_COMPLETE) {
        brightness = v3_triangle(now, 1800u, 32u);
    } else {
        uint16_t phase = (uint16_t)(now % 1000u);
        brightness = (phase < 130u || (phase >= 240u && phase < 370u)) ? 255u : 56u;
    }
    v3_scale(color, brightness);
    return true;
}
