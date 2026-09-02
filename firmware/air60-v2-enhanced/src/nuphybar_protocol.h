/* SPDX-License-Identifier: GPL-2.0-or-later */
#pragma once

#include <stdbool.h>
#include <stdint.h>

#define NUPHYBAR_PACKET_SIZE 16
#define NUPHYBAR_SLOT_COUNT 6
#define NUPHYBAR_VERSION 2
#define NUPHYBAR_SELECTED_NONE 0xFFu
#define NUPHYBAR_FEATURE_ENABLED (1u << 0)
#define NUPHYBAR_FEATURE_SLOT_LIGHTS (1u << 1)
#define NUPHYBAR_FEATURE_STATUS_BAR (1u << 2)
#define NUPHYBAR_FEATURE_TASK_SWITCHING (1u << 3)
#define NUPHYBAR_IDLE_CHANNEL 12u
#define NUPHYBAR_SELECTED_BREATHE_MINIMUM 32u
#define NUPHYBAR_SELECTED_BREATHE_PERIOD_MS 3000u
#define NUPHYBAR_SELECTION_RELEASE_MS 400u
#define NUPHYBAR_STATUS_ANIMATION_MINIMUM 32u

typedef enum {
    NUPHYBAR_ORDINARY = 0,
    NUPHYBAR_ACTIVE = 1,
} nuphybar_mode_t;

typedef enum {
    NUPHYBAR_UNASSIGNED = 0,
    NUPHYBAR_IDLE = 1,
    NUPHYBAR_THINKING = 2,
    NUPHYBAR_COMPLETE = 3,
    NUPHYBAR_REQUIRES_INPUT = 4,
    NUPHYBAR_ERROR = 5,
} nuphybar_slot_state_t;

typedef enum {
    NUPHYBAR_PACKET_INVALID = 0,
    NUPHYBAR_PACKET_IGNORED = 1,
    NUPHYBAR_PACKET_ACCEPTED = 2,
} nuphybar_receive_result_t;

typedef struct {
    uint8_t red;
    uint8_t green;
    uint8_t blue;
} nuphybar_rgb_t;

typedef struct {
    uint32_t started_ms;
    uint32_t selected_started_ms;
    uint8_t outgoing_slot;
    uint8_t starting_brightness;
    bool active;
} nuphybar_selection_transition_t;

typedef struct {
    nuphybar_mode_t mode;
    uint32_t generation;
    bool has_generation;
    uint8_t features;
    uint8_t slots[NUPHYBAR_SLOT_COUNT];
    uint8_t selected_slot;
    uint8_t aggregate_state;
    uint8_t trigger_position;
    uint8_t brightness_level;
    uint8_t active_key_count;
    uint32_t lease_deadline;
    nuphybar_selection_transition_t selection_transition;
} nuphybar_state_t;

void nuphybar_state_init(nuphybar_state_t *state);
uint8_t nuphybar_crc8(const uint8_t *bytes, uint8_t length);
nuphybar_receive_result_t nuphybar_receive(
    nuphybar_state_t *state,
    const uint8_t packet[NUPHYBAR_PACKET_SIZE],
    uint32_t now,
    uint8_t acknowledgment[NUPHYBAR_PACKET_SIZE]);
bool nuphybar_tick(nuphybar_state_t *state, uint32_t now);
void nuphybar_fail_open(nuphybar_state_t *state);
bool nuphybar_renew_lease(nuphybar_state_t *state, uint32_t now, uint8_t lease_seconds);
void nuphybar_selection_transition_reset(nuphybar_selection_transition_t *transition);
void nuphybar_selection_transition_update(
    nuphybar_selection_transition_t *transition,
    uint8_t previous_slot,
    uint8_t selected_slot,
    uint32_t now);
uint8_t nuphybar_selected_brightness(uint32_t elapsed_ms);
uint8_t nuphybar_slot_animation_brightness(
    const nuphybar_selection_transition_t *transition,
    uint8_t selected_slot,
    uint8_t slot,
    uint32_t now);
bool nuphybar_slot_is_releasing(
    const nuphybar_selection_transition_t *transition,
    uint8_t slot,
    uint32_t now);
bool nuphybar_slot_color(
    const nuphybar_state_t *state,
    uint8_t slot,
    uint32_t now,
    nuphybar_rgb_t *color);
bool nuphybar_status_color(
    const nuphybar_state_t *state,
    uint8_t pixel,
    uint32_t now,
    nuphybar_rgb_t *color);
void nuphybar_apply_stock_side_brightness(nuphybar_rgb_t *color, uint8_t level);
uint8_t nuphybar_battery_segments(uint8_t percent);
