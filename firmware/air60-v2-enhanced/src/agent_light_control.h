/* SPDX-License-Identifier: GPL-2.0-or-later */
#pragma once

#include "agent_light_transport.h"

/* The v2 control plane is present in both production and diagnostics builds.
 * It uses the descriptor-defined 0x9D...0xA4 usages and the same framed
 * symbols as the optional diagnostics stream, but carries only capability and
 * commit receipts. State/render/counter capture remains diagnostics-only. */
#define AGENT_CONTROL_SCHEMA 1u
#define AGENT_CONTROL_MAX_PAYLOAD 9u
#define AGENT_CONTROL_SYNC_SIZE 4u
#define AGENT_CONTROL_MAX_SYMBOLS \
    (AGENT_CONTROL_SYNC_SIZE + (5u + AGENT_CONTROL_MAX_PAYLOAD) * 3u)
#define AGENT_CONTROL_CAPABILITY_AGENT_WIRE_V2 (1u << 0)
#define AGENT_CONTROL_CAPABILITY_DIAGNOSTICS (1u << 1)
#ifndef NUPHYBAR_FIRMWARE_BUILD_ID
#    define NUPHYBAR_FIRMWARE_BUILD_ID 0x20260830u
#endif

typedef enum {
    AGENT_CONTROL_HELLO = 1,
    AGENT_CONTROL_COMMIT_RECEIPT = 2,
    /* Codec only: do not emit until the complete BLE v3 runtime is negotiated. */
    AGENT_CONTROL_AGENT_KEY_V3 = 7,
} agent_control_frame_type_t;

/* Returns zero if the payload is too large or output capacity is insufficient. */
uint8_t agent_control_encode_frame(
    agent_control_frame_type_t type,
    uint8_t nonce,
    const uint8_t *payload,
    uint8_t payload_length,
    uint8_t *symbols,
    uint8_t symbol_capacity);
uint8_t agent_control_encode_hello(
    const agent_light_transport_t *transport,
    uint8_t nonce,
    uint8_t *symbols,
    uint8_t symbol_capacity);
uint8_t agent_control_encode_agent_key_v3(
    uint8_t key,
    uint32_t generation,
    uint16_t event_sequence,
    uint16_t firmware_boot_id,
    uint8_t *symbols,
    uint8_t symbol_capacity);
uint8_t agent_control_encode_commit_receipt(
    const agent_light_transport_t *transport,
    uint8_t nonce,
    uint8_t *symbols,
    uint8_t symbol_capacity);
uint8_t agent_control_encode_commit_receipt_values(
    uint32_t commit_sequence,
    uint8_t commit_kind,
    uint16_t digest,
    uint8_t nonce,
    uint8_t *symbols,
    uint8_t symbol_capacity);
