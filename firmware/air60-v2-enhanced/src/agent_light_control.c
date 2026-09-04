/* SPDX-License-Identifier: GPL-2.0-or-later */
#include "agent_light_control.h"

#include "nuphybar_protocol.h"

#include <string.h>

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

uint8_t agent_control_encode_frame(
    agent_control_frame_type_t type,
    uint8_t nonce,
    const uint8_t *payload,
    uint8_t payload_length,
    uint8_t *symbols,
    uint8_t symbol_capacity) {
    uint8_t required = (uint8_t)(AGENT_CONTROL_SYNC_SIZE +
        (payload_length + 5u) * 3u);
    if ((type != AGENT_CONTROL_HELLO && type != AGENT_CONTROL_COMMIT_RECEIPT &&
         type != AGENT_CONTROL_AGENT_KEY_V3) ||
        payload_length > AGENT_CONTROL_MAX_PAYLOAD || symbol_capacity < required)
        return 0;

    static const uint8_t sync[AGENT_CONTROL_SYNC_SIZE] = {7, 0, 7, 0};
    memcpy(symbols, sync, sizeof(sync));
    uint8_t frame[5u + AGENT_CONTROL_MAX_PAYLOAD];
    frame[0] = AGENT_CONTROL_SCHEMA;
    frame[1] = (uint8_t)type;
    frame[2] = payload_length;
    frame[3] = nonce;
    if (payload_length > 0u) memcpy(&frame[4], payload, payload_length);
    frame[4u + payload_length] = nuphybar_crc8(
        frame, (uint8_t)(4u + payload_length));

    uint8_t output = AGENT_CONTROL_SYNC_SIZE;
    for (uint8_t index = 0; index < (uint8_t)(payload_length + 5u); index++) {
        symbols[output++] = (frame[index] >> 6) & 3u;
        symbols[output++] = (frame[index] >> 3) & 7u;
        symbols[output++] = frame[index] & 7u;
    }
    return output;
}

uint8_t agent_control_encode_agent_key_v3(
    uint8_t key,
    uint32_t generation,
    uint16_t event_sequence,
    uint16_t firmware_boot_id,
    uint8_t *symbols,
    uint8_t symbol_capacity) {
    if (key >= 10u) return 0;
    uint8_t payload[9];
    payload[0] = key;
    write_u32(&payload[1], generation);
    write_u16(&payload[5], event_sequence);
    write_u16(&payload[7], firmware_boot_id);
    return agent_control_encode_frame(
        AGENT_CONTROL_AGENT_KEY_V3, 0u, payload, sizeof(payload),
        symbols, symbol_capacity);
}

uint8_t agent_control_encode_hello(
    const agent_light_transport_t *transport,
    uint8_t nonce,
    uint8_t *symbols,
    uint8_t symbol_capacity) {
    uint8_t payload[AGENT_CONTROL_MAX_PAYLOAD] = {
        AGENT_CONTROL_SCHEMA,
        (uint8_t)transport->firmware_boot_id,
        (uint8_t)(transport->firmware_boot_id >> 8),
        (uint8_t)transport->capability,
        (uint8_t)NUPHYBAR_FIRMWARE_BUILD_ID,
        (uint8_t)(NUPHYBAR_FIRMWARE_BUILD_ID >> 8),
        (uint8_t)(NUPHYBAR_FIRMWARE_BUILD_ID >> 16),
        (uint8_t)(NUPHYBAR_FIRMWARE_BUILD_ID >> 24),
        AGENT_CONTROL_CAPABILITY_AGENT_WIRE_V2 | 0x04u,
    };
    return agent_control_encode_frame(
        AGENT_CONTROL_HELLO, nonce, payload, sizeof(payload), symbols, symbol_capacity);
}

uint8_t agent_control_encode_commit_receipt(
    const agent_light_transport_t *transport,
    uint8_t nonce,
    uint8_t *symbols,
    uint8_t symbol_capacity) {
    uint16_t digest = 0u;
    if (transport->last_commit_kind == AGENT_COMMIT_V3_STATE)
        digest = transport->v3.digest;
    else if (transport->last_commit_kind == AGENT_COMMIT_V2_CONFIGURATION)
        digest = agent_light_v2_configuration_digest(&transport->v2_state);
    else if (transport->last_commit_kind == AGENT_COMMIT_V2_SNAPSHOT ||
             transport->last_commit_kind == AGENT_COMMIT_V2_DELTA)
        digest = agent_light_v2_state_digest(&transport->v2_state);
    return agent_control_encode_commit_receipt_values(
        transport->commit_sequence, (uint8_t)transport->last_commit_kind,
        digest, nonce, symbols, symbol_capacity);
}

uint8_t agent_control_encode_commit_receipt_values(
    uint32_t commit_sequence,
    uint8_t commit_kind,
    uint16_t digest,
    uint8_t nonce,
    uint8_t *symbols,
    uint8_t symbol_capacity) {
    uint8_t payload[8];
    write_u32(payload, commit_sequence);
    payload[4] = commit_kind;
    write_u16(&payload[5], digest);
    /* The production control plane does not expose reject diagnostics. */
    payload[7] = 0xFFu;
    return agent_control_encode_frame(
        AGENT_CONTROL_COMMIT_RECEIPT, nonce,
        payload, sizeof(payload), symbols, symbol_capacity);
}
