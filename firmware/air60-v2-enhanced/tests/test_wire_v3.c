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
static void checked(agent_light_transport_t *t, uint8_t header, const uint8_t *payload,
                    uint8_t count, uint32_t *now) {
    uint8_t bytes[20], crc[21] = {header};
    memcpy(bytes, payload, count); memcpy(crc+1, payload, count);
    bytes[count] = nuphybar_crc8(crc, count+1);
    send(t, header, bytes, (count+1u)*8u, now);
}
static void hello_reply_without_snapshot(void) {
    for (uint8_t capability = 1; capability <= 2; capability++) {
        agent_light_transport_t t;
        agent_light_transport_init(&t, (agent_wire_capability_t)capability);
        phase = 0; has_previous = false;
        uint32_t now = 10;
        assert(!t.hello_response_pending);
        logical(&t, 126u, &now);
        assert(!t.hello_response_pending); /* incomplete request */
        logical(&t, 112u, &now);
        assert(t.hello_response_pending);
        assert(t.committed_snapshots == 0 && t.v2_committed_snapshots == 0);
        t.hello_response_pending = false; /* runtime queues the reply */
        logical(&t, 126u, &now);
        logical(&t, 112u, &now);
        assert(t.hello_response_pending && !t.v2_supported);
        agent_light_release(&t);
        assert(!t.hello_response_pending);
    }
}

/* Old HELLO/config/snapshot/delta/control and legacy payloads are inert
 * both at cold boot and after V3 lease expiry. */
static void reject_retired_protocols(void) {
    for (uint8_t capability = 1; capability <= 2; capability++) {
        agent_light_transport_t t;
        agent_light_transport_init(&t, (agent_wire_capability_t)capability);
        phase = 0; has_previous = false;
        uint32_t now = 1;
        for (uint8_t header = 113; header <= 118; header++) {
            logical(&t, 126, &now); logical(&t, header, &now);
            logical(&t, 6, &now); logical(&t, 7, &now); logical(&t, 120, &now);
        }
        for (uint8_t value = 0; value < 112; value++) logical(&t, value, &now);
        assert(!t.v2_supported && !t.v2_state.synced && !t.state.synced);
        assert(t.commit_sequence == 0 && t.v3.state.mode == NUPHYBAR_ORDINARY);
        assert(t.v3.state.lease_deadline == 0 && !t.hello_response_pending);
        for (uint8_t key = 0; key < 10; key++) assert(!nuphybar_v3_key_actionable(&t.v3.state, key));
        logical(&t,126,&now); logical(&t,112,&now);
        assert(t.hello_response_pending && t.v3.state.mode == NUPHYBAR_ORDINARY);
        assert(t.commit_sequence == 0 && t.v3.state.lease_deadline == 0);
    }
}

static void responsive(void) {
    const uint8_t golden[20] = {0xa5,3,1,0xbf,7,0,0,0,9,4,2,0,0,0x20,5,2,20,10,0,0xdf};
    const uint32_t fast_golden[6] = {884998144u,285999128u,17469472u,555892737u,100671753u,189u};
    uint32_t fast[6];
    agent_wire_v3_fast_event(9,0x12345678u,0xFFFEu,0xABCDu,fast);
    assert(memcmp(fast, fast_golden, sizeof(fast)) == 0);
    for (uint8_t capability = 1; capability <= 2; capability++) {
        agent_light_transport_t t;
        agent_light_transport_init(&t, (agent_wire_capability_t)capability);
        phase = 0; has_previous = false;
        uint32_t now = 10;
        send(&t,119,golden,160,&now);
        uint8_t opt_in[2] = {1,63};
        uint32_t deadline = t.v3.state.lease_deadline, commits = t.commit_sequence;
        checked(&t,125,opt_in,2,&now);
        assert(t.v3.responsive && !t.v3.query_pending);
        assert(t.v3.state.lease_deadline == deadline && t.commit_sequence == commits);
        uint8_t delta[5] = {0xE0,0xB6,1,0,0x30};
        checked(&t,123,delta,5,&now);
        assert(t.v3.state.states[0] == NUPHYBAR_COMPLETE && t.v3.revision == 1);
        assert(t.v3.state.generation == 7 && t.v3.state.selected_key == 9);
        assert(t.v3.state.managed_mask == 0x205);
        deadline = t.v3.state.lease_deadline; commits = t.commit_sequence;
        checked(&t,123,delta,5,&now); /* duplicate */
        assert(t.commit_sequence == commits && t.v3.state.lease_deadline == deadline);
        control(&t,121,7,&now);
        delta[2] = 2; /* fresh revision with wrong baseline */
        commits = t.commit_sequence;
        checked(&t,123,delta,5,&now);
        assert(t.commit_sequence == commits && t.v3.revision == 1);
        uint8_t refresh[12] = {7,0,0,0,3,0,2,0,0,0x20,9,0xbf};
        checked(&t,124,refresh,12,&now);
        assert(t.v3.revision == 3 && t.v3.state.states[0] == NUPHYBAR_THINKING);
        uint8_t query[2] = {17,9};
        deadline = t.v3.state.lease_deadline; commits = t.commit_sequence;
        checked(&t,125,query,2,&now);
        assert(t.v3.query_pending && t.v3.query_nonce == 17 && t.v3.query_key == 9);
        assert(t.v3.state.lease_deadline == deadline && t.commit_sequence == commits);
        uint8_t proof[28];
        agent_wire_v3_proof(&t.v3.state,t.v3.revision,9,now,proof);
        assert(memcmp(proof,golden,20) == 0 && proof[20] == 3 && proof[22] == 1 && proof[27] == 1);
        now += 21000; agent_light_tick(&t,now);
        assert(t.v3.state.mode == NUPHYBAR_ORDINARY);
        delta[2] = 4;
        checked(&t,123,delta,5,&now);
        assert(t.v3.state.mode == NUPHYBAR_ORDINARY); /* delta cannot resurrect */
        refresh[4] = 4;
        checked(&t,124,refresh,12,&now);
        assert(t.v3.state.mode == NUPHYBAR_ACTIVE && t.v3.state.managed_mask == 0x205);
        deadline = t.v3.state.lease_deadline;
        logical(&t,126,&now); logical(&t,112,&now); /* soft HELLO preserves state */
        assert(t.v3.state.mode == NUPHYBAR_ACTIVE && t.v3.state.lease_deadline == deadline);
        assert(t.v3.state.generation == 7 && t.v3.revision == 4);
        logical(&t,126,&now); logical(&t,117,&now); /* V2 release cannot affect V3 */
        assert(t.v3.state.mode == NUPHYBAR_ACTIVE);
        control(&t,122,8,&now);
        assert(t.v3.state.mode == NUPHYBAR_ORDINARY);
    }
}
int main(void) {
    reject_retired_protocols();
    hello_reply_without_snapshot();
    responsive();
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
        assert(t.v3.state.mode == NUPHYBAR_ORDINARY && !t.v2_supported);
        agent_light_release(&t);
        assert(!t.v3.claimed);
    }
    puts("BLE v3 FULL/SAFE transport tests passed");
}
