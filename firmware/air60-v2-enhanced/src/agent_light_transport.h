/* SPDX-License-Identifier: GPL-2.0-or-later */
#pragma once

#include "nuphybar_protocol.h"
#include "agent_wire_v3.h"

#ifndef NUPHYBAR_DIAGNOSTICS_ENABLE
#    define NUPHYBAR_DIAGNOSTICS_ENABLE 1
#endif

#define AGENT_LIGHT_KEY_COUNT 10
/* v2 heartbeats are sent every three seconds by the App. Keep the receiver in
 * its fast 25 ms sampling mode across that cadence so a healthy session does
 * not pay a 450 ms LONG-WAKE reacquisition on every heartbeat. This is only a
 * sampling lease; v2 authority still expires independently at 20 seconds. */
#define AGENT_WIRE_FAST_TTL_MS 6000u
#define AGENT_STATE_TTL_MS 20000u
#define AGENT_WAKE_QUALIFY_MS 200u
#define AGENT_WAKE_RAW_MASK 0xFDu
#define AGENT_WAKE_RAW_VALUE 0xADu
#define AGENT_LIGHT_FEATURE_SLOT_LIGHTS (1u << 0)
#define AGENT_LIGHT_FEATURE_STATUS_BAR (1u << 1)
#define AGENT_LIGHT_FEATURE_TASK_SWITCHING (1u << 2)
#define AGENT_LIGHT_SELECTED_NONE 0xFFu

/* Agent Wire v2 reserves the previously undefined 7-bit logical range
 * 112...127. Legacy firmware rejects these values, so a v2 header cannot be
 * mistaken for a four-state delta/event. Payload logicals use the full 7-bit
 * range only after the enhanced firmware has advertised v2 in HELLO. */
#define AGENT_WIRE_V2_VERSION 2u
#define AGENT_WIRE_V2_RESERVED_FIRST 112u
#define AGENT_WIRE_V2_RESERVED_LAST 127u
#define AGENT_WIRE_V2_VERSION_MARKER 0x7Eu
#define AGENT_WIRE_V2_COMMIT_BASE 0x70u
#define AGENT_WIRE_V2_FULL_TRANSITION_SPACER 0x7Fu
#define AGENT_WIRE_V2_TYPE_HELLO 113u
#define AGENT_WIRE_V2_TYPE_SNAPSHOT 114u
#define AGENT_WIRE_V2_TYPE_DELTA 115u
#define AGENT_WIRE_V2_TYPE_CONFIGURATION 116u
#define AGENT_WIRE_V2_TYPE_RELEASE 117u
#define AGENT_WIRE_V2_TYPE_HEARTBEAT 118u
#define AGENT_WIRE_V2_STATE_TTL_MS 20000u
#ifndef AGENT_DIAGNOSTIC_COUNTER_PAGE_COUNT
#define AGENT_DIAGNOSTIC_COUNTER_PAGE_COUNT 5u
#endif

typedef enum {
    AGENT_WIRE_AUTO = 0,
    AGENT_WIRE_FULL_8BIT = 1,
    AGENT_WIRE_SAFE_5BIT = 2,
} agent_wire_capability_t;

typedef enum {
    AGENT_OFF = 0,
    AGENT_WORKING = 1,
    AGENT_WAITING = 2,
    AGENT_ATTENTION = 3,
} agent_state_t;

typedef enum {
    AGENT_EVENT_COMPLETE = 0,
    AGENT_EVENT_ERROR = 1,
    AGENT_EVENT_CANCELLED = 2,
    AGENT_EVENT_NOTIFICATION = 3,
} agent_event_type_t;

typedef enum {
    AGENT_REJECT_UNKNOWN_LOGICAL = 0,
    AGENT_REJECT_METADATA_RANGE,
    AGENT_REJECT_METADATA_ORDER,
    AGENT_REJECT_SNAPSHOT_ORDER,
    AGENT_REJECT_SNAPSHOT_CRC,
    AGENT_REJECT_SNAPSHOT_TIMEOUT,
    AGENT_REJECT_SAFE_PHASE_SYNC,
    AGENT_REJECT_DUPLICATE,
    AGENT_REJECT_EXPIRED_STATE,
    AGENT_REJECT_DIAGNOSTIC_REQUEST,
    AGENT_REJECT_REASON_COUNT,
} agent_reject_reason_t;

typedef struct {
    uint8_t kind;
    uint8_t option;
    uint8_t nonce;
} agent_diagnostic_request_t;

typedef enum {
    AGENT_COMMIT_METADATA = 1,
    AGENT_COMMIT_SNAPSHOT = 2,
    AGENT_COMMIT_DELTA = 3,
    AGENT_COMMIT_EVENT = 4,
    AGENT_COMMIT_RELEASE = 5,
    AGENT_COMMIT_V2_SNAPSHOT = 6,
    AGENT_COMMIT_V2_DELTA = 7,
    AGENT_COMMIT_V2_CONFIGURATION = 8,
    AGENT_COMMIT_V3_STATE = 9,
} agent_commit_kind_t;

typedef enum {
    AGENT_RENDER_OWNER_FACTORY = 0,
    AGENT_RENDER_OWNER_AGENT = 1,
} agent_render_owner_t;

typedef enum {
    AGENT_RENDER_LAYER_NONE = 0,
    AGENT_RENDER_LAYER_BASE = 1,
    AGENT_RENDER_LAYER_EVENT = 2,
    AGENT_RENDER_LAYER_SELECTED_OVERLAY = 3,
} agent_render_layer_t;

typedef enum {
    AGENT_RENDER_EFFECT_STEADY = 0,
    AGENT_RENDER_EFFECT_BREATHE = 1,
    AGENT_RENDER_EFFECT_DOUBLE_PULSE = 2,
    AGENT_RENDER_EFFECT_WAVE = 3,
    AGENT_RENDER_EFFECT_FACTORY = 4,
    AGENT_RENDER_EFFECT_RELEASE_FADE = 5,
} agent_render_effect_t;

typedef struct {
    uint8_t slot;
    agent_render_owner_t owner;
    agent_render_layer_t layer;
    agent_state_t semantic_state;
    bool event_active;
    agent_event_type_t event_type;
    bool selected;
    agent_render_effect_t effect;
    nuphybar_rgb_t rgb_before_scale;
    uint8_t brightness_scale;
    nuphybar_rgb_t rgb_after_scale;
    uint32_t render_sequence;
    uint32_t last_pwm_flush_tick;
} agent_render_proof_t;

typedef struct {
    bool active;
    agent_event_type_t type;
    uint32_t deadline;
} agent_event_t;

typedef struct {
    agent_state_t keys[AGENT_LIGHT_KEY_COUNT];
    agent_event_t events[AGENT_LIGHT_KEY_COUNT];
    uint32_t last_update_ms;
    uint8_t active_key_count;
    uint8_t features;
    uint8_t selected_key;
    bool synced;
    nuphybar_selection_transition_t selection_transition;
} agent_light_state_t;

typedef struct {
    uint8_t slots[NUPHYBAR_SLOT_COUNT];
    uint8_t selected_slot;
    uint8_t active_key_count;
    uint8_t features;
    uint8_t brightness_level;
    uint32_t last_update_ms;
    bool synced;
    nuphybar_selection_transition_t selection_transition;
} agent_light_v2_state_t;

typedef struct {
    agent_wire_capability_t capability;
    agent_light_state_t state;
    agent_light_v2_state_t v2_state;
    agent_wire_v3_t v3;
    uint8_t v2_frame_kind;
    uint8_t v2_fragment_count;
    uint8_t v2_expected_fragments;
    uint32_t v2_pending_payload;
    uint8_t v2_pending_bit_count;
    uint32_t v2_frame_deadline;
    bool v2_frame_pending;
    bool v2_supported;
    bool v2_authoritative;
    uint32_t v2_hello_count;
    bool hello_response_pending; /* Explicit HELLO reply, independent of state commits. */
    uint32_t v2_committed_snapshots;
    uint32_t v2_committed_deltas;
    uint32_t v2_committed_configurations;
    uint32_t v2_release_count;
    uint32_t v2_state_expirations;
    bool has_full_logical;
    uint8_t last_full_logical;
    bool has_safe_symbol;
    uint8_t last_safe_symbol;
    uint8_t safe_sync_count;
    uint8_t safe_chunks[3];
    uint8_t safe_chunk_count;
    uint8_t metadata_step;
    uint8_t pending_active_key_count;
    uint8_t pending_features;
    bool snapshot_pending;
    uint8_t snapshot_crc;
    uint8_t snapshot_fragment;
    uint32_t pending_snapshot;
    uint32_t snapshot_deadline;
    uint32_t wire_fast_deadline;
    uint32_t wake_candidate_started_ms;
    bool wire_fast;
    bool wake_candidate;
    bool wake_qualified;
    bool has_raw_byte;
    uint8_t last_raw_byte;
    uint32_t accepted_packets;
    uint32_t rejected_packets;
    uint32_t rejected_packets_by_reason[AGENT_REJECT_REASON_COUNT];
    uint32_t observed_raw_changes;
    uint32_t committed_metadata;
    uint32_t committed_snapshots;
    uint32_t committed_deltas;
    uint32_t committed_events;
    uint32_t release_count;
    uint32_t commit_sequence;
    uint32_t wake_count;
    uint32_t wire_slow_transitions;
    uint32_t state_expirations;
    uint32_t last_commit_tick;
    agent_commit_kind_t last_commit_kind;
    uint8_t last_logical;
    agent_reject_reason_t last_reject_reason;
    bool has_last_reject_reason;
    uint8_t diagnostic_step;
    uint8_t pending_diagnostic_args;
    uint32_t diagnostic_request_deadline;
    bool diagnostic_mode;
    uint8_t diagnostic_capture_id;
    uint32_t diagnostic_mode_deadline;
    bool diagnostic_abort_requested;
    uint8_t diagnostic_retain_expired_event_slot;
    uint8_t diagnostic_renderer_wrong_color_slot;
    bool has_diagnostic_request;
    agent_diagnostic_request_t diagnostic_request;
    uint16_t firmware_boot_id;
    uint32_t dropped_diagnostic_frames;
    agent_render_proof_t render_mirror[AGENT_LIGHT_KEY_COUNT];
    bool has_render_mirror[AGENT_LIGHT_KEY_COUNT];
} agent_light_transport_t;

void agent_light_transport_init(
    agent_light_transport_t *transport,
    agent_wire_capability_t capability);
void agent_light_feed_raw_byte(
    agent_light_transport_t *transport,
    uint8_t raw_byte,
    uint32_t now);
bool agent_light_tick(agent_light_transport_t *transport, uint32_t now);
void agent_light_release(agent_light_transport_t *transport);
uint16_t agent_light_poll_interval(
    const agent_light_transport_t *transport,
    uint32_t now);
bool agent_light_key_color(
    agent_light_transport_t *transport,
    uint8_t key,
    uint32_t now,
    nuphybar_rgb_t *color);
bool agent_light_v2_authoritative(const agent_light_transport_t *transport);
uint16_t agent_light_v2_configuration_digest(
    const agent_light_v2_state_t *state);
uint16_t agent_light_v2_state_digest(
    const agent_light_v2_state_t *state);
bool agent_light_v2_slot_controlled(
    const agent_light_transport_t *transport,
    uint8_t slot);
bool agent_light_v2_key_color(
    const agent_light_transport_t *transport,
    uint8_t key,
    uint32_t now,
    nuphybar_rgb_t *color);
bool agent_light_v2_status_color(
    const agent_light_transport_t *transport,
    uint8_t pixel,
    uint32_t now,
    nuphybar_rgb_t *color);
bool agent_light_status_color(
    const agent_light_transport_t *transport,
    uint8_t pixel,
    uint32_t now,
    nuphybar_rgb_t *color);
uint8_t agent_light_diagnostic_code(const agent_light_transport_t *transport);
uint8_t agent_light_snapshot_crc4(uint32_t packed);
bool agent_light_render_proof(
    agent_light_transport_t *transport,
    uint8_t key,
    uint32_t now,
    agent_render_proof_t *proof);
void agent_light_store_render_proof(
    agent_light_transport_t *transport,
    agent_render_proof_t *proof);
void agent_light_record_pwm_flush(agent_light_transport_t *transport, uint32_t now);
bool agent_light_take_diagnostic_request(
    agent_light_transport_t *transport,
    agent_diagnostic_request_t *request);
