/* SPDX-License-Identifier: GPL-2.0-or-later */
#pragma once
#include "nuphybar_protocol_v3.h"

typedef struct {
    nuphybar_v3_state_t state;
    bool pending;
    bool claimed;
    bool rebind_allowed;
    uint8_t count;
    uint8_t header;
    uint8_t packet[20];
    uint8_t canonical[20];
    uint16_t revision;
    bool responsive;
    bool query_pending;
    uint8_t query_nonce;
    uint8_t query_key;
    uint32_t deadline;
    uint16_t digest;
} agent_wire_v3_t;

void agent_wire_v3_init(agent_wire_v3_t *wire);
void agent_wire_v3_begin(agent_wire_v3_t *wire, uint8_t header, uint32_t now);
/* 0=incomplete, 1=accepted, -1=rejected. No partial commit or lease renewal. */
int8_t agent_wire_v3_feed(agent_wire_v3_t *wire, uint8_t logical, uint32_t now);
uint8_t agent_wire_v3_chord(uint8_t rank);
void agent_wire_v3_event(uint8_t key, uint32_t generation, uint16_t sequence,
                         uint16_t boot, uint8_t masks[13]);

void agent_wire_v3_fast_event(uint8_t key, uint32_t generation, uint16_t sequence,
    uint16_t boot, uint32_t masks[6]);

void agent_wire_v3_proof(const nuphybar_v3_state_t *state, uint16_t revision,
    uint8_t key, uint32_t now, uint8_t payload[28]);
