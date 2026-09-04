/* SPDX-License-Identifier: GPL-2.0-or-later */
#include "agent_light_transport.h"
#include <assert.h>
#include <stdio.h>
#include <string.h>

static uint8_t phase, previous;
static bool has_previous;
static void raw(agent_light_transport_t *t, uint8_t value, uint32_t *now) {
    *now += 60u;
    agent_light_tick(t, *now);
    agent_light_feed_raw_byte(t, value, *now);
}
static void logical(agent_light_transport_t *t, uint8_t value, uint32_t *now) {
    if (t->capability == AGENT_WIRE_SAFE_5BIT) {
        uint8_t chunks[5] = {7, 7, value >> 4, (value >> 1) & 7, value & 1};
        for (uint8_t i = 0; i < 5; i++) {
            phase ^= 1;
            uint8_t symbol = chunks[i] | (phase << 3);
            raw(t, (symbol & 1u) | ((symbol & 14u) << 1) | 2u, now);
        }
    } else {
        if (has_previous && previous == value) raw(t, 0xFFu, now);
        raw(t, (value & 1u) | ((value & 126u) << 1) | 2u, now);
        previous = value; has_previous = true;
    }
}
static void send(agent_light_transport_t *t, uint8_t header, const uint8_t *bytes,
                 uint16_t bits, uint32_t *now) {
    logical(t, 126u, now); logical(t, header, now);
    for (uint16_t start = 0; start < bits; start += 6) {
        uint8_t value = 0;
        for (uint8_t bit = 0; bit < 6 && start + bit < bits; bit++)
            value |= ((bytes[(start + bit) / 8] >> ((start + bit) % 8)) & 1u) << bit;
        logical(t, value, now);
    }
    logical(t, 120u, now);
}
static void control(agent_light_transport_t *t, uint8_t header, uint32_t generation, uint32_t *now) {
    uint8_t crc_bytes[5] = {header, generation, generation >> 8, generation >> 16, generation >> 24};
    uint8_t bytes[5];
    memcpy(bytes, &crc_bytes[1], 4);
    bytes[4] = nuphybar_crc8(crc_bytes, 5);
    send(t, header, bytes, 40, now);
}
int main(void) {
    static const uint8_t golden[20] = {0xa5, 0x3, 0x1, 0xbf, 0x7, 0x0, 0x0, 0x0, 0x9, 0x4, 0x2, 0x0, 0x0, 0x20, 0x5, 0x2, 0x14, 0xa, 0x0, 0xdf};
    static const uint8_t event_masks[13] = {0x8a, 0xe, 0x78, 0x61, 0x29, 0x2a, 0x4a, 0x89, 0x89, 0x55, 0x5f, 0x6a, 0xa};
    uint8_t masks[13];
    agent_wire_v3_event(9, 0x12345678u, 0xFFFEu, 0xABCDu, masks);
    assert(memcmp(masks, event_masks, 13) == 0);
    for (uint8_t capability = 1; capability <= 2; capability++) {
        agent_light_transport_t t;
        agent_light_transport_init(&t, (agent_wire_capability_t)capability);
        phase = 0; has_previous = false;
        uint32_t now = 0xFFFFF000u;
        logical(&t, 126, &now); logical(&t, 113, &now);
        send(&t, 119, golden, 160, &now);
        assert(t.v3.state.mode == NUPHYBAR_ACTIVE);
        assert(t.v3.state.managed_mask == 0x205);
        assert(t.v3.state.selected_key == 9);
        assert(t.v3.digest == 46816u);
        assert(t.last_commit_kind == AGENT_COMMIT_V3_STATE);
        assert(nuphybar_v3_key_actionable(&t.v3.state, 9));
        assert(!nuphybar_v3_key_actionable(&t.v3.state, 2));
        assert(!nuphybar_v3_key_managed(&t.v3.state, 1));
        logical(&t, 126, &now); logical(&t, 117, &now);
        assert(t.v3.state.mode == NUPHYBAR_ACTIVE); /* stale v2 RELEASE is not an owner */
        uint32_t deadline = t.v3.state.lease_deadline;
        send(&t, 119, golden, 160, &now);
        assert(t.v3.state.lease_deadline == deadline); /* duplicates do not renew */
        control(&t, 121, 7, &now);
        assert(t.v3.state.lease_deadline != deadline);
        uint32_t sequence = t.commit_sequence;
        uint8_t corrupt[20]; memcpy(corrupt, golden, 20); corrupt[10] ^= 1;
        deadline = t.v3.state.lease_deadline;
        send(&t, 119, corrupt, 160, &now);
        assert(t.commit_sequence == sequence);
        assert(t.v3.state.lease_deadline == deadline);
        control(&t, 121, 7, &now);
        logical(&t, 126, &now); logical(&t, 119, &now); logical(&t, 0, &now);
        agent_light_tick(&t, now + 1001u);
        assert(!t.v3.pending);
        assert(t.v3.state.mode == NUPHYBAR_ACTIVE);
        now += 21000u; agent_light_tick(&t, now);
        assert(t.v3.state.mode == NUPHYBAR_ORDINARY);
        control(&t, 121, 7, &now);
        assert(t.v3.state.mode == NUPHYBAR_ORDINARY);
        uint8_t next[20]; memcpy(next, golden, 20); next[4] = 8;
        next[19] = nuphybar_crc8(next, 19);
        send(&t, 119, next, 160, &now);
        assert(t.v3.state.mode == NUPHYBAR_ACTIVE);
        control(&t, 122, 9, &now);
        assert(t.v3.state.mode == NUPHYBAR_ORDINARY);
        logical(&t, 126, &now); logical(&t, 113, &now);
        assert(!t.v3.claimed && !t.v3.state.has_generation && t.v2_supported);
        agent_light_release(&t);
        assert(!t.v3.claimed);
    }
    puts("BLE v3 FULL/SAFE transport tests passed");
}
