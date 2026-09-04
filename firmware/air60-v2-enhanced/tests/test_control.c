/* SPDX-License-Identifier: GPL-2.0-or-later */
#include "agent_light_control.h"

#include <assert.h>
#include <stddef.h>
#include <stdint.h>

static uint8_t decode_byte(const uint8_t *symbols, uint8_t offset) {
    return (uint8_t)((symbols[offset] << 6) |
        (symbols[offset + 1u] << 3) | symbols[offset + 2u]);
}

static void assert_frame_header(
    const uint8_t *symbols,
    uint8_t expected_type,
    uint8_t expected_payload_length) {
    static const uint8_t sync[AGENT_CONTROL_SYNC_SIZE] = {7, 0, 7, 0};
    for (uint8_t index = 0; index < AGENT_CONTROL_SYNC_SIZE; index++)
        assert(symbols[index] == sync[index]);
    assert(decode_byte(symbols, AGENT_CONTROL_SYNC_SIZE) == AGENT_CONTROL_SCHEMA);
    assert(decode_byte(symbols, AGENT_CONTROL_SYNC_SIZE + 3u) == expected_type);
    assert(decode_byte(symbols, AGENT_CONTROL_SYNC_SIZE + 6u) == expected_payload_length);
}

int main(void) {
    agent_light_transport_t transport;
    agent_light_transport_init(&transport, AGENT_WIRE_FULL_8BIT);

    uint8_t symbols[AGENT_CONTROL_MAX_SYMBOLS];
    uint8_t count = agent_control_encode_hello(
        &transport, 0, symbols, sizeof(symbols));
    assert(count == 46u);
    assert_frame_header(symbols, AGENT_CONTROL_HELLO, 9u);
    assert((decode_byte(symbols, AGENT_CONTROL_SYNC_SIZE + 3u * 4u + 3u * 8u) &
            AGENT_CONTROL_CAPABILITY_AGENT_WIRE_V2) != 0);
    assert((decode_byte(symbols, AGENT_CONTROL_SYNC_SIZE + 3u * 4u + 3u * 8u) &
            AGENT_CONTROL_CAPABILITY_DIAGNOSTICS) == 0);

    count = agent_control_encode_commit_receipt_values(
        17u, AGENT_COMMIT_V2_SNAPSHOT, 0x6fb8u, 9u,
        symbols, sizeof(symbols));
    assert(count == 43u);
    assert_frame_header(symbols, AGENT_CONTROL_COMMIT_RECEIPT, 8u);
    assert(decode_byte(symbols, AGENT_CONTROL_SYNC_SIZE + 3u * 4u) == 17u);
    assert(decode_byte(symbols, AGENT_CONTROL_SYNC_SIZE + 3u * 8u) ==
        AGENT_COMMIT_V2_SNAPSHOT);

    /* Diagnostics-off leaves request parsing out of the image. */
    assert(!agent_light_take_diagnostic_request(&transport, NULL));

    /* Shared Swift/C golden event. Codec support does not enable BLE v3. */
    static const uint8_t golden[] = {
        0x01, 0x07, 0x09, 0x00, 0x09, 0x78, 0x56,
        0x34, 0x12, 0xFE, 0xFF, 0xCD, 0xAB, 0x5F,
    };
    count = agent_control_encode_agent_key_v3(
        9u, 0x12345678u, 0xFFFEu, 0xABCDu, symbols, sizeof(symbols));
    assert(count == 46u);
    assert_frame_header(symbols, AGENT_CONTROL_AGENT_KEY_V3, 9u);
    for (uint8_t index = 0; index < sizeof(golden); index++)
        assert(decode_byte(symbols, AGENT_CONTROL_SYNC_SIZE + index * 3u) == golden[index]);
    for (uint8_t index = 0; index < count; index++) assert(symbols[index] <= 7u);
    for (uint8_t key = 0; key < 10u; key++) {
        assert(agent_control_encode_agent_key_v3(key, 0u, 0u, 0u, symbols, sizeof(symbols)) == 46u);
        assert(decode_byte(symbols, AGENT_CONTROL_SYNC_SIZE + 12u) == key);
    }
    assert(agent_control_encode_agent_key_v3(10u, 0u, 0u, 0u, symbols, sizeof(symbols)) == 0u);
    assert(agent_control_encode_agent_key_v3(255u, 0u, 0u, 0u, symbols, sizeof(symbols)) == 0u);
    assert(agent_control_encode_agent_key_v3(9u, 0u, 0u, 0u, symbols, 45u) == 0u);
    assert(agent_control_encode_frame((agent_control_frame_type_t)3u, 0u, NULL, 0u, symbols, sizeof(symbols)) == 0u);
    return 0;
}
