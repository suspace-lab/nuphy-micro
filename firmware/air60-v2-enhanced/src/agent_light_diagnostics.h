/* SPDX-License-Identifier: GPL-2.0-or-later */
#pragma once

#include "agent_light_transport.h"

#define AGENT_DIAGNOSTIC_SCHEMA 1u
#define AGENT_DIAGNOSTIC_STATE_SIZE 14u
#define AGENT_DIAGNOSTIC_MAX_PAYLOAD 32u
#ifndef AGENT_DIAGNOSTIC_COUNTER_PAGE_COUNT
#define AGENT_DIAGNOSTIC_COUNTER_PAGE_COUNT 5u
#endif
#define AGENT_DIAGNOSTIC_STATE_PROOF_LEGACY_SIZE 28u
#define AGENT_DIAGNOSTIC_STATE_PROOF_V2_SIZE 32u
#define AGENT_DIAGNOSTIC_SYNC_SIZE 4u
#define AGENT_DIAGNOSTIC_MAX_SYMBOLS \
    (AGENT_DIAGNOSTIC_SYNC_SIZE + (5u + AGENT_DIAGNOSTIC_MAX_PAYLOAD) * 3u)
#ifndef NUPHYBAR_FIRMWARE_BUILD_ID
/* Host tests do not run through the QMK build wrapper. Production firmware
 * overrides this fallback with a deterministic source-content fingerprint. */
#define NUPHYBAR_FIRMWARE_BUILD_ID 0x20260829u
#endif
#define AGENT_DIAGNOSTIC_FIRMWARE_BUILD_ID NUPHYBAR_FIRMWARE_BUILD_ID
#define AGENT_DIAGNOSTIC_BOOT_RECORD_MAGIC 0x4Eu
#define AGENT_DIAGNOSTIC_BLE_RAW_SEEN (1u << 0)
#define AGENT_DIAGNOSTIC_BLE_WAKE_QUALIFIED (1u << 1)
#define AGENT_DIAGNOSTIC_BLE_PACKET_ACCEPTED (1u << 2)
#define AGENT_DIAGNOSTIC_BLE_SNAPSHOT_COMMITTED (1u << 3)
#define AGENT_DIAGNOSTIC_BLE_PACKET_REJECTED (1u << 4)
#define AGENT_DIAGNOSTIC_BLE_SAFE_CAPABILITY (1u << 5)
#define AGENT_DIAGNOSTIC_BLE_FULL_CAPABILITY (1u << 6)
/* Optional byte 8 in HELLO payload. An eight-byte HELLO from an older
 * firmware remains valid and means this extension is unavailable. */
#define AGENT_DIAGNOSTIC_CAPABILITY_AGENT_WIRE_V2 (1u << 0)
#define AGENT_DIAGNOSTIC_CAPABILITY_CAPTURE (1u << 1)

typedef enum {
    AGENT_DIAGNOSTIC_HELLO = 1,
    AGENT_DIAGNOSTIC_COMMIT_RECEIPT = 2,
    AGENT_DIAGNOSTIC_STATE_PROOF = 3,
    AGENT_DIAGNOSTIC_RENDER_PROOF = 4,
    AGENT_DIAGNOSTIC_COUNTERS = 5,
    AGENT_DIAGNOSTIC_TRACE_CHUNK = 6,
} agent_diagnostic_frame_type_t;

typedef struct {
    uint32_t pages[AGENT_DIAGNOSTIC_COUNTER_PAGE_COUNT][7];
} agent_diagnostic_counter_snapshot_t;

void agent_diagnostic_canonical_state(
    const agent_light_state_t *state,
    agent_wire_capability_t capability,
    uint8_t output[AGENT_DIAGNOSTIC_STATE_SIZE]);
uint16_t agent_diagnostic_crc16(const uint8_t *bytes, uint8_t length);
uint16_t agent_diagnostic_state_digest(
    const agent_light_state_t *state,
    agent_wire_capability_t capability);
uint16_t agent_diagnostic_next_boot_id(
    uint32_t stored_record,
    uint16_t seed,
    uint32_t *updated_record);
uint8_t agent_diagnostic_boot_summary(uint32_t stored_record);
uint32_t agent_diagnostic_update_boot_summary(
    uint32_t stored_record,
    uint16_t boot_id,
    uint8_t summary);
void agent_diagnostic_state_proof_payload(
    const agent_light_transport_t *transport,
    uint32_t now,
    uint8_t output[AGENT_DIAGNOSTIC_STATE_PROOF_V2_SIZE]);
void agent_diagnostic_render_proof_payload(
    const agent_render_proof_t *proof,
    uint8_t output[23]);

/* Returns zero if the payload is too large or output capacity is insufficient. */
uint8_t agent_diagnostic_encode_frame(
    agent_diagnostic_frame_type_t type,
    uint8_t nonce,
    const uint8_t *payload,
    uint8_t payload_length,
    uint8_t *symbols,
    uint8_t symbol_capacity);
uint8_t agent_diagnostic_encode_hello(
    const agent_light_transport_t *transport,
    uint8_t nonce,
    uint8_t *symbols,
    uint8_t symbol_capacity);
uint8_t agent_diagnostic_encode_commit_receipt(
    const agent_light_transport_t *transport,
    uint8_t nonce,
    uint8_t *symbols,
    uint8_t symbol_capacity);
uint8_t agent_diagnostic_encode_commit_receipt_values(
    uint32_t commit_sequence,
    uint8_t commit_kind,
    uint16_t digest,
    uint8_t last_reject_reason,
    uint8_t nonce,
    uint8_t *symbols,
    uint8_t symbol_capacity);
uint8_t agent_diagnostic_encode_state_proof(
    const agent_light_transport_t *transport,
    uint32_t now,
    uint8_t nonce,
    uint8_t *symbols,
    uint8_t symbol_capacity);
uint8_t agent_diagnostic_encode_counters(
    const agent_light_transport_t *transport,
    uint8_t page,
    uint8_t nonce,
    uint8_t *symbols,
    uint8_t symbol_capacity);
void agent_diagnostic_capture_counters(
    const agent_light_transport_t *transport,
    agent_diagnostic_counter_snapshot_t *snapshot);
uint8_t agent_diagnostic_encode_counter_snapshot(
    const agent_diagnostic_counter_snapshot_t *snapshot,
    uint8_t page,
    uint8_t nonce,
    uint8_t *symbols,
    uint8_t symbol_capacity);
uint8_t agent_diagnostic_encode_render_proof(
    agent_light_transport_t *transport,
    uint8_t slot,
    uint32_t now,
    uint8_t nonce,
    uint8_t *symbols,
    uint8_t symbol_capacity);
uint8_t agent_diagnostic_encode_render_snapshot(
    const agent_render_proof_t *proof,
    uint8_t nonce,
    uint8_t *symbols,
    uint8_t symbol_capacity);
