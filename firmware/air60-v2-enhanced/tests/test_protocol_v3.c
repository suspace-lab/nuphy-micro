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
        NUPHYBAR_FEATURE_STATUS_BAR | NUPHYBAR_FEATURE_TASK_SWITCHING | (11u << 4);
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

static void checksum(uint8_t *packet) {
    packet[19] = nuphybar_crc8(packet, 19);
}

static void make_control(uint8_t *packet, uint8_t kind, uint32_t generation) {
    memset(packet, 0, NUPHYBAR_V3_PACKET_SIZE);
    packet[0] = 0xA5;
    packet[1] = 3;
    packet[2] = kind;
    write_u32(&packet[4], generation);
    packet[8] = 0xFF;
    packet[16] = 5;
    packet[17] = 10;
    checksum(packet);
}

int main(void) {
    nuphybar_v3_state_t state;
    uint8_t packet[NUPHYBAR_V3_PACKET_SIZE];
    uint8_t acknowledgment[NUPHYBAR_V3_PACKET_SIZE];
    nuphybar_v3_state_init(&state);
    make_snapshot(packet);
    const uint8_t golden[] = {
        0xa5, 0x03, 0x01, 0xbf, 0x07, 0x00, 0x00, 0x00, 0x09, 0x04,
        0x02, 0x00, 0x00, 0x20, 0x05, 0x02, 0x05, 0x0a, 0x00, 0x16,
    };
    assert(memcmp(packet, golden, sizeof(golden)) == 0);

    assert(nuphybar_v3_receive(&state, packet, 100, acknowledgment) ==
           NUPHYBAR_PACKET_ACCEPTED);
    assert(state.mode == NUPHYBAR_ACTIVE);
    assert(state.managed_mask == 0x0205);
    assert(nuphybar_v3_key_actionable(&state, 0));
    assert(nuphybar_v3_key_managed(&state, 2));
    assert(!nuphybar_v3_key_actionable(&state, 2));
    assert(nuphybar_v3_key_actionable(&state, 9));
    assert(!nuphybar_v3_key_managed(&state, 8));
    nuphybar_rgb_t color;
    assert(nuphybar_v3_key_color(&state, 0, 100, &color));
    assert(color.blue > color.red);
    assert(!nuphybar_v3_key_color(&state, 2, 100, &color));
    assert(!nuphybar_v3_key_color(&state, 8, 100, &color));
    assert(nuphybar_v3_status_color(&state, 0, 100, &color));
    assert(color.red > color.blue);
    assert(acknowledgment[1] == NUPHYBAR_V3_VERSION);
    assert(acknowledgment[2] == 4);

    // Corrupt or malformed frames never replace or renew committed state.
    nuphybar_v3_state_t committed = state;
    packet[12] ^= 1;
    assert(nuphybar_v3_receive(&state, packet, 200, acknowledgment) == NUPHYBAR_PACKET_INVALID);
    assert(memcmp(&state, &committed, sizeof(state)) == 0);
    make_snapshot(packet);
    write_u32(&packet[4], 8);
    packet[13] |= 0xC0;
    checksum(packet);
    assert(nuphybar_v3_receive(&state, packet, 200, acknowledgment) == NUPHYBAR_PACKET_INVALID);
    assert(memcmp(&state, &committed, sizeof(state)) == 0);
    make_snapshot(packet);
    assert(nuphybar_v3_receive(&state, packet, 200, acknowledgment) == NUPHYBAR_PACKET_IGNORED);

    assert(!nuphybar_v3_tick(&state, 5099));
    assert(nuphybar_v3_tick(&state, 5100));
    assert(state.mode == NUPHYBAR_ORDINARY);

    // A heartbeat after TTL may not restore takeover. A newer full snapshot can.
    make_control(packet, 2, 7);
    assert(nuphybar_v3_receive(&state, packet, 6000, acknowledgment) == NUPHYBAR_PACKET_IGNORED);
    make_snapshot(packet);
    write_u32(&packet[4], 8);
    checksum(packet);
    assert(nuphybar_v3_receive(&state, packet, 6000, acknowledgment) == NUPHYBAR_PACKET_ACCEPTED);
    make_control(packet, 2, 7);
    assert(nuphybar_v3_receive(&state, packet, 6100, acknowledgment) == NUPHYBAR_PACKET_IGNORED);
    assert(state.lease_deadline == 11000);
    make_control(packet, 2, 8);
    assert(nuphybar_v3_receive(&state, packet, 7000, acknowledgment) == NUPHYBAR_PACKET_ACCEPTED);
    assert(state.lease_deadline == 12000);
    make_control(packet, 2, 8);
    packet[17] = 6;
    checksum(packet);
    assert(nuphybar_v3_receive(&state, packet, 8000, acknowledgment) == NUPHYBAR_PACKET_INVALID);
    assert(state.lease_deadline == 12000);
    make_control(packet, 2, 8);
    assert(nuphybar_v3_receive(&state, packet, 12000, acknowledgment) == NUPHYBAR_PACKET_IGNORED);
    assert(state.mode == NUPHYBAR_ORDINARY);

    // Serial numbers and lease deadlines both tolerate UInt32 rollover.
    nuphybar_v3_state_init(&state);
    make_snapshot(packet);
    write_u32(&packet[4], 0xFFFFFFFEu);
    checksum(packet);
    assert(nuphybar_v3_receive(&state, packet, 0xFFFFFF00u, acknowledgment) == NUPHYBAR_PACKET_ACCEPTED);
    assert(!nuphybar_v3_tick(&state, 0xFFFFFFF0u));
    write_u32(&packet[4], 1);
    checksum(packet);
    assert(nuphybar_v3_receive(&state, packet, 100, acknowledgment) == NUPHYBAR_PACKET_ACCEPTED);
    make_control(packet, 3, 2);
    assert(nuphybar_v3_receive(&state, packet, 200, acknowledgment) == NUPHYBAR_PACKET_ACCEPTED);
    assert(state.mode == NUPHYBAR_ORDINARY);
    assert(!nuphybar_v3_key_actionable(&state, 9));

    make_snapshot(packet);
    packet[12] ^= 1;
    assert(nuphybar_v3_receive(&state, packet, 6000, acknowledgment) ==
           NUPHYBAR_PACKET_INVALID);
    assert(state.mode == NUPHYBAR_ORDINARY);

    puts("enhanced v3 protocol tests passed");
    return 0;
}
