/* SPDX-License-Identifier: GPL-2.0-or-later */
#include "agent_light_diagnostics.h"

#include <string.h>

static uint8_t diagnostic_crc8(const uint8_t *bytes, uint8_t length) {
    uint8_t crc = 0;
    for (uint8_t index = 0; index < length; index++) {
        crc ^= bytes[index];
        for (uint8_t bit = 0; bit < 8; bit++)
            crc = (crc & 0x80u) ? (uint8_t)((crc << 1) ^ 0x07u) : (uint8_t)(crc << 1);
    }
    return crc;
}

static void write_u16(uint8_t *bytes, uint16_t value) {
    bytes[0] = (uint8_t)value;
    bytes[1] = (uint8_t)(value >> 8);
}

static void write_u32(uint8_t *bytes, uint32_t value) {
    bytes[0] = (uint8_t)value;
    bytes[1] = (uint8_t)(value >> 8);
    bytes[2] = (uint8_t)(value >> 16);
    bytes[3] = (uint8_t)(value >> 24);
}

void agent_diagnostic_canonical_state(
    const agent_light_state_t *state,
    agent_wire_capability_t capability,
    uint8_t output[AGENT_DIAGNOSTIC_STATE_SIZE]) {
    memset(output, 0, AGENT_DIAGNOSTIC_STATE_SIZE);
    output[0] = AGENT_DIAGNOSTIC_SCHEMA;
    for (uint8_t key = 0; key < AGENT_LIGHT_KEY_COUNT; key++) {
        uint8_t shift = (uint8_t)((key * 2u) % 8u);
        output[1u + (key * 2u) / 8u] |= (uint8_t)(state->keys[key] & 3u) << shift;
    }
    output[4] = state->active_key_count;
    output[5] = state->features & 0x07u;
    output[6] = state->selected_key;
    for (uint8_t key = 0; key < AGENT_LIGHT_KEY_COUNT; key++) {
        if (!state->events[key].active) continue;
        output[7u + key / 8u] |= (uint8_t)(1u << (key % 8u));
        uint8_t shift = (uint8_t)((key * 2u) % 8u);
        output[9u + (key * 2u) / 8u] |= (uint8_t)(state->events[key].type & 3u) << shift;
    }
    output[12] = state->synced ? 1u : 0u;
    output[13] = (uint8_t)capability;
}

uint16_t agent_diagnostic_crc16(const uint8_t *bytes, uint8_t length) {
    uint16_t crc = 0xffffu;
    for (uint8_t index = 0; index < length; index++) {
        crc ^= (uint16_t)bytes[index] << 8;
        for (uint8_t bit = 0; bit < 8; bit++)
            crc = (crc & 0x8000u) ? (uint16_t)((crc << 1) ^ 0x1021u) : (uint16_t)(crc << 1);
    }
    return crc;
}

uint16_t agent_diagnostic_next_boot_id(
    uint32_t stored_record,
    uint16_t seed,
    uint32_t *updated_record) {
    bool legacy = (uint16_t)(stored_record >> 16) == 0x4E42u;
    bool valid = (uint8_t)(stored_record >> 24) == AGENT_DIAGNOSTIC_BOOT_RECORD_MAGIC;
    uint16_t previous = (legacy || valid) ? (uint16_t)stored_record : seed;
    uint8_t summary = valid && !legacy ? (uint8_t)(stored_record >> 16) : 0u;
    uint16_t next = (uint16_t)(previous + 1u);
    if (next == 0u) next = 1u;
    if (updated_record)
        *updated_record = ((uint32_t)AGENT_DIAGNOSTIC_BOOT_RECORD_MAGIC << 24) |
            ((uint32_t)summary << 16) | next;
    return next;
}

uint8_t agent_diagnostic_boot_summary(uint32_t stored_record) {
    if ((uint8_t)(stored_record >> 24) != AGENT_DIAGNOSTIC_BOOT_RECORD_MAGIC ||
        (uint16_t)(stored_record >> 16) == 0x4E42u) return 0u;
    return (uint8_t)(stored_record >> 16);
}

uint32_t agent_diagnostic_update_boot_summary(
    uint32_t stored_record,
    uint16_t boot_id,
    uint8_t summary) {
    (void)stored_record;
    return ((uint32_t)AGENT_DIAGNOSTIC_BOOT_RECORD_MAGIC << 24) |
        ((uint32_t)(summary & 0x7fu) << 16) | boot_id;
}

uint16_t agent_diagnostic_state_digest(
    const agent_light_state_t *state,
    agent_wire_capability_t capability) {
    uint8_t bytes[AGENT_DIAGNOSTIC_STATE_SIZE];
    agent_diagnostic_canonical_state(state, capability, bytes);
    return agent_diagnostic_crc16(bytes, AGENT_DIAGNOSTIC_STATE_SIZE);
}

static agent_state_t diagnostic_v2_project_state(uint8_t state) {
    switch (state) {
        case NUPHYBAR_THINKING: return AGENT_WORKING;
        case NUPHYBAR_REQUIRES_INPUT: return AGENT_WAITING;
        case NUPHYBAR_ERROR: return AGENT_ATTENTION;
        /* Idle, Complete and Unassigned are represented by the legacy base
         * value OFF. Complete is preserved below as an explicit event. */
        default: return AGENT_OFF;
    }
}

static void diagnostic_state_for_proof(
    const agent_light_transport_t *transport,
    agent_light_state_t *state) {
    if (!transport->v2_supported) {
        *state = transport->state;
        return;
    }
    memset(state, 0, sizeof(*state));
    state->active_key_count = transport->v2_state.active_key_count;
    state->features = transport->v2_state.features;
    state->selected_key = transport->v2_state.selected_slot;
    state->last_update_ms = transport->v2_state.last_update_ms;
    state->synced = agent_light_v2_authoritative(transport);
    for (uint8_t slot = 0; slot < AGENT_LIGHT_KEY_COUNT; slot++) {
        uint8_t value = NUPHYBAR_UNASSIGNED;
        if (slot < NUPHYBAR_SLOT_COUNT &&
            slot < transport->v2_state.active_key_count)
            value = transport->v2_state.slots[slot];
        state->keys[slot] = diagnostic_v2_project_state(value);
        if (value == NUPHYBAR_COMPLETE || value == NUPHYBAR_ERROR) {
            state->events[slot].active = state->synced;
            state->events[slot].type = value == NUPHYBAR_COMPLETE
                ? AGENT_EVENT_COMPLETE : AGENT_EVENT_ERROR;
            state->events[slot].deadline = 0u;
        }
    }
}

uint8_t agent_diagnostic_encode_frame(
    agent_diagnostic_frame_type_t type,
    uint8_t nonce,
    const uint8_t *payload,
    uint8_t payload_length,
    uint8_t *symbols,
    uint8_t symbol_capacity) {
    uint8_t required = (uint8_t)(AGENT_DIAGNOSTIC_SYNC_SIZE + (payload_length + 5u) * 3u);
    if (payload_length > AGENT_DIAGNOSTIC_MAX_PAYLOAD || symbol_capacity < required)
        return 0;

    static const uint8_t sync[AGENT_DIAGNOSTIC_SYNC_SIZE] = {7, 0, 7, 0};
    memcpy(symbols, sync, sizeof(sync));
    uint8_t frame[5u + AGENT_DIAGNOSTIC_MAX_PAYLOAD];
    frame[0] = AGENT_DIAGNOSTIC_SCHEMA;
    frame[1] = (uint8_t)type;
    frame[2] = payload_length;
    frame[3] = nonce;
    if (payload_length > 0) memcpy(&frame[4], payload, payload_length);
    frame[4u + payload_length] = diagnostic_crc8(frame, (uint8_t)(4u + payload_length));

    uint8_t output = AGENT_DIAGNOSTIC_SYNC_SIZE;
    for (uint8_t index = 0; index < (uint8_t)(payload_length + 5u); index++) {
        symbols[output++] = (frame[index] >> 6) & 3u;
        symbols[output++] = (frame[index] >> 3) & 7u;
        symbols[output++] = frame[index] & 7u;
    }
    return output;
}

uint8_t agent_diagnostic_encode_hello(
    const agent_light_transport_t *transport,
    uint8_t nonce,
    uint8_t *symbols,
    uint8_t symbol_capacity) {
    uint8_t payload[9] = {
        AGENT_DIAGNOSTIC_SCHEMA,
        (uint8_t)transport->firmware_boot_id,
        (uint8_t)(transport->firmware_boot_id >> 8),
        (uint8_t)transport->capability,
        0, 0, 0, 0,
        AGENT_DIAGNOSTIC_CAPABILITY_AGENT_WIRE_V2 |
            AGENT_DIAGNOSTIC_CAPABILITY_CAPTURE | 0x04u,
    };
    write_u32(&payload[4], AGENT_DIAGNOSTIC_FIRMWARE_BUILD_ID);
    return agent_diagnostic_encode_frame(
        AGENT_DIAGNOSTIC_HELLO, nonce, payload, sizeof(payload), symbols, symbol_capacity);
}

uint8_t agent_diagnostic_encode_commit_receipt(
    const agent_light_transport_t *transport,
    uint8_t nonce,
    uint8_t *symbols,
    uint8_t symbol_capacity) {
    uint16_t digest;
    if (transport->last_commit_kind == AGENT_COMMIT_V3_STATE)
        digest = transport->v3.digest;
    else if (transport->last_commit_kind == AGENT_COMMIT_V2_CONFIGURATION)
        digest = agent_light_v2_configuration_digest(&transport->v2_state);
    else if (transport->last_commit_kind == AGENT_COMMIT_V2_SNAPSHOT ||
             transport->last_commit_kind == AGENT_COMMIT_V2_DELTA)
        digest = agent_light_v2_state_digest(&transport->v2_state);
    else
        digest = agent_diagnostic_state_digest(
            &transport->state, transport->capability);
    uint8_t last_reject_reason = transport->has_last_reject_reason
        ? (uint8_t)transport->last_reject_reason : 0xffu;
    return agent_diagnostic_encode_commit_receipt_values(
        transport->commit_sequence, (uint8_t)transport->last_commit_kind,
        digest, last_reject_reason, nonce, symbols, symbol_capacity);
}

uint8_t agent_diagnostic_encode_commit_receipt_values(
    uint32_t commit_sequence,
    uint8_t commit_kind,
    uint16_t digest,
    uint8_t last_reject_reason,
    uint8_t nonce,
    uint8_t *symbols,
    uint8_t symbol_capacity) {
    uint8_t payload[8];
    write_u32(payload, commit_sequence);
    payload[4] = commit_kind;
    write_u16(&payload[5], digest);
    payload[7] = last_reject_reason;
    return agent_diagnostic_encode_frame(
        AGENT_DIAGNOSTIC_COMMIT_RECEIPT, nonce,
        payload, sizeof(payload), symbols, symbol_capacity);
}

uint8_t agent_diagnostic_encode_state_proof(
    const agent_light_transport_t *transport,
    uint32_t now,
    uint8_t nonce,
    uint8_t *symbols,
    uint8_t symbol_capacity) {
    uint8_t payload[AGENT_DIAGNOSTIC_STATE_PROOF_V2_SIZE];
    agent_diagnostic_state_proof_payload(transport, now, payload);
    uint8_t payload_length = transport->v2_supported
        ? AGENT_DIAGNOSTIC_STATE_PROOF_V2_SIZE
        : AGENT_DIAGNOSTIC_STATE_PROOF_LEGACY_SIZE;
    return agent_diagnostic_encode_frame(
        AGENT_DIAGNOSTIC_STATE_PROOF, nonce,
        payload, payload_length, symbols, symbol_capacity);
}

void agent_diagnostic_state_proof_payload(
    const agent_light_transport_t *transport,
    uint32_t now,
    uint8_t output[AGENT_DIAGNOSTIC_STATE_PROOF_V2_SIZE]) {
    agent_light_state_t state;
    diagnostic_state_for_proof(transport, &state);
    agent_diagnostic_canonical_state(&state, transport->capability, output);
    write_u32(&output[14], transport->commit_sequence);
    for (uint8_t key = 0; key < AGENT_LIGHT_KEY_COUNT; key++) {
        const agent_event_t *event = &state.events[key];
        uint32_t remaining = event->active && event->deadline != 0u &&
            (int32_t)(event->deadline - now) > 0
            ? event->deadline - now : 0;
        uint32_t units = remaining == 0 ? 0 : (remaining + 99u) / 100u;
        output[18u + key] = units > 255u ? 255u : (uint8_t)units;
    }
    if (transport->v2_supported) {
        write_u16(&output[28], agent_light_v2_state_digest(&transport->v2_state));
        output[30] = (agent_light_v2_authoritative(transport) ? 1u : 0u) |
            (transport->v2_state.synced ? 2u : 0u) |
            (uint8_t)((transport->v2_state.selected_slot == AGENT_LIGHT_SELECTED_NONE
                ? 7u : transport->v2_state.selected_slot) << 2u);
        output[31] = (uint8_t)(transport->v2_state.active_key_count & 7u) |
            (uint8_t)((transport->v2_state.brightness_level & 0x0fu) << 3u);
    }
}

void agent_diagnostic_capture_counters(
    const agent_light_transport_t *transport,
    agent_diagnostic_counter_snapshot_t *snapshot) {
    memset(snapshot, 0, sizeof(*snapshot));
    snapshot->pages[0][0] = transport->observed_raw_changes;
    snapshot->pages[0][1] = transport->accepted_packets;
    snapshot->pages[0][2] = transport->rejected_packets;
    snapshot->pages[0][3] = transport->commit_sequence;
    snapshot->pages[0][4] = transport->wake_count;
    snapshot->pages[0][5] = transport->wire_slow_transitions;
    snapshot->pages[0][6] = transport->state_expirations;
    snapshot->pages[1][0] = transport->committed_metadata;
    snapshot->pages[1][1] = transport->committed_snapshots;
    snapshot->pages[1][2] = transport->committed_deltas;
    snapshot->pages[1][3] = transport->committed_events;
    snapshot->pages[1][4] = transport->release_count;
    snapshot->pages[1][5] = transport->dropped_diagnostic_frames;
    snapshot->pages[1][6] = transport->last_commit_tick;
    for (uint8_t index = 0; index < 7; index++)
        snapshot->pages[2][index] = transport->rejected_packets_by_reason[index];
    snapshot->pages[3][0] = transport->rejected_packets_by_reason[7];
    snapshot->pages[3][1] = transport->rejected_packets_by_reason[8];
    snapshot->pages[3][2] = transport->rejected_packets_by_reason[9];
    snapshot->pages[3][3] = transport->last_logical;
    snapshot->pages[3][4] = transport->has_last_reject_reason
        ? (uint32_t)transport->last_reject_reason : 0xffffffffu;
    snapshot->pages[3][5] = transport->has_last_reject_reason ? 1u : 0u;
    snapshot->pages[3][6] = transport->diagnostic_mode ? 1u : 0u;
    snapshot->pages[4][0] = transport->v2_hello_count;
    snapshot->pages[4][1] = transport->v2_committed_snapshots;
    snapshot->pages[4][2] = transport->v2_committed_deltas;
    snapshot->pages[4][3] = transport->v2_committed_configurations;
    snapshot->pages[4][4] = transport->v2_state_expirations;
    snapshot->pages[4][5] = transport->v2_release_count;
    snapshot->pages[4][6] = transport->v2_state.last_update_ms;
}

uint8_t agent_diagnostic_encode_counter_snapshot(
    const agent_diagnostic_counter_snapshot_t *snapshot,
    uint8_t page,
    uint8_t nonce,
    uint8_t *symbols,
    uint8_t symbol_capacity) {
    if (page >= AGENT_DIAGNOSTIC_COUNTER_PAGE_COUNT) return 0;
    uint8_t payload[29] = {page};
    for (uint8_t index = 0; index < 7; index++)
        write_u32(&payload[1u + index * 4u], snapshot->pages[page][index]);
    return agent_diagnostic_encode_frame(
        AGENT_DIAGNOSTIC_COUNTERS, nonce,
        payload, sizeof(payload), symbols, symbol_capacity);
}

uint8_t agent_diagnostic_encode_counters(
    const agent_light_transport_t *transport,
    uint8_t page,
    uint8_t nonce,
    uint8_t *symbols,
    uint8_t symbol_capacity) {
    agent_diagnostic_counter_snapshot_t snapshot;
    agent_diagnostic_capture_counters(transport, &snapshot);
    return agent_diagnostic_encode_counter_snapshot(
        &snapshot, page, nonce, symbols, symbol_capacity);
}

uint8_t agent_diagnostic_encode_render_proof(
    agent_light_transport_t *transport,
    uint8_t slot,
    uint32_t now,
    uint8_t nonce,
    uint8_t *symbols,
    uint8_t symbol_capacity) {
    agent_render_proof_t proof;
    if (slot >= AGENT_LIGHT_KEY_COUNT) return 0;
    agent_light_render_proof(transport, slot, now, &proof);
    return agent_diagnostic_encode_render_snapshot(
        &proof, nonce, symbols, symbol_capacity);
}

uint8_t agent_diagnostic_encode_render_snapshot(
    const agent_render_proof_t *proof,
    uint8_t nonce,
    uint8_t *symbols,
    uint8_t symbol_capacity) {
    uint8_t payload[23];
    agent_diagnostic_render_proof_payload(proof, payload);
    return agent_diagnostic_encode_frame(
        AGENT_DIAGNOSTIC_RENDER_PROOF, nonce,
        payload, sizeof(payload), symbols, symbol_capacity);
}

void agent_diagnostic_render_proof_payload(
    const agent_render_proof_t *proof,
    uint8_t payload[23]) {
    payload[0] = proof->slot;
    payload[1] = (uint8_t)proof->owner;
    payload[2] = (uint8_t)proof->layer;
    payload[3] = (uint8_t)proof->semantic_state;
    payload[4] = proof->event_active ? 1u : 0u;
    payload[5] = (uint8_t)proof->event_type;
    payload[6] = proof->selected ? 1u : 0u;
    payload[7] = (uint8_t)proof->effect;
    payload[8] = proof->rgb_before_scale.red;
    payload[9] = proof->rgb_before_scale.green;
    payload[10] = proof->rgb_before_scale.blue;
    payload[11] = proof->brightness_scale;
    payload[12] = proof->rgb_after_scale.red;
    payload[13] = proof->rgb_after_scale.green;
    payload[14] = proof->rgb_after_scale.blue;
    write_u32(&payload[15], proof->render_sequence);
    write_u32(&payload[19], proof->last_pwm_flush_tick);
}
