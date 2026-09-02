/* SPDX-License-Identifier: GPL-2.0-or-later */
#include "nuphybar_protocol.h"

#include <string.h>

#define NUPHYBAR_MAGIC 0xA5
#define NUPHYBAR_VERSION 2
#define NUPHYBAR_SNAPSHOT 1
#define NUPHYBAR_HEARTBEAT 2
#define NUPHYBAR_DISABLE 3
#define NUPHYBAR_ACKNOWLEDGMENT 4
#define NUPHYBAR_TRIGGER_NONE 0xFF
#define NUPHYBAR_KNOWN_FEATURES 0x0F
#define NUPHYBAR_MAX_TRIGGER_POSITION 107

static uint32_t read_u32(const uint8_t *bytes) {
    return (uint32_t)bytes[0] | ((uint32_t)bytes[1] << 8) |
           ((uint32_t)bytes[2] << 16) | ((uint32_t)bytes[3] << 24);
}

static void write_u32(uint8_t *bytes, uint32_t value) {
    bytes[0] = (uint8_t)value;
    bytes[1] = (uint8_t)(value >> 8);
    bytes[2] = (uint8_t)(value >> 16);
    bytes[3] = (uint8_t)(value >> 24);
}

static bool generation_is_newer(uint32_t candidate, uint32_t current) {
    return (int32_t)(candidate - current) > 0;
}

static bool deadline_reached(uint32_t now, uint32_t deadline) {
    return (int32_t)(now - deadline) >= 0;
}

static uint8_t triangle(uint32_t now, uint16_t period, uint8_t minimum) {
    uint16_t phase = (uint16_t)(now % period);
    uint16_t half = period / 2;
    uint16_t rise = phase <= half ? phase : (uint16_t)(period - phase);
    return (uint8_t)(minimum + ((uint16_t)(255 - minimum) * rise) / half);
}

void nuphybar_selection_transition_reset(
    nuphybar_selection_transition_t *transition) {
    memset(transition, 0, sizeof(*transition));
    transition->outgoing_slot = NUPHYBAR_SELECTED_NONE;
}

uint8_t nuphybar_selected_brightness(uint32_t elapsed_ms) {
    uint16_t period = NUPHYBAR_SELECTED_BREATHE_PERIOD_MS;
    uint16_t half = period / 2u;
    uint16_t phase = (uint16_t)(elapsed_ms % period);
    uint16_t fall = phase <= half ? phase : (uint16_t)(period - phase);
    return (uint8_t)(255u -
        ((uint16_t)(255u - NUPHYBAR_SELECTED_BREATHE_MINIMUM) * fall) / half);
}

static uint8_t current_selected_brightness(
    const nuphybar_selection_transition_t *transition,
    uint32_t now) {
    return nuphybar_selected_brightness(now - transition->selected_started_ms);
}

void nuphybar_selection_transition_update(
    nuphybar_selection_transition_t *transition,
    uint8_t previous_slot,
    uint8_t selected_slot,
    uint32_t now) {
    if (previous_slot == selected_slot) return;
    uint8_t outgoing_brightness = previous_slot == NUPHYBAR_SELECTED_NONE
        ? 255u : current_selected_brightness(transition, now);
    transition->selected_started_ms = now;
    if (previous_slot == NUPHYBAR_SELECTED_NONE) {
        transition->outgoing_slot = NUPHYBAR_SELECTED_NONE;
        transition->active = false;
        return;
    }
    transition->started_ms = now;
    transition->outgoing_slot = previous_slot;
    transition->starting_brightness = outgoing_brightness;
    transition->active = transition->starting_brightness < 255u;
}

bool nuphybar_slot_is_releasing(
    const nuphybar_selection_transition_t *transition,
    uint8_t slot,
    uint32_t now) {
    return transition->active && transition->outgoing_slot == slot &&
        (uint32_t)(now - transition->started_ms) < NUPHYBAR_SELECTION_RELEASE_MS;
}

uint8_t nuphybar_slot_animation_brightness(
    const nuphybar_selection_transition_t *transition,
    uint8_t selected_slot,
    uint8_t slot,
    uint32_t now) {
    if (selected_slot == slot) return current_selected_brightness(transition, now);
    if (!nuphybar_slot_is_releasing(transition, slot, now)) return 255u;
    uint32_t elapsed = now - transition->started_ms;
    uint16_t range = (uint16_t)(255u - transition->starting_brightness);
    return (uint8_t)(transition->starting_brightness +
        ((uint32_t)range * elapsed) / NUPHYBAR_SELECTION_RELEASE_MS);
}

static void clear_runtime(nuphybar_state_t *state) {
    state->mode = NUPHYBAR_ORDINARY;
    state->features = 0;
    memset(state->slots, NUPHYBAR_UNASSIGNED, sizeof(state->slots));
    state->selected_slot = NUPHYBAR_SELECTED_NONE;
    state->aggregate_state = NUPHYBAR_UNASSIGNED;
    state->trigger_position = NUPHYBAR_TRIGGER_NONE;
    state->brightness_level = 15;
    state->active_key_count = NUPHYBAR_SLOT_COUNT;
    state->lease_deadline = 0;
    nuphybar_selection_transition_reset(&state->selection_transition);
}

void nuphybar_state_init(nuphybar_state_t *state) {
    memset(state, 0, sizeof(*state));
    clear_runtime(state);
    state->has_generation = false;
}

uint8_t nuphybar_crc8(const uint8_t *bytes, uint8_t length) {
    uint8_t crc = 0;
    for (uint8_t i = 0; i < length; i++) {
        crc ^= bytes[i];
        for (uint8_t bit = 0; bit < 8; bit++) {
            crc = (crc & 0x80) ? (uint8_t)((crc << 1) ^ 0x07) : (uint8_t)(crc << 1);
        }
    }
    return crc;
}

static void encode_ack(uint32_t generation, uint8_t packet[NUPHYBAR_PACKET_SIZE]) {
    memset(packet, 0, NUPHYBAR_PACKET_SIZE);
    packet[0] = NUPHYBAR_MAGIC;
    packet[1] = NUPHYBAR_VERSION;
    packet[2] = NUPHYBAR_ACKNOWLEDGMENT;
    write_u32(&packet[4], generation);
    packet[8] = NUPHYBAR_SELECTED_NONE;
    packet[13] = 5;
    packet[14] = NUPHYBAR_TRIGGER_NONE;
    packet[15] = nuphybar_crc8(packet, 15);
}

static bool decode_snapshot(
    const uint8_t packet[NUPHYBAR_PACKET_SIZE],
    uint8_t slots[NUPHYBAR_SLOT_COUNT]) {
    uint32_t packed = (uint32_t)packet[10] | ((uint32_t)packet[11] << 8) |
                      ((uint32_t)packet[12] << 16);
    uint8_t aggregate = NUPHYBAR_UNASSIGNED;
    for (uint8_t i = 0; i < NUPHYBAR_SLOT_COUNT; i++) {
        slots[i] = (uint8_t)((packed >> (i * 3)) & 0x07);
        if (slots[i] > NUPHYBAR_ERROR) return false;
        if (slots[i] == NUPHYBAR_ERROR) aggregate = NUPHYBAR_ERROR;
        else if (aggregate != NUPHYBAR_ERROR && slots[i] == NUPHYBAR_REQUIRES_INPUT)
            aggregate = NUPHYBAR_REQUIRES_INPUT;
        else if (aggregate < NUPHYBAR_REQUIRES_INPUT && slots[i] == NUPHYBAR_THINKING)
            aggregate = NUPHYBAR_THINKING;
        else if (aggregate != NUPHYBAR_THINKING && aggregate < NUPHYBAR_COMPLETE &&
                 slots[i] == NUPHYBAR_COMPLETE)
            aggregate = NUPHYBAR_COMPLETE;
        else if (aggregate == NUPHYBAR_UNASSIGNED && slots[i] == NUPHYBAR_IDLE)
            aggregate = NUPHYBAR_IDLE;
    }
    return aggregate == packet[9];
}

nuphybar_receive_result_t nuphybar_receive(
    nuphybar_state_t *state,
    const uint8_t packet[NUPHYBAR_PACKET_SIZE],
    uint32_t now,
    uint8_t acknowledgment[NUPHYBAR_PACKET_SIZE]) {
    if (packet[0] != NUPHYBAR_MAGIC || packet[1] != NUPHYBAR_VERSION ||
        packet[15] != nuphybar_crc8(packet, 15) ||
        packet[2] < NUPHYBAR_SNAPSHOT || packet[2] > NUPHYBAR_DISABLE ||
        ((packet[3] & 0x0Fu) & (uint8_t)~NUPHYBAR_KNOWN_FEATURES) != 0 || packet[13] == 0) {
        clear_runtime(state);
        return NUPHYBAR_PACKET_INVALID;
    }

    uint32_t generation = read_u32(&packet[4]);
    if (packet[2] == NUPHYBAR_HEARTBEAT) {
        if (state->mode != NUPHYBAR_ACTIVE || !state->has_generation ||
            generation != state->generation) return NUPHYBAR_PACKET_IGNORED;
        state->lease_deadline = now + ((uint32_t)packet[13] * 1000u);
        encode_ack(generation, acknowledgment);
        return NUPHYBAR_PACKET_ACCEPTED;
    }

    if (state->has_generation && !generation_is_newer(generation, state->generation))
        return NUPHYBAR_PACKET_IGNORED;

    if (packet[2] == NUPHYBAR_DISABLE) {
        clear_runtime(state);
        state->generation = generation;
        state->has_generation = true;
        encode_ack(generation, acknowledgment);
        return NUPHYBAR_PACKET_ACCEPTED;
    }

    uint8_t slots[NUPHYBAR_SLOT_COUNT];
    bool task_switching = (packet[3] & NUPHYBAR_FEATURE_TASK_SWITCHING) != 0;
    /* These marker ranges sit above every valid legacy trigger position.
     * They therefore cannot collide with either a normal legacy trigger or
     * its bit-7 zero-brightness form. */
    bool active_count_marker = (packet[14] & 0xF0u) == 0x70u ||
        (packet[14] & 0xF0u) == 0xF0u;
    active_count_marker = active_count_marker &&
        (packet[14] & 0x0Fu) < NUPHYBAR_SLOT_COUNT;
    uint8_t active_key_count = active_count_marker
        ? (uint8_t)((packet[14] & 0x0Fu) + 1u) : NUPHYBAR_SLOT_COUNT;
    bool brightness_off = (active_count_marker && (packet[14] & 0xF0u) == 0xF0u) ||
        packet[14] == 0xFE ||
        (!active_count_marker && packet[14] != NUPHYBAR_TRIGGER_NONE &&
            (packet[14] & 0x80u));
    uint8_t trigger = active_count_marker ? NUPHYBAR_TRIGGER_NONE : packet[14];
    if (packet[14] == 0xFE) trigger = NUPHYBAR_TRIGGER_NONE;
    else if (brightness_off) trigger &= 0x7Fu;
    bool trigger_is_number = trigger >= 19 && trigger <= 24;
    bool decoded = decode_snapshot(packet, slots);
    if (!decoded ||
        !(packet[3] & NUPHYBAR_FEATURE_ENABLED) ||
        (packet[8] != NUPHYBAR_SELECTED_NONE && packet[8] >= NUPHYBAR_SLOT_COUNT) ||
        (packet[8] != NUPHYBAR_SELECTED_NONE && packet[8] >= active_key_count) ||
        (packet[8] != NUPHYBAR_SELECTED_NONE &&
         slots[packet[8]] == NUPHYBAR_UNASSIGNED) ||
        active_key_count > NUPHYBAR_SLOT_COUNT ||
        (task_switching && trigger != NUPHYBAR_TRIGGER_NONE &&
            (trigger > NUPHYBAR_MAX_TRIGGER_POSITION || trigger_is_number)) ||
        (!task_switching && trigger != NUPHYBAR_TRIGGER_NONE)) {
        clear_runtime(state);
        return NUPHYBAR_PACKET_INVALID;
    }

    memcpy(state->slots, slots, sizeof(slots));
    state->mode = NUPHYBAR_ACTIVE;
    state->generation = generation;
    state->has_generation = true;
    state->features = packet[3] & 0x0Fu;
    state->brightness_level = packet[3] >> 4;
    state->active_key_count = active_key_count;
    if (brightness_off) state->brightness_level = 0;
    else if (state->brightness_level == 0) state->brightness_level = 15;
    nuphybar_selection_transition_update(
        &state->selection_transition,
        state->selected_slot,
        packet[8],
        now);
    state->selected_slot = packet[8];
    state->aggregate_state = packet[9];
    state->trigger_position = trigger;
    if (!(state->features & NUPHYBAR_FEATURE_TASK_SWITCHING))
        state->trigger_position = NUPHYBAR_TRIGGER_NONE;
    state->lease_deadline = now + ((uint32_t)packet[13] * 1000u);
    encode_ack(generation, acknowledgment);
    return NUPHYBAR_PACKET_ACCEPTED;
}

bool nuphybar_tick(nuphybar_state_t *state, uint32_t now) {
    if (state->mode == NUPHYBAR_ACTIVE && deadline_reached(now, state->lease_deadline)) {
        clear_runtime(state);
        return true;
    }
    return false;
}

void nuphybar_fail_open(nuphybar_state_t *state) {
    clear_runtime(state);
}

bool nuphybar_renew_lease(nuphybar_state_t *state, uint32_t now, uint8_t lease_seconds) {
    if (state->mode != NUPHYBAR_ACTIVE || lease_seconds == 0) return false;
    state->lease_deadline = now + ((uint32_t)lease_seconds * 1000u);
    return true;
}

static nuphybar_rgb_t state_color(uint8_t state) {
    switch (state) {
        case NUPHYBAR_IDLE:
            return (nuphybar_rgb_t){
                NUPHYBAR_IDLE_CHANNEL,
                NUPHYBAR_IDLE_CHANNEL,
                NUPHYBAR_IDLE_CHANNEL,
            };
        case NUPHYBAR_THINKING: return (nuphybar_rgb_t){48, 79, 255};
        case NUPHYBAR_COMPLETE: return (nuphybar_rgb_t){0, 255, 76};
        case NUPHYBAR_REQUIRES_INPUT: return (nuphybar_rgb_t){255, 109, 0};
        case NUPHYBAR_ERROR: return (nuphybar_rgb_t){255, 0, 51};
        default: return (nuphybar_rgb_t){0, 0, 0};
    }
}

static void apply_user_brightness(const nuphybar_state_t *state, nuphybar_rgb_t *color) {
    uint16_t brightness = (uint16_t)state->brightness_level * 17u;
    color->red = (uint8_t)(((uint16_t)color->red * brightness) / 255u);
    color->green = (uint8_t)(((uint16_t)color->green * brightness) / 255u);
    color->blue = (uint8_t)(((uint16_t)color->blue * brightness) / 255u);
}

bool nuphybar_slot_color(
    const nuphybar_state_t *state,
    uint8_t slot,
    uint32_t now,
    nuphybar_rgb_t *color) {
    if (state->mode != NUPHYBAR_ACTIVE ||
        !(state->features & NUPHYBAR_FEATURE_SLOT_LIGHTS) ||
        slot >= NUPHYBAR_SLOT_COUNT || slot >= state->active_key_count ||
        state->slots[slot] == NUPHYBAR_UNASSIGNED) return false;
    *color = state_color(state->slots[slot]);
    uint8_t brightness = nuphybar_slot_animation_brightness(
        &state->selection_transition, state->selected_slot, slot, now);
    color->red = (uint8_t)(((uint16_t)color->red * brightness) / 255);
    color->green = (uint8_t)(((uint16_t)color->green * brightness) / 255);
    color->blue = (uint8_t)(((uint16_t)color->blue * brightness) / 255);
    apply_user_brightness(state, color);
    return true;
}

bool nuphybar_status_color(
    const nuphybar_state_t *state,
    uint8_t pixel,
    uint32_t now,
    nuphybar_rgb_t *color) {
    if (state->mode != NUPHYBAR_ACTIVE ||
        !(state->features & NUPHYBAR_FEATURE_STATUS_BAR) || pixel >= 5 ||
        state->aggregate_state == NUPHYBAR_UNASSIGNED ||
        state->aggregate_state == NUPHYBAR_IDLE) return false;

    *color = state_color(state->aggregate_state);
    uint8_t brightness;
    if (state->aggregate_state == NUPHYBAR_THINKING) {
        brightness = triangle(
            now + ((uint32_t)pixel * 120u),
            1000,
            NUPHYBAR_STATUS_ANIMATION_MINIMUM);
    } else if (state->aggregate_state == NUPHYBAR_COMPLETE) {
        brightness = triangle(now, 1800, NUPHYBAR_STATUS_ANIMATION_MINIMUM);
    } else {
        uint16_t phase = (uint16_t)(now % 1000u);
        brightness = (phase < 130u || (phase >= 240u && phase < 370u)) ? 255 : 56;
    }
    color->red = (uint8_t)(((uint16_t)color->red * brightness) / 255);
    color->green = (uint8_t)(((uint16_t)color->green * brightness) / 255);
    color->blue = (uint8_t)(((uint16_t)color->blue * brightness) / 255);
    return true;
}

void nuphybar_apply_stock_side_brightness(nuphybar_rgb_t *color, uint8_t level) {
    uint16_t multiplier = (uint16_t)level + 1u;
    color->red = (uint8_t)(((uint16_t)color->red * multiplier) >> 8);
    color->green = (uint8_t)(((uint16_t)color->green * multiplier) >> 8);
    color->blue = (uint8_t)(((uint16_t)color->blue * multiplier) >> 8);
}

uint8_t nuphybar_battery_segments(uint8_t percent) {
    if (percent > 100) percent = 100;
    return percent == 0 ? 0 : (uint8_t)((percent + 19u) / 20u);
}
