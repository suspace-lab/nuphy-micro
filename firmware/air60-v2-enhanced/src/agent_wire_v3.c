/* SPDX-License-Identifier: GPL-2.0-or-later */
#include "agent_wire_v3.h"
#include <string.h>

void agent_wire_v3_init(agent_wire_v3_t *wire) {
    memset(wire, 0, sizeof(*wire));
    nuphybar_v3_state_init(&wire->state);
}
void agent_wire_v3_begin(agent_wire_v3_t *wire, uint8_t header, uint32_t now) {
    wire->pending = true;
    wire->claimed = true;
    wire->header = header;
    wire->count = 0;
    memset(wire->packet, 0, sizeof(wire->packet));
    wire->deadline = now + 1000u;
}
int8_t agent_wire_v3_feed(agent_wire_v3_t *wire, uint8_t logical, uint32_t now) {
    if (!wire->pending) return -1;
    if ((int32_t)(now - wire->deadline) >= 0) { wire->pending = false; return -1; }
    if (logical == 127u) return 0;
    wire->deadline = now + 1000u;
    uint8_t fragments = wire->header == 119u ? 27u : 7u;
    if (wire->count < fragments) {
        if (logical > 63u || (wire->count == fragments - 1u && logical > 15u)) {
            wire->pending = false; return -1;
        }
        for (uint8_t bit = 0; bit < 6; bit++) {
            uint16_t target = wire->count * 6u + bit;
            if (target < 160u) wire->packet[target / 8u] |= ((logical >> bit) & 1u) << (target % 8u);
        }
        wire->count++;
        return 0;
    }
    wire->pending = false;
    if (logical != 120u) return -1;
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
    if (nuphybar_v3_receive(&wire->state, wire->packet, now, ack) != NUPHYBAR_PACKET_ACCEPTED) return -1;
    if (wire->packet[2] == 1u) {
        uint16_t crc = 0xFFFFu;
        for (uint8_t i = 0; i < 20u; i++) {
            crc ^= (uint16_t)wire->packet[i] << 8;
            for (uint8_t bit = 0; bit < 8u; bit++)
                crc = crc & 0x8000u ? (uint16_t)((crc << 1) ^ 0x1021u) : (uint16_t)(crc << 1);
        }
        wire->digest = crc;
    }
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
