/* SPDX-License-Identifier: GPL-2.0-or-later */
#include "agent_wire_v3.h"
#include <string.h>

void agent_wire_v3_init(agent_wire_v3_t *wire) {
    memset(wire, 0, sizeof(*wire));
    nuphybar_v3_state_init(&wire->state);
    wire->rebind_allowed = true;
}
void agent_wire_v3_begin(agent_wire_v3_t *wire, uint8_t header, uint32_t now) {
    wire->pending = true;
    wire->claimed = true;
    wire->header = header;
    wire->count = 0;
    memset(wire->packet, 0, sizeof(wire->packet));
    wire->deadline = now + 1000u;
}
static uint32_t v3_u32(const uint8_t *p) {
    return (uint32_t)p[0] | (uint32_t)p[1] << 8 | (uint32_t)p[2] << 16 | (uint32_t)p[3] << 24;
}
static uint16_t v3_u16(const uint8_t *p) { return (uint16_t)p[0] | (uint16_t)p[1] << 8; }
static void v3_digest(agent_wire_v3_t *wire) {
    uint16_t crc = 0xFFFFu;
    for (uint8_t i = 0; i < 20u; i++) {
        crc ^= (uint16_t)wire->packet[i] << 8;
        for (uint8_t bit = 0; bit < 8u; bit++)
            crc = crc & 0x8000u ? (uint16_t)((crc << 1) ^ 0x1021u) : (uint16_t)(crc << 1);
    }
    wire->digest = crc;
    memcpy(wire->canonical, wire->packet, 20);
}
static uint8_t v3_aggregate(uint32_t packed, uint16_t mask) {
    uint8_t seen = 0;
    for (uint8_t k = 0; k < 10; k++)
        if (mask & (1u << k)) seen |= 1u << ((packed >> (3u * k)) & 7u);
    const uint8_t priority[] = {5, 4, 2, 3, 1, 0};
    for (uint8_t i = 0; i < 6; i++) if (seen & (1u << priority[i])) return priority[i];
    return 0;
}
int8_t agent_wire_v3_feed(agent_wire_v3_t *wire, uint8_t logical, uint32_t now) {
    if (!wire->pending) return -1;
    if ((int32_t)(now - wire->deadline) >= 0) { wire->pending = false; return -1; }
    if (logical == 127u) return 0;
    wire->deadline = now + 1000u;
    uint8_t size = wire->header == 119u ? 20u : wire->header == 123u ? 6u :
        wire->header == 124u ? 13u : wire->header == 125u ? 3u : 5u;
    uint8_t fragments = (size * 8u + 5u) / 6u;
    uint8_t last_bits = size * 8u - (fragments - 1u) * 6u;
    if (wire->count < fragments) {
        if (logical > 63u || (wire->count == fragments - 1u && logical >= (1u << last_bits))) {
            wire->pending = false; return -1;
        }
        for (uint8_t bit = 0; bit < 6; bit++) {
            uint16_t target = wire->count * 6u + bit;
            if (target < size * 8u) wire->packet[target / 8u] |= ((logical >> bit) & 1u) << (target % 8u);
        }
        wire->count++;
        return 0;
    }
    wire->pending = false;
    if (logical != 120u) return -1;
    if (wire->header >= 123u) {
        uint8_t checked[14] = {wire->header};
        memcpy(checked + 1, wire->packet, size - 1u);
        if (wire->packet[size - 1u] != nuphybar_crc8(checked, size)) return -1;
        if (wire->header == 125u) {
            if (wire->packet[1] >= 10u && wire->packet[1] != 63u) return -1;
            wire->responsive = true;
            wire->query_nonce = wire->packet[0];
            wire->query_key = wire->packet[1];
            wire->query_pending = wire->query_key < 10u;
            return 2; /* read-only query / responsive opt-in */
        }
        nuphybar_v3_tick(&wire->state, now);
        if (!wire->state.has_generation || wire->canonical[2] != 1u) return -1;
        uint8_t data[13]; memcpy(data, wire->packet, size);
        uint16_t revision = v3_u16(data + (wire->header == 123u ? 2u : 4u));
        uint16_t distance = revision - wire->revision;
        if (!distance || distance >= 0x8000u) return -1;
        memcpy(wire->packet, wire->canonical, 20);
        if (wire->header == 123u) {
            uint8_t key = data[4] & 15u, state = data[4] >> 4;
            if (wire->state.mode != NUPHYBAR_ACTIVE || v3_u16(data) != wire->digest ||
                key >= 10u || state > NUPHYBAR_ERROR) return -1;
            uint32_t packed = v3_u32(wire->packet + 10);
            packed = (packed & ~((uint32_t)7u << (key * 3u))) | ((uint32_t)state << (key * 3u));
            for (uint8_t i = 0; i < 4u; i++) wire->packet[10u+i] = packed >> (8u*i);
            if (wire->packet[8] == key && state == NUPHYBAR_UNASSIGNED) wire->packet[8] = 255u;
        } else {
            if (v3_u32(data) != wire->state.generation || v3_u32(data) != v3_u32(wire->canonical + 4) ||
                ((data[11] ^ wire->packet[3]) & NUPHYBAR_FEATURE_TASK_SWITCHING)) return -1;
            memcpy(wire->packet + 10, data + 6, 4);
            wire->packet[8] = data[10]; wire->packet[3] = data[11];
        }
        wire->packet[9] = v3_aggregate(v3_u32(wire->packet + 10), v3_u16(wire->packet + 14));
        wire->packet[19] = nuphybar_crc8(wire->packet, 19);
        nuphybar_v3_state_t candidate = wire->state;
        candidate.has_generation = false;
        uint8_t ack[20];
        if (nuphybar_v3_receive(&candidate, wire->packet, now, ack) != NUPHYBAR_PACKET_ACCEPTED) return -1;
        wire->state = candidate;
        wire->revision = revision;
        wire->responsive = true;
        v3_digest(wire);
        return 1;
    }
    if (wire->header != 119u) {
        uint8_t control[5] = {wire->header, wire->packet[0], wire->packet[1], wire->packet[2], wire->packet[3]};
        if (wire->packet[4] != nuphybar_crc8(control, 5u)) return -1;
        memset(wire->packet, 0, 20);
        wire->packet[0] = 0xA5u; wire->packet[1] = 3u;
        wire->packet[2] = wire->header == 121u ? 2u : 3u;
        memcpy(&wire->packet[4], &control[1], 4u);
        wire->packet[8] = 0xFFu; wire->packet[16] = 20u; wire->packet[17] = 10u;
        wire->packet[19] = nuphybar_crc8(wire->packet, 19u);
    } else if (wire->packet[2] != 1u || wire->packet[16] != 20u) return -1;
    uint8_t ack[20];
    nuphybar_v3_state_t next = wire->state;
    if (wire->header == 119u && wire->rebind_allowed) next.has_generation = false;
    if (nuphybar_v3_receive(&next, wire->packet, now, ack) != NUPHYBAR_PACKET_ACCEPTED) return -1;
    wire->state = next;
    if (wire->packet[2] == 3u) { memset(wire->canonical, 0, 20); wire->revision = 0; }
    if (wire->packet[2] == 1u) { wire->rebind_allowed = false; wire->revision = 0; v3_digest(wire); }
    return 1;
}
uint8_t agent_wire_v3_chord(uint8_t rank) {
    for (uint16_t mask = 1; mask < 256u; mask++) {
        uint8_t count = 0;
        for (uint8_t bit = 0; bit < 8; bit++) count += (mask >> bit) & 1u;
        if (count < 2u || count > 6u) continue;
        if (!rank--) return (uint8_t)mask;
    }
    return 0;
}
void agent_wire_v3_event(uint8_t key, uint32_t generation, uint16_t sequence,
                         uint16_t boot, uint8_t masks[13]) {
    uint8_t bytes[10] = {key, generation, generation >> 8, generation >> 16, generation >> 24,
                         sequence, sequence >> 8, boot, boot >> 8, 0};
    bytes[9] = nuphybar_crc8(bytes, 9);
    masks[0] = agent_wire_v3_chord(128u);
    for (uint8_t i = 0; i < 12; i++) {
        uint8_t value = 0;
        for (uint8_t bit = 0; bit < 7; bit++) {
            uint8_t target = i * 7u + bit;
            if (target < 80u) value |= ((bytes[target / 8u] >> (target % 8u)) & 1u) << bit;
        }
        masks[i + 1u] = agent_wire_v3_chord(value);
    }
}

static uint32_t v3_choose(uint8_t n, uint8_t k) {
    if (n < k) return 0;
    uint32_t value = 1;
    for (uint8_t i = 1; i <= k; i++) value = value * (n-i+1u) / i;
    return value;
}
void agent_wire_v3_fast_event(uint8_t key, uint32_t generation, uint16_t sequence,
    uint16_t boot, uint32_t masks[6]) {
    uint8_t bytes[10] = {key, generation, generation >> 8, generation >> 16, generation >> 24,
        sequence, sequence >> 8, boot, boot >> 8, 0};
    bytes[9] = nuphybar_crc8(bytes, 9);
    masks[0] = (uint32_t)211u << 22;
    for (uint8_t chunk = 0; chunk < 5; chunk++) {
        uint32_t rank = 0, mask = 0;
        for (uint8_t bit = 0; bit < 19; bit++) {
            uint8_t target = chunk * 19u + bit;
            if (target < 80u) rank |= (uint32_t)((bytes[target/8] >> (target%8)) & 1u) << bit;
        }
        int8_t n = 29;
        for (uint8_t k = 6; k > 0; k--) {
            while (v3_choose((uint8_t)n, k) > rank) n--;
            mask |= (uint32_t)1u << n;
            rank -= v3_choose((uint8_t)n, k);
            n--;
        }
        masks[chunk+1] = mask;
    }
}

void agent_wire_v3_proof(const nuphybar_v3_state_t *state, uint16_t revision,
    uint8_t key, uint32_t now, uint8_t payload[28]) {
    memset(payload, 0, 28);
    payload[0] = 0xA5; payload[1] = 3; payload[2] = 1;
    payload[3] = state->features | 1u | (state->brightness_level << 4);
    for (uint8_t i = 0; i < 4; i++) payload[4+i] = state->generation >> (i*8u);
    payload[8] = state->selected_key; payload[9] = state->aggregate_state;
    uint32_t packed = 0;
    for (uint8_t i = 0; i < 10; i++) packed |= (uint32_t)state->states[i] << (i*3u);
    for (uint8_t i = 0; i < 4; i++) payload[10+i] = packed >> (i*8u);
    payload[14] = state->managed_mask; payload[15] = state->managed_mask >> 8;
    payload[16] = 20; payload[17] = 10; payload[19] = nuphybar_crc8(payload, 19);
    payload[20] = revision; payload[21] = revision >> 8;
    payload[22] = state->mode == NUPHYBAR_ACTIVE;
    payload[23] = key;
    nuphybar_rgb_t color = {0, 0, 0};
    bool owned = nuphybar_v3_key_managed(state, key) && (state->features & NUPHYBAR_FEATURE_SLOT_LIGHTS);
    if (owned) (void)nuphybar_v3_key_color(state, key, now, &color);
    payload[24] = color.red; payload[25] = color.green; payload[26] = color.blue;
    payload[27] = owned;
}
