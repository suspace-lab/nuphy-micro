/* SPDX-License-Identifier: GPL-2.0-or-later */
#include "agent_light_diagnostics.h"

#include <assert.h>
#include <stdio.h>
#include <string.h>

int main(void) {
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
