/* SPDX-License-Identifier: GPL-2.0-or-later */
#include "agent_light_diagnostics.h"

#include <assert.h>
#include <stdio.h>
#include <string.h>

static uint8_t full_raw(uint8_t logical) {
    return (logical & 1u) | ((logical & 0x7eu) << 1);
}

static void full_logical(agent_light_transport_t *transport, uint8_t logical, uint32_t *now) {
    *now += 25u;
    agent_light_feed_raw_byte(transport, full_raw(logical), *now);
}

static uint8_t v2_crc4(uint8_t frame_kind, uint32_t payload, uint8_t bit_count) {
    uint8_t crc = (uint8_t)(0x0Au ^ frame_kind);
    for (uint8_t shift = 0; shift < bit_count; shift += 4u)
        crc ^= (uint8_t)((payload >> shift) & 0x0Fu);
    return crc & 0x0Fu;
}

static uint8_t diagnostic_encoded_byte(const uint8_t *symbols, uint8_t byte_index) {
    uint8_t offset = (uint8_t)(AGENT_DIAGNOSTIC_SYNC_SIZE + byte_index * 3u);
    return (uint8_t)((symbols[offset] << 6) |
        (symbols[offset + 1u] << 3) | symbols[offset + 2u]);
}

static void assert_v2_receipt_survives_interleaved_traffic(void) {
    agent_light_transport_t transport;
    agent_light_transport_init(&transport, AGENT_WIRE_FULL_8BIT);
    transport.v2_supported = true;
    transport.v2_state.active_key_count = 6;
    transport.v2_state.features = AGENT_LIGHT_FEATURE_SLOT_LIGHTS |
        AGENT_LIGHT_FEATURE_TASK_SWITCHING;
    transport.v2_state.brightness_level = 12;
    transport.v2_state.selected_slot = 1;
    transport.v2_state.slots[0] = NUPHYBAR_IDLE;
    transport.v2_state.slots[1] = NUPHYBAR_COMPLETE;
    uint16_t configuration_digest = agent_light_v2_configuration_digest(
        &transport.v2_state);
    uint8_t symbols[AGENT_DIAGNOSTIC_MAX_SYMBOLS];
    assert(agent_diagnostic_encode_commit_receipt_values(
        41u, AGENT_COMMIT_V2_CONFIGURATION, configuration_digest, 0xffu,
        7u, symbols, sizeof(symbols)) == 43u);
    assert(diagnostic_encoded_byte(symbols, 4u) == 41u);
    assert(diagnostic_encoded_byte(symbols, 8u) ==
        AGENT_COMMIT_V2_CONFIGURATION);
    assert(diagnostic_encoded_byte(symbols, 9u) ==
        (uint8_t)configuration_digest);
    assert(diagnostic_encoded_byte(symbols, 10u) ==
        (uint8_t)(configuration_digest >> 8));

    /* Heartbeats and the legacy active-ACK/battery usage are intentionally
     * interleaved here. They mutate live transport counters, but must not
     * change the already captured configuration proof bytes. */
    transport.accepted_packets += 3u;
    transport.v2_state.last_update_ms = 900u;
    transport.commit_sequence = 42u;
    transport.last_commit_kind = AGENT_COMMIT_V2_SNAPSHOT;
    transport.v2_state.slots[1] = NUPHYBAR_THINKING;
    assert(diagnostic_encoded_byte(symbols, 4u) == 41u);
    assert(diagnostic_encoded_byte(symbols, 8u) ==
        AGENT_COMMIT_V2_CONFIGURATION);
    assert(diagnostic_encoded_byte(symbols, 9u) ==
        (uint8_t)configuration_digest);
    assert(diagnostic_encoded_byte(symbols, 10u) ==
        (uint8_t)(configuration_digest >> 8));

    uint16_t snapshot_digest = agent_light_v2_state_digest(&transport.v2_state);
    assert(agent_diagnostic_encode_commit_receipt_values(
        42u, AGENT_COMMIT_V2_SNAPSHOT, snapshot_digest, 0xffu,
        7u, symbols, sizeof(symbols)) == 43u);
    assert(diagnostic_encoded_byte(symbols, 4u) == 42u);
    assert(diagnostic_encoded_byte(symbols, 8u) ==
        AGENT_COMMIT_V2_SNAPSHOT);
    assert(diagnostic_encoded_byte(symbols, 9u) ==
        (uint8_t)snapshot_digest);
    assert(diagnostic_encoded_byte(symbols, 10u) ==
        (uint8_t)(snapshot_digest >> 8));
}

static void v2_frame(
    agent_light_transport_t *transport,
    uint8_t kind,
    uint32_t payload,
    uint8_t fragments,
    uint8_t bit_count,
    uint32_t *now) {
    full_logical(transport, AGENT_WIRE_V2_VERSION_MARKER, now);
    full_logical(transport, kind, now);
    for (uint8_t fragment = 0; fragment < fragments; fragment++)
        full_logical(transport,
            (uint8_t)((payload >> (fragment * 7u)) & 0x7Fu), now);
    full_logical(transport,
        (uint8_t)(AGENT_WIRE_V2_COMMIT_BASE |
            v2_crc4((uint8_t)(kind - AGENT_WIRE_V2_RESERVED_FIRST), payload, bit_count)),
        now);
}

static void assert_v2_diagnostic_views(void) {
    agent_light_transport_t transport;
    agent_light_transport_init(&transport, AGENT_WIRE_FULL_8BIT);
    uint32_t now = 100;

    full_logical(&transport, AGENT_WIRE_V2_VERSION_MARKER, &now);
    full_logical(&transport, AGENT_WIRE_V2_TYPE_HELLO, &now);
    const uint32_t configuration = 3u | (7u << 3u) | (12u << 6u);
    v2_frame(&transport, AGENT_WIRE_V2_TYPE_CONFIGURATION,
        configuration, 2u, 10u, &now);
    const uint8_t states[NUPHYBAR_SLOT_COUNT] = {
        NUPHYBAR_IDLE, NUPHYBAR_COMPLETE, NUPHYBAR_THINKING,
        NUPHYBAR_UNASSIGNED, NUPHYBAR_UNASSIGNED, NUPHYBAR_UNASSIGNED,
    };
    uint32_t snapshot = 1u << 18u;
    for (uint8_t slot = 0; slot < NUPHYBAR_SLOT_COUNT; slot++)
        snapshot |= (uint32_t)states[slot] << (slot * 3u);
    v2_frame(&transport, AGENT_WIRE_V2_TYPE_SNAPSHOT,
        snapshot, 3u, 21u, &now);

    assert(transport.v2_supported);
    assert(agent_light_v2_authoritative(&transport));
    assert(transport.v2_hello_count == 1u);
    assert(transport.v2_committed_configurations == 1u);
    assert(transport.v2_committed_snapshots == 1u);

    uint8_t proof[AGENT_DIAGNOSTIC_STATE_PROOF_V2_SIZE] = {0};
    agent_diagnostic_state_proof_payload(&transport, now, proof);
    uint16_t digest = agent_light_v2_state_digest(&transport.v2_state);
    assert(proof[28] == (uint8_t)digest);
    assert(proof[29] == (uint8_t)(digest >> 8));
    assert((proof[30] & 0x03u) == 0x03u);
    assert(((proof[30] >> 2u) & 0x07u) == 1u);
    assert((proof[31] & 0x07u) == 3u);
    assert(((proof[31] >> 3u) & 0x0Fu) == 12u);

    uint8_t symbols[AGENT_DIAGNOSTIC_MAX_SYMBOLS];
    assert(agent_diagnostic_encode_hello(
        &transport, 0u, symbols, sizeof(symbols)) == 46u);
    assert(diagnostic_encoded_byte(symbols, 12u) ==
        (AGENT_DIAGNOSTIC_CAPABILITY_AGENT_WIRE_V2 |
         AGENT_DIAGNOSTIC_CAPABILITY_CAPTURE | 0x04u));
    assert(agent_diagnostic_encode_state_proof(
        &transport, now, 9u, symbols, sizeof(symbols)) == 115u);
    assert(agent_diagnostic_encode_render_proof(
        &transport, 1u, now, 9u, symbols, sizeof(symbols)) == 88u);
    assert(transport.has_render_mirror[1]);
    assert(transport.render_mirror[1].owner == AGENT_RENDER_OWNER_AGENT);
    assert(transport.render_mirror[1].event_active);
    assert(transport.render_mirror[1].selected);

    agent_diagnostic_counter_snapshot_t counters;
    agent_diagnostic_capture_counters(&transport, &counters);
    assert(counters.pages[4][0] == 1u);
    assert(counters.pages[4][1] == 1u);
    assert(counters.pages[4][2] == 0u);
    assert(counters.pages[4][3] == 1u);
    assert(counters.pages[4][4] == 0u);
    assert(counters.pages[4][5] == 0u);
    assert(counters.pages[4][6] == transport.v2_state.last_update_ms);
    assert(agent_diagnostic_encode_counter_snapshot(
        &counters, 4u, 9u, symbols, sizeof(symbols)) == 106u);
}

static uint8_t safe_raw(uint8_t symbol) {
    return (symbol & 1u) | ((symbol & 0x0eu) << 1);
}

static void assert_all_reject_reasons_are_observable(void) {
    agent_light_transport_t transports[AGENT_REJECT_REASON_COUNT];
    uint32_t now = 100;
    for (uint8_t index = 0; index < AGENT_REJECT_REASON_COUNT; index++)
        agent_light_transport_init(&transports[index], AGENT_WIRE_FULL_8BIT);

    full_logical(&transports[AGENT_REJECT_UNKNOWN_LOGICAL], 88, &now);

    full_logical(&transports[AGENT_REJECT_METADATA_RANGE], 85, &now);
    full_logical(&transports[AGENT_REJECT_METADATA_RANGE], 0x19, &now);
    full_logical(&transports[AGENT_REJECT_METADATA_RANGE], 86, &now);
    full_logical(&transports[AGENT_REJECT_METADATA_RANGE], 10, &now);

    full_logical(&transports[AGENT_REJECT_METADATA_ORDER], 85, &now);
    full_logical(&transports[AGENT_REJECT_METADATA_ORDER], 0x10, &now);
    full_logical(&transports[AGENT_REJECT_METADATA_ORDER], 80, &now);

    full_logical(&transports[AGENT_REJECT_SNAPSHOT_ORDER], 96, &now);
    full_logical(&transports[AGENT_REJECT_SNAPSHOT_ORDER], 32, &now);

    full_logical(&transports[AGENT_REJECT_SNAPSHOT_CRC], 96, &now);
    full_logical(&transports[AGENT_REJECT_SNAPSHOT_CRC], 0, &now);
    full_logical(&transports[AGENT_REJECT_SNAPSHOT_CRC], 32, &now);
    full_logical(&transports[AGENT_REJECT_SNAPSHOT_CRC], 64, &now);
    full_logical(&transports[AGENT_REJECT_SNAPSHOT_CRC], 96, &now);

    full_logical(&transports[AGENT_REJECT_SNAPSHOT_TIMEOUT], 96, &now);
    agent_light_tick(&transports[AGENT_REJECT_SNAPSHOT_TIMEOUT], now + 250u);

    transports[AGENT_REJECT_SAFE_PHASE_SYNC].capability = AGENT_WIRE_SAFE_5BIT;
    agent_light_feed_raw_byte(
        &transports[AGENT_REJECT_SAFE_PHASE_SYNC], safe_raw(7), ++now);
    agent_light_feed_raw_byte(
        &transports[AGENT_REJECT_SAFE_PHASE_SYNC], safe_raw(6), ++now);

    full_logical(&transports[AGENT_REJECT_DUPLICATE], 80, &now);
    now += 25u;
    agent_light_feed_raw_byte(
        &transports[AGENT_REJECT_DUPLICATE], full_raw(80) | 2u, now);

    full_logical(&transports[AGENT_REJECT_EXPIRED_STATE], 1, &now);

    full_logical(&transports[AGENT_REJECT_DIAGNOSTIC_REQUEST], 87, &now);
    full_logical(&transports[AGENT_REJECT_DIAGNOSTIC_REQUEST], 0x10, &now);
    full_logical(&transports[AGENT_REJECT_DIAGNOSTIC_REQUEST], 1, &now);

    for (uint8_t reason = 0; reason < AGENT_REJECT_REASON_COUNT; reason++)
        assert(transports[reason].rejected_packets_by_reason[reason] == 1u);
}

int main(void) {
    assert_all_reject_reasons_are_observable();
    assert_v2_diagnostic_views();
    assert_v2_receipt_survives_interleaved_traffic();
    uint32_t boot_record;
    assert(agent_diagnostic_next_boot_id(0xffffffffu, 41u, &boot_record) == 42u);
    assert(boot_record == 0x4E00002Au);
    assert(agent_diagnostic_next_boot_id(boot_record, 99u, &boot_record) == 43u);
    assert(boot_record == 0x4E00002Bu);
    boot_record = agent_diagnostic_update_boot_summary(
        boot_record, 43u, AGENT_DIAGNOSTIC_BLE_RAW_SEEN |
            AGENT_DIAGNOSTIC_BLE_SAFE_CAPABILITY);
    assert(boot_record == 0x4E21002Bu);
    assert(agent_diagnostic_boot_summary(boot_record) == 0x21u);
    assert(agent_diagnostic_next_boot_id(boot_record, 99u, &boot_record) == 44u);
    assert(boot_record == 0x4E21002Cu);
    assert(agent_diagnostic_next_boot_id(0x4E42FFFFu, 99u, &boot_record) == 1u);
    assert(boot_record == 0x4E000001u);
    agent_light_state_t state;
    memset(&state, 0, sizeof(state));
    const agent_state_t states[AGENT_LIGHT_KEY_COUNT] = {
        AGENT_OFF, AGENT_WORKING, AGENT_WAITING, AGENT_ATTENTION, AGENT_OFF,
        AGENT_ATTENTION, AGENT_WAITING, AGENT_WORKING, AGENT_OFF, AGENT_WORKING,
    };
    memcpy(state.keys, states, sizeof(states));
    state.active_key_count = 6;
    state.features = AGENT_LIGHT_FEATURE_SLOT_LIGHTS |
        AGENT_LIGHT_FEATURE_STATUS_BAR | AGENT_LIGHT_FEATURE_TASK_SWITCHING;
    state.selected_key = 4;
    state.events[0].active = true;
    state.events[0].type = AGENT_EVENT_COMPLETE;
    state.events[2].active = true;
    state.events[2].type = AGENT_EVENT_CANCELLED;
    state.events[5].active = true;
    state.events[5].type = AGENT_EVENT_NOTIFICATION;
    state.synced = true;

    agent_light_transport_t transport;
    memset(&transport, 0, sizeof(transport));
    transport.state = state;
    transport.capability = AGENT_WIRE_SAFE_5BIT;
    transport.firmware_boot_id = 12;
    transport.commit_sequence = 81;
    transport.last_commit_kind = AGENT_COMMIT_SNAPSHOT;

    const uint8_t expected[AGENT_DIAGNOSTIC_STATE_SIZE] = {
        1, 0xE4, 0x6C, 0x04, 6, 0x07, 4,
        0x25, 0, 0x20, 0x0C, 0, 1, 2,
    };
    uint8_t canonical[AGENT_DIAGNOSTIC_STATE_SIZE];
    agent_diagnostic_canonical_state(&state, AGENT_WIRE_SAFE_5BIT, canonical);
    assert(memcmp(canonical, expected, sizeof(expected)) == 0);
    assert(agent_diagnostic_state_digest(&state, AGENT_WIRE_SAFE_5BIT) == 0x6FB8u);

    uint8_t symbols[AGENT_DIAGNOSTIC_MAX_SYMBOLS];
    const uint8_t payload[] = {0, 7, 0xA5, 0xFF};
    uint8_t count = agent_diagnostic_encode_frame(
        AGENT_DIAGNOSTIC_RENDER_PROOF, 73, payload, sizeof(payload),
        symbols, sizeof(symbols));
    assert(count == 31);
    assert(symbols[0] == 7 && symbols[1] == 0 && symbols[2] == 7 && symbols[3] == 0);
    assert(agent_diagnostic_encode_frame(
        AGENT_DIAGNOSTIC_HELLO, 0, payload, 33, symbols, sizeof(symbols)) == 0);

    count = agent_diagnostic_encode_hello(&transport, 0, symbols, sizeof(symbols));
    /* HELLO carries the optional v2 capability byte after the legacy
     * eight-byte payload. Older hosts still accept the original frame. */
    assert(count == 46);
    count = agent_diagnostic_encode_commit_receipt(&transport, 9, symbols, sizeof(symbols));
    assert(count == 43);
    count = agent_diagnostic_encode_state_proof(&transport, 100, 9, symbols, sizeof(symbols));
    assert(count == 103);
    count = agent_diagnostic_encode_counters(&transport, 0, 9, symbols, sizeof(symbols));
    assert(count == 106);
    agent_diagnostic_counter_snapshot_t counter_snapshot;
    transport.accepted_packets = 41;
    agent_diagnostic_capture_counters(&transport, &counter_snapshot);
    transport.accepted_packets = 99;
    assert(counter_snapshot.pages[0][1] == 41);
    assert(agent_diagnostic_encode_counter_snapshot(
        &counter_snapshot, 0, 9, symbols, sizeof(symbols)) == 106);
    assert(agent_diagnostic_encode_counters(&transport, 3, 9, symbols, sizeof(symbols)) == 106);
    assert(agent_diagnostic_encode_counters(&transport, 4, 9, symbols, sizeof(symbols)) == 106);
    count = agent_diagnostic_encode_render_proof(
        &transport, 4, 100, 9, symbols, sizeof(symbols));
    assert(count == 88);
    assert(transport.render_mirror[4].owner == AGENT_RENDER_OWNER_AGENT);
    assert(transport.render_mirror[4].layer == AGENT_RENDER_LAYER_SELECTED_OVERLAY);
    assert(transport.render_mirror[4].rgb_before_scale.red == NUPHYBAR_IDLE_CHANNEL);
    assert(transport.render_mirror[4].rgb_before_scale.green == NUPHYBAR_IDLE_CHANNEL);
    assert(transport.render_mirror[4].rgb_before_scale.blue == NUPHYBAR_IDLE_CHANNEL);
    assert(transport.render_mirror[4].render_sequence == 1u);

    agent_render_proof_t same_render;
    assert(agent_light_render_proof(&transport, 4, 100, &same_render));
    assert(same_render.render_sequence == 1u);
    transport.state.selected_key = 3;
    agent_render_proof_t changed_render;
    assert(agent_light_render_proof(&transport, 4, 100, &changed_render));
    assert(changed_render.layer == AGENT_RENDER_LAYER_BASE);
    assert(changed_render.render_sequence == 2u);
    agent_light_record_pwm_flush(&transport, 1234u);
    agent_render_proof_t flushed_render;
    assert(agent_light_render_proof(&transport, 4, 100, &flushed_render));
    assert(flushed_render.render_sequence == 2u);
    assert(flushed_render.last_pwm_flush_tick == 1234u);

    puts("enhanced diagnostic codec tests passed");
    return 0;
}
