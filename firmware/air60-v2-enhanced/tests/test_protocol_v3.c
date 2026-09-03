/* SPDX-License-Identifier: GPL-2.0-or-later */
#include "nuphybar_protocol_v3.h"

#include <assert.h>
#include <stdio.h>
#include <string.h>

static void write_u32(uint8_t *bytes, uint32_t value) {
    bytes[0] = (uint8_t)value;
    bytes[1] = (uint8_t)(value >> 8);
    bytes[2] = (uint8_t)(value >> 16);
    bytes[3] = (uint8_t)(value >> 24);
}

static void make_snapshot(uint8_t *packet) {
    memset(packet, 0, NUPHYBAR_V3_PACKET_SIZE);
    packet[0] = 0xA5;
    packet[1] = NUPHYBAR_V3_VERSION;
    packet[2] = 1;
    packet[3] = NUPHYBAR_FEATURE_ENABLED | NUPHYBAR_FEATURE_SLOT_LIGHTS |
        NUPHYBAR_FEATURE_TASK_SWITCHING | (11u << 4);
    write_u32(&packet[4], 7);
    packet[8] = 9;
    packet[9] = NUPHYBAR_REQUIRES_INPUT;
    uint32_t states = NUPHYBAR_THINKING |
        ((uint32_t)NUPHYBAR_REQUIRES_INPUT << 27);
    write_u32(&packet[10], states);
    packet[14] = 0x05;
    packet[15] = 0x02; /* sparse managed keys 0, 2 and 9 */
    packet[16] = 5;
    packet[17] = NUPHYBAR_V3_KEY_COUNT;
    packet[19] = nuphybar_crc8(packet, NUPHYBAR_V3_PACKET_SIZE - 1u);
}

int main(void) {
    nuphybar_v3_state_t state;
    uint8_t packet[NUPHYBAR_V3_PACKET_SIZE];
    uint8_t acknowledgment[NUPHYBAR_V3_PACKET_SIZE];
    nuphybar_v3_state_init(&state);
    make_snapshot(packet);

    assert(nuphybar_v3_receive(&state, packet, 100, acknowledgment) ==
           NUPHYBAR_PACKET_ACCEPTED);
    assert(state.mode == NUPHYBAR_ACTIVE);
    assert(state.managed_mask == 0x0205);
    assert(nuphybar_v3_key_actionable(&state, 0));
    assert(nuphybar_v3_key_managed(&state, 2));
    assert(!nuphybar_v3_key_actionable(&state, 2));
    assert(nuphybar_v3_key_actionable(&state, 9));
    assert(!nuphybar_v3_key_managed(&state, 8));
    assert(acknowledgment[1] == NUPHYBAR_V3_VERSION);
    assert(acknowledgment[2] == 4);
    assert(!nuphybar_v3_tick(&state, 5099));
    assert(nuphybar_v3_tick(&state, 5100));
    assert(state.mode == NUPHYBAR_ORDINARY);

    make_snapshot(packet);
    packet[12] ^= 1;
    assert(nuphybar_v3_receive(&state, packet, 6000, acknowledgment) ==
           NUPHYBAR_PACKET_INVALID);
    assert(state.mode == NUPHYBAR_ORDINARY);

    puts("enhanced v3 protocol tests passed");
    return 0;
}
