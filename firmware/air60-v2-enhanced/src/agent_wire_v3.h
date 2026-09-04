/* SPDX-License-Identifier: GPL-2.0-or-later */
#pragma once
#include "nuphybar_protocol_v3.h"

typedef struct {
    nuphybar_v3_state_t state;
    bool pending;
    bool claimed;
    uint8_t count;
    uint8_t header;
    uint8_t packet[20];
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
