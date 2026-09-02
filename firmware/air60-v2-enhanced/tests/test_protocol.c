/* SPDX-License-Identifier: GPL-2.0-or-later */
#include "nuphybar_protocol.h"
#include "nuphybar_ble.h"
#include "agent_light_transport.h"

#include <assert.h>
#include <stdio.h>
#include <string.h>

static void set_u32(uint8_t *bytes, uint32_t value) {
    bytes[0] = (uint8_t)value;
    bytes[1] = (uint8_t)(value >> 8);
    bytes[2] = (uint8_t)(value >> 16);
    bytes[3] = (uint8_t)(value >> 24);
}

static void snapshot(uint8_t *packet, uint32_t generation) {
    memset(packet, 0, NUPHYBAR_PACKET_SIZE);
    packet[0] = 0xA5;
    packet[1] = NUPHYBAR_VERSION;
    packet[2] = 1;
    packet[3] = NUPHYBAR_FEATURE_ENABLED | NUPHYBAR_FEATURE_SLOT_LIGHTS |
                NUPHYBAR_FEATURE_STATUS_BAR | NUPHYBAR_FEATURE_TASK_SWITCHING;
    set_u32(&packet[4], generation);
    packet[8] = 2;
    packet[9] = NUPHYBAR_ERROR;
    uint32_t packed = NUPHYBAR_IDLE | (NUPHYBAR_THINKING << 3) |
        (NUPHYBAR_COMPLETE << 6) | (NUPHYBAR_REQUIRES_INPUT << 9) |
        (NUPHYBAR_ERROR << 12);
    packet[10] = (uint8_t)packed;
    packet[11] = (uint8_t)(packed >> 8);
    packet[12] = (uint8_t)(packed >> 16);
    packet[13] = 5;
    packet[14] = 90;
    packet[15] = nuphybar_crc8(packet, 15);
}

static uint8_t raw_symbol(uint8_t symbol) {
    return (symbol & 1) | ((symbol & 2) << 1);
}

static void ble_frame(
    nuphybar_ble_receiver_t *receiver,
    nuphybar_state_t *state,
    const uint8_t *bytes,
    uint8_t length,
    uint32_t *now) {
    static const uint8_t prefix[] = {0, 3, 0, 3, 1, 2};
    for (uint8_t i = 0; i < sizeof(prefix); i++) {
        *now += i < 2 ? 240 : 45;
        nuphybar_ble_observe(receiver, state, raw_symbol(prefix[i]), *now);
    }
    uint8_t clock = 1;
    for (uint8_t byte = 0; byte < length; byte++) {
        for (int8_t bit = 7; bit >= 0; bit--) {
            clock ^= 1;
            uint8_t symbol = (uint8_t)((((bytes[byte] >> bit) & 1)) | (clock << 1));
            *now += 35;
            nuphybar_ble_observe(receiver, state, raw_symbol(symbol), *now);
        }
    }
}

static uint8_t compact_snapshot(uint8_t *frame, uint8_t sequence) {
    const uint8_t states[NUPHYBAR_SLOT_COUNT] = {
        NUPHYBAR_IDLE, NUPHYBAR_THINKING, NUPHYBAR_COMPLETE,
        NUPHYBAR_REQUIRES_INPUT, NUPHYBAR_ERROR, NUPHYBAR_UNASSIGNED,
    };
    uint32_t payload = 0;
    for (uint8_t index = 0; index < NUPHYBAR_SLOT_COUNT; index++)
        payload |= (uint32_t)states[index] << (index * 3u);
    payload |= (2u << 18) | (1u << 21) | (1u << 22) | (1u << 23);
    frame[0] = (uint8_t)((sequence << 4) | (NUPHYBAR_VERSION << 2));
    frame[1] = (uint8_t)payload;
    frame[2] = (uint8_t)(payload >> 8);
    frame[3] = (uint8_t)(payload >> 16);
    frame[4] = nuphybar_crc8(frame, 4);
    return 5;
}

static uint8_t compact_snapshot_with_states(
    uint8_t *frame,
    uint8_t sequence,
    const uint8_t states[NUPHYBAR_SLOT_COUNT],
    uint8_t selected) {
    uint32_t payload = (uint32_t)(selected == 0xFFu ? 7u : selected) << 18;
    for (uint8_t index = 0; index < NUPHYBAR_SLOT_COUNT; index++)
        payload |= (uint32_t)states[index] << (index * 3u);
    payload |= (1u << 21) | (1u << 22) | (1u << 23);
    frame[0] = (uint8_t)((sequence << 4) | (NUPHYBAR_VERSION << 2));
    frame[1] = (uint8_t)payload;
    frame[2] = (uint8_t)(payload >> 8);
    frame[3] = (uint8_t)(payload >> 16);
    frame[4] = nuphybar_crc8(frame, 4);
    return 5;
}

static uint8_t full_raw(uint8_t logical, bool caps) {
    return (logical & 1u) | ((logical & 0x7eu) << 1) | (caps ? 2u : 0u);
}

static void agent_long_wake(agent_light_transport_t *transport, uint32_t *now) {
    agent_light_feed_raw_byte(transport, AGENT_WAKE_RAW_VALUE, ++*now);
    *now += AGENT_WAKE_QUALIFY_MS;
    agent_light_feed_raw_byte(transport, AGENT_WAKE_RAW_VALUE, *now);
    assert(transport->wake_count == 1u);
}

static void agent_full_snapshot(
    agent_light_transport_t *transport,
    const agent_state_t states[AGENT_LIGHT_KEY_COUNT],
    uint32_t *now) {
    uint32_t packed = 0;
    for (uint8_t key = 0; key < AGENT_LIGHT_KEY_COUNT; key++)
        packed |= (uint32_t)states[key] << (key * 2u);
    uint8_t logical[5] = {(uint8_t)(96u | agent_light_snapshot_crc4(packed))};
    for (uint8_t fragment = 0; fragment < 4; fragment++)
        logical[fragment + 1] = (uint8_t)((fragment << 5) |
            ((packed >> (fragment * 5u)) & 0x1fu));
    for (uint8_t index = 0; index < 5; index++) {
        *now += 25;
        agent_light_feed_raw_byte(transport, full_raw(logical[index], true), *now);
    }
}

static void agent_full_logical(
    agent_light_transport_t *transport,
    uint8_t logical,
    uint32_t *now) {
    *now += 25;
    agent_light_feed_raw_byte(transport, full_raw(logical, true), *now);
}

static void agent_full_metadata(
    agent_light_transport_t *transport,
    uint8_t active_key_count,
    uint8_t features,
    uint8_t selected_key,
    uint32_t *now) {
    agent_full_logical(transport, 85, now);
    agent_full_logical(transport,
        (uint8_t)((active_key_count - 1u) |
            ((features & AGENT_LIGHT_FEATURE_SLOT_LIGHTS) ? 0x10u : 0u)), now);
    agent_full_logical(transport, 86, now);
    agent_full_logical(transport,
        (uint8_t)((selected_key == AGENT_LIGHT_SELECTED_NONE ? 15u : selected_key) |
            ((features & AGENT_LIGHT_FEATURE_STATUS_BAR) ? 0x10u : 0u) |
            ((features & AGENT_LIGHT_FEATURE_TASK_SWITCHING) ? 0x20u : 0u)), now);
}

static uint8_t safe_raw(uint8_t symbol, bool caps) {
    return (symbol & 1u) | ((symbol & 0x0eu) << 1) | (caps ? 2u : 0u);
}

static void agent_safe_logical(
    agent_light_transport_t *transport,
    uint8_t logical,
    uint8_t *phase,
    uint32_t *now) {
    uint8_t chunks[5] = {7, 7, logical >> 4, (logical >> 1) & 7u, logical & 1u};
    for (uint8_t index = 0; index < 5; index++) {
        *phase ^= 1u;
        *now += 25;
        agent_light_feed_raw_byte(
            transport, safe_raw((uint8_t)(chunks[index] | (*phase << 3)), true), *now);
    }
}

static uint8_t agent_v2_crc4(uint8_t frame_kind, uint32_t payload, uint8_t bit_count) {
    uint8_t crc = (uint8_t)(0x0Au ^ frame_kind);
    for (uint8_t shift = 0; shift < bit_count; shift += 4u)
        crc ^= (uint8_t)((payload >> shift) & 0x0Fu);
    return crc & 0x0Fu;
}

/* Send one FULL logical, inserting the v2 transition spacer only inside an
 * assembled frame. A frame boundary uses the transport's normal 83/84
 * transition handling and must not be mistaken for v2 data. */
static void agent_v2_full_logical(
    agent_light_transport_t *transport,
    uint8_t logical,
    uint32_t *now) {
    if (transport->v2_frame_pending && transport->v2_frame_kind != 0u &&
        transport->has_full_logical && transport->last_full_logical == logical) {
        *now += 25;
        agent_light_feed_raw_byte(
            transport, full_raw(AGENT_WIRE_V2_FULL_TRANSITION_SPACER, true), *now);
    }
    *now += 25;
    agent_light_feed_raw_byte(transport, full_raw(logical, true), *now);
}

static void agent_v2_hello(
    agent_light_transport_t *transport,
    uint32_t *now) {
    agent_v2_full_logical(transport, AGENT_WIRE_V2_VERSION_MARKER, now);
    agent_v2_full_logical(transport, AGENT_WIRE_V2_TYPE_HELLO, now);
}

static void agent_v2_configuration(
    agent_light_transport_t *transport,
    uint8_t active_key_count,
    uint8_t features,
    uint8_t brightness,
    uint32_t *now) {
    uint32_t payload = active_key_count | ((uint32_t)features << 3u) |
        ((uint32_t)brightness << 6u);
    agent_v2_full_logical(transport, AGENT_WIRE_V2_VERSION_MARKER, now);
    agent_v2_full_logical(transport, AGENT_WIRE_V2_TYPE_CONFIGURATION, now);
    agent_v2_full_logical(transport, (uint8_t)(payload & 0x7Fu), now);
    agent_v2_full_logical(transport, (uint8_t)((payload >> 7u) & 0x7Fu), now);
    agent_v2_full_logical(transport,
        (uint8_t)(AGENT_WIRE_V2_COMMIT_BASE | agent_v2_crc4(4u, payload, 10u)), now);
}

static void agent_v2_snapshot(
    agent_light_transport_t *transport,
    const uint8_t states[NUPHYBAR_SLOT_COUNT],
    uint8_t selected,
    uint32_t *now) {
    uint32_t payload = (uint32_t)(selected == AGENT_LIGHT_SELECTED_NONE ? 7u : selected) << 18u;
    for (uint8_t slot = 0; slot < NUPHYBAR_SLOT_COUNT; slot++)
        payload |= (uint32_t)states[slot] << (slot * 3u);
    agent_v2_full_logical(transport, AGENT_WIRE_V2_VERSION_MARKER, now);
    agent_v2_full_logical(transport, AGENT_WIRE_V2_TYPE_SNAPSHOT, now);
    for (uint8_t fragment = 0; fragment < 3; fragment++)
        agent_v2_full_logical(transport,
            (uint8_t)((payload >> (fragment * 7u)) & 0x7Fu), now);
    agent_v2_full_logical(transport,
        (uint8_t)(AGENT_WIRE_V2_COMMIT_BASE | agent_v2_crc4(2u, payload, 21u)), now);
}

static void agent_v2_delta(
    agent_light_transport_t *transport,
    uint8_t slot,
    uint8_t state,
    uint32_t *now) {
    uint32_t payload = slot | ((uint32_t)state << 3u);
    agent_v2_full_logical(transport, AGENT_WIRE_V2_VERSION_MARKER, now);
    agent_v2_full_logical(transport, AGENT_WIRE_V2_TYPE_DELTA, now);
    agent_v2_full_logical(transport, (uint8_t)payload, now);
    agent_v2_full_logical(transport,
        (uint8_t)(AGENT_WIRE_V2_COMMIT_BASE | agent_v2_crc4(3u, payload, 6u)), now);
}

int main(void) {
    nuphybar_selection_transition_t transition;
    nuphybar_selection_transition_reset(&transition);
    assert(nuphybar_selected_brightness(0u) == 255u);
    assert(nuphybar_selected_brightness(1500u) == NUPHYBAR_SELECTED_BREATHE_MINIMUM);
    assert(nuphybar_selected_brightness(3000u) == 255u);

    /* Selecting the first key has no outgoing fade. Moving selection captures
     * the old key's exact breathe level and restores it monotonically to full
     * brightness over 400 ms. */
    nuphybar_selection_transition_update(
        &transition, AGENT_LIGHT_SELECTED_NONE, 1u, 0u);
    assert(!transition.active);
    assert(nuphybar_slot_animation_brightness(&transition, 1u, 1u, 0u) == 255u);
    assert(nuphybar_slot_animation_brightness(&transition, 1u, 1u, 1500u) == 32u);
    nuphybar_selection_transition_update(&transition, 1u, 2u, 1500u);
    assert(nuphybar_slot_is_releasing(&transition, 1u, 1500u));
    assert(nuphybar_slot_animation_brightness(&transition, 2u, 1u, 1500u) == 32u);
    assert(nuphybar_slot_animation_brightness(&transition, 2u, 1u, 1700u) == 143u);
    assert(nuphybar_slot_animation_brightness(&transition, 2u, 1u, 1899u) == 254u);
    assert(nuphybar_slot_animation_brightness(&transition, 2u, 1u, 1900u) == 255u);
    assert(!nuphybar_slot_is_releasing(&transition, 1u, 1900u));
    assert(nuphybar_slot_animation_brightness(&transition, 2u, 2u, 1500u) == 255u);
    assert(nuphybar_slot_animation_brightness(&transition, 2u, 2u, 3000u) == 32u);

    /* A rapid second switch replaces the outgoing key deterministically; the
     * abandoned fade returns to steady rather than leaking another animation. */
    nuphybar_selection_transition_update(&transition, 2u, 3u, 1600u);
    assert(transition.outgoing_slot == 2u);
    assert(!nuphybar_slot_is_releasing(&transition, 1u, 1600u));
    assert(nuphybar_slot_is_releasing(&transition, 2u, 1600u));
    assert(nuphybar_slot_animation_brightness(&transition, 3u, 3u, 1600u) == 255u);

    /* Unsigned elapsed-time arithmetic keeps both animations correct when the
     * 32-bit keyboard timer wraps. */
    nuphybar_selection_transition_reset(&transition);
    nuphybar_selection_transition_update(
        &transition, AGENT_LIGHT_SELECTED_NONE, 0u, UINT32_MAX - 99u);
    assert(nuphybar_slot_animation_brightness(&transition, 0u, 0u, 100u) ==
        nuphybar_selected_brightness(200u));
    nuphybar_selection_transition_update(&transition, 0u, 1u, 100u);
    assert(nuphybar_slot_animation_brightness(&transition, 1u, 1u, 100u) == 255u);
    assert(nuphybar_slot_animation_brightness(&transition, 1u, 0u, 500u) == 255u);

    nuphybar_state_t selection_state;
    nuphybar_state_init(&selection_state);
    uint8_t selection_packet[NUPHYBAR_PACKET_SIZE];
    uint8_t selection_ack[NUPHYBAR_PACKET_SIZE];
    snapshot(selection_packet, 1u);
    assert(nuphybar_receive(
        &selection_state, selection_packet, 0u, selection_ack) ==
        NUPHYBAR_PACKET_ACCEPTED);
    selection_packet[8] = 1u;
    set_u32(&selection_packet[4], 2u);
    selection_packet[15] = nuphybar_crc8(selection_packet, 15);
    assert(nuphybar_receive(
        &selection_state, selection_packet, 1500u, selection_ack) ==
        NUPHYBAR_PACKET_ACCEPTED);
    nuphybar_rgb_t selection_color;
    assert(nuphybar_slot_color(
        &selection_state, 2u, 1500u, &selection_color));
    uint8_t release_start = nuphybar_selected_brightness(1500u);
    assert(selection_color.green == (uint8_t)((255u * release_start) / 255u));
    assert(selection_color.green == release_start);
    assert(nuphybar_slot_color(
        &selection_state, 2u, 1900u, &selection_color));
    assert(selection_color.green == 255u);
    assert(nuphybar_slot_color(
        &selection_state, 1u, 1500u, &selection_color));
    assert(selection_color.red == 48u);
    assert(selection_color.green == 79u);
    assert(selection_color.blue == 255u);

    agent_light_transport_t agent;
    agent_light_transport_init(&agent, AGENT_WIRE_AUTO);
    uint32_t agent_now = 100;
    assert(agent.state.active_key_count == 0);
    assert(agent.state.features == 0);
    assert(agent.state.selected_key == AGENT_LIGHT_SELECTED_NONE);

    /* A snapshot without its preceding metadata may cache state, but must not
     * take over the historical six-key default. */
    agent_light_transport_t cold_agent;
    agent_light_transport_init(&cold_agent, AGENT_WIRE_FULL_8BIT);
    uint32_t cold_now = 100;
    const agent_state_t cold_states[AGENT_LIGHT_KEY_COUNT] = {
        AGENT_WORKING, AGENT_WORKING, AGENT_WORKING, AGENT_WORKING, AGENT_WORKING,
        AGENT_WORKING, AGENT_OFF, AGENT_OFF, AGENT_OFF, AGENT_OFF,
    };
    agent_full_snapshot(&cold_agent, cold_states, &cold_now);
    assert(cold_agent.state.synced);
    assert(cold_agent.state.active_key_count == 0);
    assert(agent_light_diagnostic_code(&cold_agent) == 1);
    assert(!agent_light_key_color(
        &cold_agent, 0, cold_now, &(nuphybar_rgb_t){0}));
    assert(!agent_light_status_color(
        &cold_agent, 0, cold_now, &(nuphybar_rgb_t){0}));

    agent_long_wake(&agent, &agent_now);
    agent_full_metadata(&agent, 4,
        AGENT_LIGHT_FEATURE_SLOT_LIGHTS | AGENT_LIGHT_FEATURE_STATUS_BAR |
            AGENT_LIGHT_FEATURE_TASK_SWITCHING,
        1, &agent_now);
    assert(agent.capability == AGENT_WIRE_FULL_8BIT);
    assert(agent.state.active_key_count == 4);
    assert(agent.state.features & AGENT_LIGHT_FEATURE_TASK_SWITCHING);
    assert(agent.state.selected_key == 1);
    const agent_state_t agent_states[AGENT_LIGHT_KEY_COUNT] = {
        AGENT_OFF, AGENT_WORKING, AGENT_WAITING, AGENT_ATTENTION, AGENT_WORKING,
        AGENT_OFF, AGENT_ATTENTION, AGENT_WAITING, AGENT_WORKING, AGENT_ATTENTION,
    };
    agent_full_snapshot(&agent, agent_states, &agent_now);
    assert(agent.capability == AGENT_WIRE_FULL_8BIT);
    assert(agent.state.synced);
    assert(agent.committed_snapshots == 1);
    assert(agent.committed_metadata == 1);
    assert(agent.commit_sequence == 2);
    assert(agent.last_commit_tick == agent_now);
    assert(memcmp(agent.state.keys, agent_states, sizeof(agent_states)) == 0);
    assert(agent_light_poll_interval(&agent, agent_now) == 25);
    nuphybar_rgb_t agent_color_a;
    nuphybar_rgb_t agent_color_b;
    assert(agent_light_key_color(&agent, 1, 0, &agent_color_a));
    assert(agent_light_key_color(&agent, 1, 800, &agent_color_b));
    assert(memcmp(&agent_color_a, &agent_color_b, sizeof(agent_color_a)) != 0);
    /* An idle key inside the takeover prefix keeps the original low-intensity
     * base color instead of being painted black or returned to factory RGB. */
    assert(agent_light_key_color(&agent, 0, agent_now, &agent_color_a));
    assert(agent_color_a.red == NUPHYBAR_IDLE_CHANNEL &&
           agent_color_a.green == NUPHYBAR_IDLE_CHANNEL &&
           agent_color_a.blue == NUPHYBAR_IDLE_CHANNEL);
    assert(!agent_light_key_color(&agent, 4, agent_now, &agent_color_a));
    assert(agent_light_status_color(&agent, 0, agent_now, &agent_color_a));
    assert(agent_light_diagnostic_code(&agent) == 6);

    /* Invalid metadata is atomic and cannot expand the takeover range. */
    uint32_t rejected_before_metadata = agent.rejected_packets;
    agent_full_logical(&agent, 85, &agent_now);
    agent_full_logical(&agent, 0x19, &agent_now); /* ten keys */
    agent_full_logical(&agent, 86, &agent_now);
    agent_full_logical(&agent, 10, &agent_now); /* selected is outside 0...9 */
    assert(agent.rejected_packets == rejected_before_metadata + 1);
    assert(agent.rejected_packets_by_reason[AGENT_REJECT_METADATA_RANGE] == 1);
    assert(agent.last_reject_reason == AGENT_REJECT_METADATA_RANGE);
    assert(agent.state.active_key_count == 4);
    assert(agent.state.selected_key == 1);

    agent_now += 25;
    agent_light_feed_raw_byte(&agent, full_raw((uint8_t)(3u * 4u + AGENT_WAITING), false), agent_now);
    assert(agent.state.keys[3] == AGENT_WAITING);
    /* A Caps-only raw-byte change must not replay the semantic packet. */
    uint32_t accepted = agent.accepted_packets;
    agent_light_feed_raw_byte(&agent, full_raw((uint8_t)(3u * 4u + AGENT_WAITING), true), agent_now + 1);
    assert(agent.accepted_packets == accepted);
    assert(agent.rejected_packets_by_reason[AGENT_REJECT_DUPLICATE] == 1);
    agent_now += 25;
    agent_light_feed_raw_byte(&agent, full_raw((uint8_t)(40u + 3u * 4u + AGENT_EVENT_ERROR), true), agent_now);
    assert(agent.state.events[3].active);
    assert(agent.committed_deltas == 1);
    assert(agent.committed_events == 1);
    assert(agent.commit_sequence == 4);

    /* Diagnostic control is three logical codes, renews only the wire window,
     * and always times itself out without changing committed Agent state. */
    agent_light_transport_t diagnostic_agent = agent;
    uint32_t diagnostic_now = agent_now;
    uint32_t state_deadline_anchor = diagnostic_agent.state.last_update_ms;
    uint32_t diagnostic_rejects =
        diagnostic_agent.rejected_packets_by_reason[AGENT_REJECT_DIAGNOSTIC_REQUEST];
    agent_full_logical(&diagnostic_agent, 87, &diagnostic_now);
    agent_full_logical(&diagnostic_agent, 0x14, &diagnostic_now);
    agent_full_logical(&diagnostic_agent, 37, &diagnostic_now);
    agent_diagnostic_request_t diagnostic_request;
    assert(!agent_light_take_diagnostic_request(&diagnostic_agent, &diagnostic_request));
    assert(diagnostic_agent.rejected_packets_by_reason[AGENT_REJECT_DIAGNOSTIC_REQUEST] ==
        diagnostic_rejects + 1u);

    agent_full_logical(&diagnostic_agent, 87, &diagnostic_now);
    agent_full_logical(&diagnostic_agent, 0x00, &diagnostic_now);
    agent_full_logical(&diagnostic_agent, 38, &diagnostic_now);
    assert(diagnostic_agent.diagnostic_mode);
    assert(diagnostic_agent.diagnostic_capture_id == 38);
    uint32_t diagnostic_deadline = diagnostic_agent.diagnostic_mode_deadline;
    assert(agent_light_take_diagnostic_request(&diagnostic_agent, &diagnostic_request));
    assert(diagnostic_request.kind == 0);

    agent_full_logical(&diagnostic_agent, 87, &diagnostic_now);
    agent_full_logical(&diagnostic_agent, 0x14, &diagnostic_now);
    agent_full_logical(&diagnostic_agent, 37, &diagnostic_now);
    assert(agent_light_take_diagnostic_request(&diagnostic_agent, &diagnostic_request));
    assert(diagnostic_request.kind == 1);
    assert(diagnostic_request.option == 4);
    assert(diagnostic_request.nonce == 37);
    assert(diagnostic_agent.state.last_update_ms == state_deadline_anchor);

    /* Engineering faults are closed, session-scoped requests. The retained
     * event is already expired yet survives housekeeping; the renderer fault
     * changes both the mirrored decision and the actual color returned to the
     * LED writer. */
    agent_full_logical(&diagnostic_agent, 87, &diagnostic_now);
    agent_full_logical(&diagnostic_agent, 0x52, &diagnostic_now);
    agent_full_logical(&diagnostic_agent, 42, &diagnostic_now);
    assert(agent_light_take_diagnostic_request(&diagnostic_agent, &diagnostic_request));
    assert(diagnostic_request.kind == 5);
    assert(diagnostic_request.option == 2);
    assert(diagnostic_agent.state.events[2].active);
    assert(diagnostic_agent.state.events[2].type == AGENT_EVENT_CANCELLED);
    assert(!agent_light_tick(&diagnostic_agent, diagnostic_now + 1u));
    assert(diagnostic_agent.state.events[2].active);

    agent_full_logical(&diagnostic_agent, 87, &diagnostic_now);
    agent_full_logical(&diagnostic_agent, 0x62, &diagnostic_now);
    agent_full_logical(&diagnostic_agent, 43, &diagnostic_now);
    assert(agent_light_take_diagnostic_request(&diagnostic_agent, &diagnostic_request));
    assert(diagnostic_request.kind == 6);
    assert(diagnostic_request.option == 2);
    agent_render_proof_t injected_render;
    assert(agent_light_render_proof(
        &diagnostic_agent, 2, diagnostic_now, &injected_render));
    assert(injected_render.semantic_state != diagnostic_agent.state.keys[2]);
    assert(injected_render.rgb_after_scale.red == 128);
    assert(injected_render.rgb_after_scale.green == 32);
    assert(injected_render.rgb_after_scale.blue == 160);

    /* END is a preemptive session barrier for the BLE diagnostic emitter.
     * A later BEGIN starts a clean session and clears the abort request. */
    agent_full_logical(&diagnostic_agent, 87, &diagnostic_now);
    agent_full_logical(&diagnostic_agent, 0x40, &diagnostic_now);
    agent_full_logical(&diagnostic_agent, 39, &diagnostic_now);
    assert(!diagnostic_agent.diagnostic_mode);
    assert(diagnostic_agent.diagnostic_abort_requested);
    assert(diagnostic_agent.diagnostic_retain_expired_event_slot == AGENT_LIGHT_SELECTED_NONE);
    assert(diagnostic_agent.diagnostic_renderer_wrong_color_slot == AGENT_LIGHT_SELECTED_NONE);
    assert(!agent_light_tick(&diagnostic_agent, diagnostic_now + 1u));
    assert(!diagnostic_agent.state.events[2].active);
    assert(agent_light_take_diagnostic_request(&diagnostic_agent, &diagnostic_request));
    assert(diagnostic_request.kind == 4);
    assert(diagnostic_request.nonce == 39);

    /* A lost END acknowledgment may cause a bounded host retry. Repeating END
     * while already inactive remains safe and exposes the new nonce that the
     * keymap-level HELLO acknowledgment must echo. */
    agent_full_logical(&diagnostic_agent, 87, &diagnostic_now);
    agent_full_logical(&diagnostic_agent, 0x40, &diagnostic_now);
    agent_full_logical(&diagnostic_agent, 41, &diagnostic_now);
    assert(!diagnostic_agent.diagnostic_mode);
    assert(diagnostic_agent.diagnostic_abort_requested);
    assert(agent_light_take_diagnostic_request(&diagnostic_agent, &diagnostic_request));
    assert(diagnostic_request.kind == 4);
    assert(diagnostic_request.nonce == 41);

    agent_full_logical(&diagnostic_agent, 87, &diagnostic_now);
    agent_full_logical(&diagnostic_agent, 0x00, &diagnostic_now);
    agent_full_logical(&diagnostic_agent, 40, &diagnostic_now);
    assert(diagnostic_agent.diagnostic_mode);
    assert(!diagnostic_agent.diagnostic_abort_requested);
    diagnostic_deadline = diagnostic_agent.diagnostic_mode_deadline;
    assert(agent_light_take_diagnostic_request(&diagnostic_agent, &diagnostic_request));
    assert(diagnostic_request.kind == 0);

    agent_light_tick(&diagnostic_agent, diagnostic_deadline - 1u);
    assert(diagnostic_agent.diagnostic_mode);
    assert(!agent_light_tick(&diagnostic_agent, diagnostic_deadline));
    assert(!diagnostic_agent.diagnostic_mode);

    /* The 60-second boundary must not race the App's after-counters request.
     * Only read-only COUNTERS remains legal after automatic mode expiry. */
    diagnostic_now = diagnostic_deadline;
    agent_full_logical(&diagnostic_agent, 87, &diagnostic_now);
    agent_full_logical(&diagnostic_agent, 0x30, &diagnostic_now);
    agent_full_logical(&diagnostic_agent, 44, &diagnostic_now);
    assert(agent_light_take_diagnostic_request(&diagnostic_agent, &diagnostic_request));
    assert(diagnostic_request.kind == 3);
    assert(diagnostic_request.option == 0);
    assert(diagnostic_request.nonce == 44);
    assert(!diagnostic_agent.diagnostic_mode);

    diagnostic_rejects =
        diagnostic_agent.rejected_packets_by_reason[AGENT_REJECT_DIAGNOSTIC_REQUEST];
    agent_full_logical(&diagnostic_agent, 87, &diagnostic_now);
    agent_full_logical(&diagnostic_agent, 0x14, &diagnostic_now);
    agent_light_tick(&diagnostic_agent, diagnostic_now + 250u);
    assert(diagnostic_agent.rejected_packets_by_reason[AGENT_REJECT_DIAGNOSTIC_REQUEST] ==
        diagnostic_rejects + 1u);
    assert(agent_light_key_color(&agent, 3, agent_now, &(nuphybar_rgb_t){0}));
    assert(!agent_light_tick(&agent, agent_now + 1999));
    assert(agent.state.events[3].active);
    assert(!agent_light_tick(&agent, agent_now + 2000));
    assert(agent.state.events[3].active);
    /* A terminal Agent Wire event is persistent and is cleared only by an
     * explicit state update or an authoritative snapshot. */
    agent_full_logical(&agent,
        (uint8_t)(3u * 4u + AGENT_OFF), &agent_now);
    assert(!agent.state.events[3].active);

    agent_light_transport_t terminal_agent = agent;
    uint32_t terminal_now = agent_now;
    agent_full_logical(&terminal_agent,
        (uint8_t)(40u + 0u * 4u + AGENT_EVENT_COMPLETE), &terminal_now);
    assert(terminal_agent.state.events[0].active);
    agent_light_tick(&terminal_agent, terminal_now + 2000u);
    assert(terminal_agent.state.events[0].active);
    agent_full_snapshot(&terminal_agent, agent_states, &terminal_now);
    assert(!terminal_agent.state.events[0].active);

    uint32_t last_confirmed_state = agent.state.last_update_ms;
    assert(!agent_light_tick(
        &agent, last_confirmed_state + AGENT_WIRE_FAST_TTL_MS));
    assert(agent.state.synced);
    assert(agent_light_poll_interval(
        &agent, last_confirmed_state + AGENT_WIRE_FAST_TTL_MS) == 200);

    /* A long WAKE is visible from slow polling, enters fast polling without
     * renewing Agent state, resets the parser after qualification, and allows
     * an authoritative snapshot to recover without an App restart. */
    agent_now = last_confirmed_state + AGENT_WIRE_FAST_TTL_MS + 100u;
    uint32_t state_before_wake = agent.state.last_update_ms;
    agent_light_feed_raw_byte(&agent, AGENT_WAKE_RAW_VALUE | 2u, agent_now);
    assert(agent.wire_fast);
    assert(agent_light_poll_interval(&agent, agent_now) == 25);
    assert(agent.state.last_update_ms == state_before_wake);
    agent_now += AGENT_WAKE_QUALIFY_MS;
    agent_light_feed_raw_byte(&agent, AGENT_WAKE_RAW_VALUE | 2u, agent_now);
    assert(agent.wake_count == 2);
    assert(agent.state.last_update_ms == state_before_wake);
    agent_full_snapshot(&agent, agent_states, &agent_now);
    assert(agent.committed_snapshots == 2);
    assert(agent.state.synced);
    assert(memcmp(agent.state.keys, agent_states, sizeof(agent_states)) == 0);

    last_confirmed_state = agent.state.last_update_ms;
    assert(!agent_light_tick(&agent, last_confirmed_state + AGENT_WIRE_FAST_TTL_MS));
    assert(agent.state.synced);
    assert(!agent_light_tick(&agent, last_confirmed_state + AGENT_STATE_TTL_MS - 1));
    assert(agent_light_tick(&agent, last_confirmed_state + AGENT_STATE_TTL_MS));
    assert(!agent.state.synced);
    agent_now = last_confirmed_state + AGENT_STATE_TTL_MS;

    /* A bad or incomplete snapshot never changes the active state. */
    agent_full_snapshot(&agent, agent_states, &agent_now);
    assert(agent.committed_snapshots == 3);
    agent_state_t before[AGENT_LIGHT_KEY_COUNT];
    memcpy(before, agent.state.keys, sizeof(before));
    agent_light_feed_raw_byte(&agent, full_raw(96, false), ++agent_now);
    agent_light_feed_raw_byte(&agent, full_raw(0, false), ++agent_now);
    agent_light_feed_raw_byte(&agent, full_raw(64, false), ++agent_now); /* expected fragment 1 */
    assert(memcmp(agent.state.keys, before, sizeof(before)) == 0);
    assert(agent.rejected_packets > 0);
    agent_now += 300u;
    assert(!agent_light_tick(&agent, agent_now));

    /* FULL snapshot fragment 2 may share WAKE's raw byte. Its ordinary short
     * hold is replayed as protocol data and must not be mistaken for WAKE. */
    const agent_state_t wake_collision_states[AGENT_LIGHT_KEY_COUNT] = {
        AGENT_OFF, AGENT_OFF, AGENT_OFF, AGENT_OFF, AGENT_OFF,
        AGENT_ATTENTION, AGENT_WORKING, AGENT_WORKING, AGENT_OFF, AGENT_OFF,
    };
    agent_full_snapshot(&agent, wake_collision_states, &agent_now);
    assert(agent.committed_snapshots == 4);
    assert(memcmp(agent.state.keys, wake_collision_states,
        sizeof(wake_collision_states)) == 0);

    agent_light_transport_t safe_agent;
    agent_light_transport_init(&safe_agent, AGENT_WIRE_SAFE_5BIT);
    uint8_t safe_phase = 0;
    uint32_t safe_now = 100;
    agent_safe_logical(&safe_agent, 85, &safe_phase, &safe_now);
    agent_safe_logical(&safe_agent, 0x12, &safe_phase, &safe_now); /* three keys + slots */
    agent_safe_logical(&safe_agent, 86, &safe_phase, &safe_now);
    agent_safe_logical(&safe_agent, 0x31, &safe_phase, &safe_now); /* selected 1 + bar + task */
    assert(safe_agent.state.active_key_count == 3);
    assert(safe_agent.state.selected_key == 1);
    assert(safe_agent.state.features ==
        (AGENT_LIGHT_FEATURE_SLOT_LIGHTS | AGENT_LIGHT_FEATURE_STATUS_BAR |
         AGENT_LIGHT_FEATURE_TASK_SWITCHING));

    /* Compact fallback noise must not lock AUTO to SAFE before Agent Wire's
     * qualified LONG WAKE. After that boundary, a complete bootstrap logical
     * selects SAFE, and a held register value remains only a level sample. */
    agent_light_transport_t auto_safe_agent;
    agent_light_transport_init(&auto_safe_agent, AGENT_WIRE_AUTO);
    uint8_t auto_safe_phase = 0;
    uint32_t auto_safe_now = 100;
    agent_safe_logical(&auto_safe_agent, 85, &auto_safe_phase, &auto_safe_now);
    assert(auto_safe_agent.capability == AGENT_WIRE_AUTO);
    assert(auto_safe_agent.rejected_packets == 0u);
    agent_long_wake(&auto_safe_agent, &auto_safe_now);
    agent_safe_logical(&auto_safe_agent, 85, &auto_safe_phase, &auto_safe_now);
    assert(auto_safe_agent.capability == AGENT_WIRE_SAFE_5BIT);
    uint32_t auto_safe_rejected = auto_safe_agent.rejected_packets;
    agent_light_feed_raw_byte(
        &auto_safe_agent, auto_safe_agent.last_raw_byte, auto_safe_now + 1u);
    assert(auto_safe_agent.rejected_packets == auto_safe_rejected);
    agent_safe_logical(
        &auto_safe_agent, 0x10, &auto_safe_phase, &auto_safe_now);
    agent_safe_logical(
        &auto_safe_agent, 86, &auto_safe_phase, &auto_safe_now);
    agent_safe_logical(
        &auto_safe_agent, 0x3f, &auto_safe_phase, &auto_safe_now);
    agent_safe_logical(
        &auto_safe_agent, 96, &auto_safe_phase, &auto_safe_now);
    assert(auto_safe_agent.snapshot_pending);
    assert(!agent_light_tick(&auto_safe_agent, auto_safe_now + 999u));
    assert(auto_safe_agent.snapshot_pending);
    assert(!agent_light_tick(&auto_safe_agent, auto_safe_now + 1000u));
    assert(!auto_safe_agent.snapshot_pending);
    assert(auto_safe_agent.rejected_packets_by_reason[AGENT_REJECT_SNAPSHOT_TIMEOUT] == 1u);
    uint32_t safe_packed = 0;
    for (uint8_t key = 0; key < AGENT_LIGHT_KEY_COUNT; key++)
        safe_packed |= (uint32_t)agent_states[key] << (key * 2u);
    agent_safe_logical(&safe_agent,
        (uint8_t)(96u | agent_light_snapshot_crc4(safe_packed)), &safe_phase, &safe_now);
    for (uint8_t fragment = 0; fragment < 4; fragment++)
        agent_safe_logical(&safe_agent,
            (uint8_t)((fragment << 5) | ((safe_packed >> (fragment * 5u)) & 0x1fu)),
            &safe_phase, &safe_now);
    assert(safe_agent.state.synced);
    assert(memcmp(safe_agent.state.keys, agent_states, sizeof(agent_states)) == 0);
    uint32_t safe_state_before_wake = safe_agent.state.last_update_ms;
    safe_now = safe_state_before_wake + AGENT_WIRE_FAST_TTL_MS;
    assert(!agent_light_tick(&safe_agent, safe_now));
    assert(!safe_agent.wire_fast);
    assert(safe_agent.state.synced);
    agent_light_feed_raw_byte(&safe_agent, AGENT_WAKE_RAW_VALUE, ++safe_now);
    assert(safe_agent.wire_fast);
    assert(safe_agent.state.last_update_ms == safe_state_before_wake);
    safe_now += AGENT_WAKE_QUALIFY_MS;
    agent_light_feed_raw_byte(&safe_agent, AGENT_WAKE_RAW_VALUE, safe_now);
    assert(safe_agent.wake_count == 1);
    agent_safe_logical(&safe_agent,
        (uint8_t)(96u | agent_light_snapshot_crc4(safe_packed)), &safe_phase, &safe_now);
    for (uint8_t fragment = 0; fragment < 4; fragment++)
        agent_safe_logical(&safe_agent,
            (uint8_t)((fragment << 5) | ((safe_packed >> (fragment * 5u)) & 0x1fu)),
            &safe_phase, &safe_now);
    assert(safe_agent.committed_snapshots == 2);
    assert(safe_agent.state.last_update_ms > safe_state_before_wake);

    /* Accelerated 30-minute model: every three-second heartbeat is covered by
     * the six-second fast-poll TTL. No repeated LONG WAKE is needed, and the
     * Agent state must never release. */
    for (uint16_t heartbeat = 0; heartbeat < 600; heartbeat++) {
        safe_now += 3000u;
        assert(!agent_light_tick(&safe_agent, safe_now));
        assert(safe_agent.wire_fast);
        agent_safe_logical(&safe_agent, 80u, &safe_phase, &safe_now);
        assert(safe_agent.state.synced);
    }
    assert(safe_agent.wake_count == 1u);
    assert(safe_agent.state_expirations == 0u);

    /* Agent Wire v2 is negotiated by HELLO and keeps the six Codex states as
     * state values: Complete/Error do not depend on a timed event effect.
     * Reorders are sent as one snapshot, while a single-slot change can use a
     * low-latency delta. */
    agent_light_transport_t v2_agent;
    agent_light_transport_init(&v2_agent, AGENT_WIRE_FULL_8BIT);
    uint32_t v2_now = 100;
    agent_v2_hello(&v2_agent, &v2_now);
    assert(v2_agent.v2_supported);
    assert(v2_agent.v2_hello_count == 1u);
    assert(!agent_light_v2_authoritative(&v2_agent));

    agent_v2_configuration(&v2_agent,
        4u,
        AGENT_LIGHT_FEATURE_SLOT_LIGHTS | AGENT_LIGHT_FEATURE_STATUS_BAR |
            AGENT_LIGHT_FEATURE_TASK_SWITCHING,
        9u, &v2_now);
    assert(v2_agent.v2_state.active_key_count == 4u);
    assert(v2_agent.v2_state.features ==
        (AGENT_LIGHT_FEATURE_SLOT_LIGHTS | AGENT_LIGHT_FEATURE_STATUS_BAR |
         AGENT_LIGHT_FEATURE_TASK_SWITCHING));
    assert(v2_agent.v2_state.brightness_level == 9u);

    /* Exercise the FULL duplicate-level escape and the case where the final
     * payload fragment equals its CRC commit code. */
    agent_v2_configuration(&v2_agent, 6u,
        AGENT_LIGHT_FEATURE_SLOT_LIGHTS | AGENT_LIGHT_FEATURE_STATUS_BAR |
            AGENT_LIGHT_FEATURE_TASK_SWITCHING,
        15u, &v2_now);
    const uint8_t v2_collision_states[NUPHYBAR_SLOT_COUNT] = {
        NUPHYBAR_UNASSIGNED, NUPHYBAR_UNASSIGNED, NUPHYBAR_UNASSIGNED,
        NUPHYBAR_UNASSIGNED, NUPHYBAR_UNASSIGNED, NUPHYBAR_THINKING,
    };
    agent_v2_snapshot(&v2_agent, v2_collision_states,
        AGENT_LIGHT_SELECTED_NONE, &v2_now);
    assert(v2_agent.v2_committed_snapshots == 1u);
    assert(v2_agent.v2_state.slots[5] == NUPHYBAR_THINKING);

    const uint8_t v2_initial_states[NUPHYBAR_SLOT_COUNT] = {
        NUPHYBAR_IDLE, NUPHYBAR_THINKING, NUPHYBAR_COMPLETE,
        NUPHYBAR_UNASSIGNED, NUPHYBAR_UNASSIGNED, NUPHYBAR_UNASSIGNED,
    };
    agent_v2_snapshot(&v2_agent, v2_initial_states, 2u, &v2_now);
    assert(agent_light_v2_authoritative(&v2_agent));
    assert(v2_agent.v2_committed_snapshots == 2u);
    assert(v2_agent.v2_state.selected_slot == 2u);
    assert(memcmp(v2_agent.v2_state.slots, v2_initial_states,
        sizeof(v2_initial_states)) == 0);
    assert(agent_light_v2_slot_controlled(&v2_agent, 0u));
    assert(!agent_light_v2_slot_controlled(&v2_agent, 3u));
    nuphybar_rgb_t v2_color;
    assert(agent_light_v2_key_color(&v2_agent, 2u, v2_now, &v2_color));
    assert(v2_color.green > v2_color.red);
    assert(!agent_light_v2_key_color(&v2_agent, 3u, v2_now, &v2_color));
    assert(agent_light_v2_status_color(&v2_agent, 0u, v2_now, &v2_color));
    assert(v2_color.green > v2_color.red);

    uint32_t v2_state_before_heartbeat = v2_agent.v2_state.last_update_ms;
    assert(!agent_light_tick(&v2_agent, v2_state_before_heartbeat + 5000u));
    assert(v2_agent.v2_state.slots[2] == NUPHYBAR_COMPLETE);

    /* The Complete task moved from slot 2 to slot 1. The old slot is made
     * idle in the same commit, so no stale green LED can remain behind. */
    const uint8_t v2_moved_states[NUPHYBAR_SLOT_COUNT] = {
        NUPHYBAR_IDLE, NUPHYBAR_COMPLETE, NUPHYBAR_IDLE,
        NUPHYBAR_UNASSIGNED, NUPHYBAR_UNASSIGNED, NUPHYBAR_UNASSIGNED,
    };
    agent_v2_snapshot(&v2_agent, v2_moved_states, 1u, &v2_now);
    assert(v2_agent.v2_committed_snapshots == 3u);
    assert(v2_agent.v2_state.slots[2] == NUPHYBAR_IDLE);
    assert(v2_agent.v2_state.slots[1] == NUPHYBAR_COMPLETE);
    assert(v2_agent.v2_state.selected_slot == 1u);
    assert(agent_light_v2_key_color(&v2_agent, 2u, v2_now, &v2_color));
    assert(v2_color.red == v2_color.green && v2_color.green == v2_color.blue);
    assert(agent_light_v2_key_color(&v2_agent, 1u, v2_now, &v2_color));
    assert(v2_color.green > v2_color.red);

    /* A CRC failure must not partially reorder or clear the previous state. */
    uint8_t v2_before_corrupt[NUPHYBAR_SLOT_COUNT];
    memcpy(v2_before_corrupt, v2_agent.v2_state.slots, sizeof(v2_before_corrupt));
    uint32_t v2_corrupt_payload = (uint32_t)7u << 18u;
    const uint8_t v2_corrupt_states[NUPHYBAR_SLOT_COUNT] = {
        NUPHYBAR_COMPLETE, NUPHYBAR_UNASSIGNED, NUPHYBAR_IDLE,
        NUPHYBAR_UNASSIGNED, NUPHYBAR_UNASSIGNED, NUPHYBAR_UNASSIGNED,
    };
    for (uint8_t slot = 0; slot < NUPHYBAR_SLOT_COUNT; slot++)
        v2_corrupt_payload |= (uint32_t)v2_corrupt_states[slot] << (slot * 3u);
    agent_v2_full_logical(&v2_agent, AGENT_WIRE_V2_VERSION_MARKER, &v2_now);
    agent_v2_full_logical(&v2_agent, AGENT_WIRE_V2_TYPE_SNAPSHOT, &v2_now);
    for (uint8_t fragment = 0; fragment < 3; fragment++)
        agent_v2_full_logical(&v2_agent,
            (uint8_t)((v2_corrupt_payload >> (fragment * 7u)) & 0x7Fu), &v2_now);
    agent_v2_full_logical(&v2_agent,
        (uint8_t)(AGENT_WIRE_V2_COMMIT_BASE |
            (agent_v2_crc4(2u, v2_corrupt_payload, 21u) ^ 1u)), &v2_now);
    assert(memcmp(v2_agent.v2_state.slots, v2_before_corrupt,
        sizeof(v2_before_corrupt)) == 0);
    assert(v2_agent.rejected_packets_by_reason[AGENT_REJECT_SNAPSHOT_CRC] > 0u);

    /* Configuration is sent before the snapshot. Shrinking the active prefix
     * clears an old out-of-range selection temporarily; the next snapshot can
     * then atomically install the new selected slot. */
    const uint8_t v2_selected_three_states[NUPHYBAR_SLOT_COUNT] = {
        NUPHYBAR_IDLE, NUPHYBAR_IDLE, NUPHYBAR_IDLE,
        NUPHYBAR_COMPLETE, NUPHYBAR_UNASSIGNED, NUPHYBAR_UNASSIGNED,
    };
    agent_v2_snapshot(&v2_agent, v2_selected_three_states, 3u, &v2_now);
    assert(v2_agent.v2_state.selected_slot == 3u);

    /* A receipt timeout can make the host renegotiate even though this state
     * committed successfully. HELLO must preserve the rendered snapshot and
     * selection-relative breathe phase until its replacement commits. */
    agent_light_v2_state_t v2_before_rehello = v2_agent.v2_state;
    uint32_t v2_hello_before = v2_agent.v2_hello_count;
    agent_v2_hello(&v2_agent, &v2_now);
    assert(v2_agent.v2_hello_count == v2_hello_before + 1u);
    assert(v2_agent.v2_supported);
    assert(agent_light_v2_authoritative(&v2_agent));
    assert(v2_agent.v2_state.synced);
    assert(v2_agent.v2_state.selected_slot == v2_before_rehello.selected_slot);
    assert(v2_agent.v2_state.active_key_count == v2_before_rehello.active_key_count);
    assert(v2_agent.v2_state.features == v2_before_rehello.features);
    assert(v2_agent.v2_state.brightness_level == v2_before_rehello.brightness_level);
    assert(memcmp(v2_agent.v2_state.slots, v2_before_rehello.slots,
        sizeof(v2_before_rehello.slots)) == 0);
    assert(v2_agent.v2_state.selection_transition.selected_started_ms ==
        v2_before_rehello.selection_transition.selected_started_ms);
    assert(v2_agent.v2_state.last_update_ms > v2_before_rehello.last_update_ms);

    agent_v2_configuration(&v2_agent, 2u,
        AGENT_LIGHT_FEATURE_SLOT_LIGHTS | AGENT_LIGHT_FEATURE_STATUS_BAR,
        15u, &v2_now);
    assert(v2_agent.v2_state.active_key_count == 2u);
    assert(v2_agent.v2_state.selected_slot == AGENT_LIGHT_SELECTED_NONE);
    const uint8_t v2_reconfigured_states[NUPHYBAR_SLOT_COUNT] = {
        NUPHYBAR_IDLE, NUPHYBAR_COMPLETE, NUPHYBAR_UNASSIGNED,
        NUPHYBAR_UNASSIGNED, NUPHYBAR_UNASSIGNED, NUPHYBAR_UNASSIGNED,
    };
    agent_v2_snapshot(&v2_agent, v2_reconfigured_states, 1u, &v2_now);
    assert(v2_agent.v2_state.selected_slot == 1u);
    assert(v2_agent.v2_state.features ==
        (AGENT_LIGHT_FEATURE_SLOT_LIGHTS | AGENT_LIGHT_FEATURE_STATUS_BAR));

    /* A one-slot state update is a true delta, including terminal state and
     * explicit unassignment. */
    agent_v2_delta(&v2_agent, 1u, NUPHYBAR_ERROR, &v2_now);
    assert(v2_agent.v2_committed_deltas == 1u);
    assert(v2_agent.v2_state.slots[1] == NUPHYBAR_ERROR);
    agent_v2_delta(&v2_agent, 1u, NUPHYBAR_UNASSIGNED, &v2_now);
    assert(v2_agent.v2_state.slots[1] == NUPHYBAR_UNASSIGNED);
    assert(v2_agent.v2_state.selected_slot == AGENT_LIGHT_SELECTED_NONE);
    assert(!agent_light_v2_slot_controlled(&v2_agent, 1u));

    uint32_t v2_before_heartbeat = v2_agent.v2_state.last_update_ms;
    agent_v2_full_logical(&v2_agent, AGENT_WIRE_V2_VERSION_MARKER, &v2_now);
    agent_v2_full_logical(&v2_agent, AGENT_WIRE_V2_TYPE_HEARTBEAT, &v2_now);
    assert(v2_agent.v2_state.last_update_ms > v2_before_heartbeat);
    uint32_t v2_lease_anchor = v2_agent.v2_state.last_update_ms;
    assert(!agent_light_tick(&v2_agent,
        v2_lease_anchor + AGENT_WIRE_V2_STATE_TTL_MS - 1u));
    assert(agent_light_v2_authoritative(&v2_agent));
    assert(agent_light_tick(&v2_agent,
        v2_lease_anchor + AGENT_WIRE_V2_STATE_TTL_MS));
    assert(!agent_light_v2_authoritative(&v2_agent));
    agent_v2_full_logical(&v2_agent, AGENT_WIRE_V2_VERSION_MARKER, &v2_now);
    agent_v2_full_logical(&v2_agent, AGENT_WIRE_V2_TYPE_RELEASE, &v2_now);
    assert(!v2_agent.v2_supported);

    /* After a qualified LONG WAKE, both capability autodetection branches
     * accept the reserved v2 marker, so the first v2 HELLO works even before
     * legacy metadata is observed. */
    agent_light_transport_t auto_full_v2;
    agent_light_transport_init(&auto_full_v2, AGENT_WIRE_AUTO);
    uint32_t auto_full_now = 100;
    agent_long_wake(&auto_full_v2, &auto_full_now);
    agent_v2_hello(&auto_full_v2, &auto_full_now);
    assert(auto_full_v2.capability == AGENT_WIRE_FULL_8BIT);
    assert(auto_full_v2.v2_supported);

    agent_light_transport_t auto_safe_v2;
    agent_light_transport_init(&auto_safe_v2, AGENT_WIRE_AUTO);
    uint8_t auto_safe_v2_phase = 0;
    uint32_t auto_safe_v2_now = 100;
    agent_long_wake(&auto_safe_v2, &auto_safe_v2_now);
    agent_safe_logical(&auto_safe_v2, AGENT_WIRE_V2_VERSION_MARKER,
        &auto_safe_v2_phase, &auto_safe_v2_now);
    agent_safe_logical(&auto_safe_v2, AGENT_WIRE_V2_TYPE_HELLO,
        &auto_safe_v2_phase, &auto_safe_v2_now);
    assert(auto_safe_v2.capability == AGENT_WIRE_SAFE_5BIT);
    assert(auto_safe_v2.v2_supported);

    agent_light_transport_t safe_v2;
    agent_light_transport_init(&safe_v2, AGENT_WIRE_SAFE_5BIT);
    uint8_t safe_v2_phase = 0;
    uint32_t safe_v2_now = 100;
    agent_safe_logical(&safe_v2, AGENT_WIRE_V2_VERSION_MARKER,
        &safe_v2_phase, &safe_v2_now);
    agent_safe_logical(&safe_v2, AGENT_WIRE_V2_TYPE_HELLO,
        &safe_v2_phase, &safe_v2_now);
    assert(safe_v2.v2_supported);
    uint32_t safe_v2_config_payload = 3u | (7u << 3u) | (12u << 6u);
    agent_safe_logical(&safe_v2, AGENT_WIRE_V2_VERSION_MARKER,
        &safe_v2_phase, &safe_v2_now);
    agent_safe_logical(&safe_v2, AGENT_WIRE_V2_TYPE_CONFIGURATION,
        &safe_v2_phase, &safe_v2_now);
    agent_safe_logical(&safe_v2, (uint8_t)safe_v2_config_payload,
        &safe_v2_phase, &safe_v2_now);
    agent_safe_logical(&safe_v2, (uint8_t)(safe_v2_config_payload >> 7u),
        &safe_v2_phase, &safe_v2_now);
    agent_safe_logical(&safe_v2,
        (uint8_t)(AGENT_WIRE_V2_COMMIT_BASE |
            agent_v2_crc4(4u, safe_v2_config_payload, 10u)),
        &safe_v2_phase, &safe_v2_now);
    const uint8_t safe_v2_states[NUPHYBAR_SLOT_COUNT] = {
        NUPHYBAR_IDLE, NUPHYBAR_COMPLETE, NUPHYBAR_UNASSIGNED,
        NUPHYBAR_UNASSIGNED, NUPHYBAR_UNASSIGNED, NUPHYBAR_UNASSIGNED,
    };
    uint32_t safe_v2_snapshot_payload = 1u << 18u;
    for (uint8_t slot = 0; slot < NUPHYBAR_SLOT_COUNT; slot++)
        safe_v2_snapshot_payload |= (uint32_t)safe_v2_states[slot] << (slot * 3u);
    agent_safe_logical(&safe_v2, AGENT_WIRE_V2_VERSION_MARKER,
        &safe_v2_phase, &safe_v2_now);
    agent_safe_logical(&safe_v2, AGENT_WIRE_V2_TYPE_SNAPSHOT,
        &safe_v2_phase, &safe_v2_now);
    for (uint8_t fragment = 0; fragment < 3; fragment++)
        agent_safe_logical(&safe_v2,
            (uint8_t)(safe_v2_snapshot_payload >> (fragment * 7u)),
            &safe_v2_phase, &safe_v2_now);
    agent_safe_logical(&safe_v2,
        (uint8_t)(AGENT_WIRE_V2_COMMIT_BASE |
            agent_v2_crc4(2u, safe_v2_snapshot_payload, 21u)),
        &safe_v2_phase, &safe_v2_now);
    assert(agent_light_v2_authoritative(&safe_v2));
    assert(safe_v2.v2_state.selected_slot == 1u);
    agent_safe_logical(&safe_v2, AGENT_WIRE_V2_VERSION_MARKER,
        &safe_v2_phase, &safe_v2_now);
    agent_safe_logical(&safe_v2, AGENT_WIRE_V2_TYPE_DELTA,
        &safe_v2_phase, &safe_v2_now);
    agent_safe_logical(&safe_v2, 1u | (NUPHYBAR_ERROR << 3u),
        &safe_v2_phase, &safe_v2_now);
    uint32_t safe_v2_delta_payload = 1u | (NUPHYBAR_ERROR << 3u);
    agent_safe_logical(&safe_v2,
        (uint8_t)(AGENT_WIRE_V2_COMMIT_BASE |
            agent_v2_crc4(3u, safe_v2_delta_payload, 6u)),
        &safe_v2_phase, &safe_v2_now);
    assert(safe_v2.v2_state.slots[1] == NUPHYBAR_ERROR);

    nuphybar_state_t state;
    nuphybar_state_init(&state);
    assert(state.mode == NUPHYBAR_ORDINARY);

    nuphybar_ble_receiver_t ble;
    nuphybar_ble_init(&ble);
    uint32_t ble_now = 100;
    assert(nuphybar_ble_poll_interval(&ble, ble_now) == 200);
    nuphybar_ble_observe(&ble, &state, raw_symbol(0), ble_now);
    ble_now += 240;
    nuphybar_ble_observe(&ble, &state, raw_symbol(3), ble_now);
    assert(nuphybar_ble_poll_interval(&ble, ble_now) == 30);
    assert(nuphybar_ble_poll_interval(&ble, ble_now + 6000) == 200);
    uint8_t compact[5];
    uint8_t configuration[] = {
        (uint8_t)((1 << 4) | (NUPHYBAR_VERSION << 2) | 1), 90, 0
    };
    configuration[2] = nuphybar_crc8(configuration, 2);
    ble_frame(&ble, &state, configuration, sizeof(configuration), &ble_now);
    assert(ble.trigger_position == 90);
    assert(ble.task_switching);
    assert(ble.brightness_level == 15);

    uint8_t brightness_configuration[] = {
        (uint8_t)((2 << 4) | (NUPHYBAR_VERSION << 2) | 3), 90, 9, 0
    };
    brightness_configuration[3] = nuphybar_crc8(brightness_configuration, 3);
    ble_frame(&ble, &state, brightness_configuration,
              sizeof(brightness_configuration), &ble_now);
    assert(ble.trigger_position == 90);
    assert(ble.brightness_level == 9);

    uint8_t restore_configuration[] = {
        (uint8_t)((3 << 4) | (NUPHYBAR_VERSION << 2) | 1), 90, 0
    };
    restore_configuration[2] = nuphybar_crc8(restore_configuration, 2);
    ble_frame(&ble, &state, restore_configuration,
              sizeof(restore_configuration), &ble_now);
    assert(ble.trigger_position == 90);
    assert(ble.brightness_level == 15);

    uint8_t compact_length = compact_snapshot(compact, 4);
    ble_frame(&ble, &state, compact, compact_length, &ble_now);
    assert(state.mode == NUPHYBAR_ACTIVE);
    assert(state.features & NUPHYBAR_FEATURE_SLOT_LIGHTS);
    assert(state.features & NUPHYBAR_FEATURE_STATUS_BAR);
    assert(state.features & NUPHYBAR_FEATURE_TASK_SWITCHING);
    assert(state.trigger_position == 90);
    assert(state.selected_slot == 2);
    assert(state.aggregate_state == NUPHYBAR_ERROR);
    assert(state.brightness_level == 15);
    assert(ble.compact_authoritative);

    /* A zero-brightness configuration without a legacy trigger must use the
     * dedicated 0xFE marker; 0xFF is reserved for "no trigger" and would
     * otherwise be decoded as full brightness. */
    uint8_t off_brightness_configuration[] = {
        (uint8_t)((10 << 4) | (NUPHYBAR_VERSION << 2) | 3), 0xFF, 0, 0
    };
    off_brightness_configuration[3] = nuphybar_crc8(
        off_brightness_configuration, 3);
    ble_frame(&ble, &state, off_brightness_configuration,
              sizeof(off_brightness_configuration), &ble_now);
    compact_snapshot(compact, 11);
    ble_frame(&ble, &state, compact, compact_length, &ble_now);
    assert(state.brightness_level == 0);

    uint8_t restore_brightness_configuration[] = {
        (uint8_t)((12 << 4) | (NUPHYBAR_VERSION << 2) | 1), 90, 0
    };
    restore_brightness_configuration[2] = nuphybar_crc8(
        restore_brightness_configuration, 2);
    ble_frame(&ble, &state, restore_brightness_configuration,
              sizeof(restore_brightness_configuration), &ble_now);
    compact_snapshot(compact, 13);
    ble_frame(&ble, &state, compact, compact_length, &ble_now);
    assert(state.brightness_level == 15);

    /* BLE snapshots are the authoritative six-state compatibility path.
     * Complete is a state (not a one-second event), and a reordered task must
     * clear the old physical slot in the same atomic commit. */
    const uint8_t complete_states[NUPHYBAR_SLOT_COUNT] = {
        NUPHYBAR_COMPLETE, NUPHYBAR_IDLE, NUPHYBAR_UNASSIGNED,
        NUPHYBAR_UNASSIGNED, NUPHYBAR_UNASSIGNED, NUPHYBAR_UNASSIGNED,
    };
    const uint8_t moved_complete_states[NUPHYBAR_SLOT_COUNT] = {
        NUPHYBAR_IDLE, NUPHYBAR_UNASSIGNED, NUPHYBAR_COMPLETE,
        NUPHYBAR_UNASSIGNED, NUPHYBAR_UNASSIGNED, NUPHYBAR_UNASSIGNED,
    };
    const uint8_t cleared_complete_states[NUPHYBAR_SLOT_COUNT] = {
        NUPHYBAR_IDLE, NUPHYBAR_IDLE, NUPHYBAR_UNASSIGNED,
        NUPHYBAR_UNASSIGNED, NUPHYBAR_UNASSIGNED, NUPHYBAR_UNASSIGNED,
    };
    nuphybar_rgb_t ble_color;
    uint8_t complete_frame[5];
    compact_snapshot_with_states(complete_frame, 7, complete_states, 0);
    ble_frame(&ble, &state, complete_frame, sizeof(complete_frame), &ble_now);
    assert(state.slots[0] == NUPHYBAR_COMPLETE);
    assert(nuphybar_slot_color(&state, 0, ble_now, &ble_color));
    assert(ble_color.green > ble_color.red);
    uint32_t complete_deadline = state.lease_deadline;
    /* A marker-only heartbeat arriving after the old lease deadline renews
     * the lease without changing the committed six-state snapshot. */
    uint32_t heartbeat_now = complete_deadline + 1u;
    ble_frame(&ble, &state, NULL, 0, &heartbeat_now);
    heartbeat_now += 221u;
    nuphybar_ble_tick(&ble, &state, heartbeat_now);
    assert(state.slots[0] == NUPHYBAR_COMPLETE);
    assert(state.lease_deadline > complete_deadline);

    compact_snapshot_with_states(complete_frame, 8, moved_complete_states, 2);
    ble_frame(&ble, &state, complete_frame, sizeof(complete_frame), &ble_now);
    assert(state.slots[0] == NUPHYBAR_IDLE);
    assert(state.slots[2] == NUPHYBAR_COMPLETE);
    assert(nuphybar_slot_color(&state, 0, ble_now, &ble_color));
    assert(ble_color.red == ble_color.green && ble_color.green == ble_color.blue);
    assert(nuphybar_slot_color(&state, 2, ble_now, &ble_color));
    assert(ble_color.green > ble_color.red);

    compact_snapshot_with_states(complete_frame, 9, cleared_complete_states, 0xFF);
    ble_frame(&ble, &state, complete_frame, sizeof(complete_frame), &ble_now);
    assert(state.slots[2] == NUPHYBAR_UNASSIGNED);
    assert(!nuphybar_slot_color(&state, 2, ble_now, &ble_color));

    /* A fresh BLE receiver/session accepts the new sequence and restores the
     * persistent Complete state after the old session was explicitly cleared. */
    nuphybar_fail_open(&state);
    nuphybar_ble_init(&ble);
    compact_snapshot_with_states(complete_frame, 1, complete_states, 0);
    ble_frame(&ble, &state, complete_frame, sizeof(complete_frame), &ble_now);
    assert(state.mode == NUPHYBAR_ACTIVE);
    assert(state.slots[0] == NUPHYBAR_COMPLETE);

    uint32_t old_deadline = state.lease_deadline;
    static const uint8_t heartbeat[] = {0, 3, 0, 3, 1, 2};
    for (uint8_t i = 0; i < sizeof(heartbeat); i++) {
        ble_now += i < 2 ? 240 : 45;
        nuphybar_ble_observe(&ble, &state, raw_symbol(heartbeat[i]), ble_now);
    }
    ble_now += 221;
    nuphybar_ble_tick(&ble, &state, ble_now);
    assert(state.lease_deadline > old_deadline);

    compact_snapshot(compact, 5);
    compact[4] ^= 1;
    uint32_t generation_before_corruption = state.generation;
    uint32_t deadline_before_corruption = state.lease_deadline;
    ble_frame(&ble, &state, compact, compact_length, &ble_now);
    assert(state.mode == NUPHYBAR_ACTIVE);
    assert(state.generation == generation_before_corruption);
    assert(state.lease_deadline == deadline_before_corruption);

    compact_snapshot(compact, 6);
    ble_frame(&ble, &state, compact, compact_length, &ble_now);
    assert(state.mode == NUPHYBAR_ACTIVE);
    uint8_t disable[] = {
        (uint8_t)((7 << 4) | (NUPHYBAR_VERSION << 2) | 2), 0
    };
    disable[1] = nuphybar_crc8(disable, 1);
    ble_frame(&ble, &state, disable, sizeof(disable), &ble_now);
    assert(state.mode == NUPHYBAR_ORDINARY);
    assert(!ble.compact_authoritative);

    /* Start the USB protocol assertions in a fresh generation domain; BLE
     * snapshots intentionally allocate their own monotonically increasing
     * firmware generations. */
    state.has_generation = false;
    state.generation = 0;

    uint8_t packet[NUPHYBAR_PACKET_SIZE];
    uint8_t acknowledgment[NUPHYBAR_PACKET_SIZE];
    snapshot(packet, 7);
    assert(nuphybar_receive(&state, packet, 1000, acknowledgment) ==
           NUPHYBAR_PACKET_ACCEPTED);
    assert(state.mode == NUPHYBAR_ACTIVE);
    assert(state.generation == 7);
    assert(state.trigger_position == 90);
    assert(state.brightness_level == 15);
    assert(acknowledgment[2] == 4);
    assert(acknowledgment[15] == nuphybar_crc8(acknowledgment, 15));

    nuphybar_state_t invalid_selected_state;
    nuphybar_state_init(&invalid_selected_state);
    uint8_t invalid_selected_packet[NUPHYBAR_PACKET_SIZE];
    snapshot(invalid_selected_packet, 1);
    invalid_selected_packet[8] = 5; /* slot 6 is unassigned in snapshot() */
    invalid_selected_packet[15] = nuphybar_crc8(invalid_selected_packet, 15);
    assert(nuphybar_receive(
        &invalid_selected_state, invalid_selected_packet, 1000, acknowledgment) ==
        NUPHYBAR_PACKET_INVALID);
    assert(invalid_selected_state.mode == NUPHYBAR_ORDINARY);

    /* A selected slot outside the controlled prefix must fail closed even if
     * the packed six-state payload still marks that slot as assigned. */
    nuphybar_state_init(&invalid_selected_state);
    snapshot(invalid_selected_packet, 1);
    invalid_selected_packet[8] = 4; /* assigned error slot, but outside prefix */
    invalid_selected_packet[14] = 0x72; /* active prefix is slots 0...2 */
    invalid_selected_packet[15] = nuphybar_crc8(invalid_selected_packet, 15);
    assert(nuphybar_receive(
        &invalid_selected_state, invalid_selected_packet, 1000, acknowledgment) ==
        NUPHYBAR_PACKET_INVALID);
    assert(invalid_selected_state.mode == NUPHYBAR_ORDINARY);

    /* 0xC0 is the legacy zero-brightness encoding for trigger position 64.
     * It must not be mistaken for the new active-prefix marker. */
    nuphybar_state_t legacy_dimmed_state;
    nuphybar_state_init(&legacy_dimmed_state);
    uint8_t legacy_dimmed_packet[NUPHYBAR_PACKET_SIZE];
    snapshot(legacy_dimmed_packet, 1);
    legacy_dimmed_packet[14] = 0xC0;
    legacy_dimmed_packet[15] = nuphybar_crc8(legacy_dimmed_packet, 15);
    assert(nuphybar_receive(
        &legacy_dimmed_state, legacy_dimmed_packet, 1000, acknowledgment) ==
        NUPHYBAR_PACKET_ACCEPTED);
    assert(legacy_dimmed_state.active_key_count == NUPHYBAR_SLOT_COUNT);
    assert(legacy_dimmed_state.trigger_position == 64);
    assert(legacy_dimmed_state.brightness_level == 0);

    nuphybar_rgb_t color;
    assert(nuphybar_slot_color(&state, 0, 1000, &color));
    assert(color.red > 0 && color.green > 0 && color.blue > 0);
    assert(!nuphybar_slot_color(&state, 5, 1000, &color));
    assert(nuphybar_status_color(&state, 0, 1000, &color));
    assert(color.red > 0 && color.blue > 0);
    nuphybar_rgb_t stock_dimmed = color;
    nuphybar_apply_stock_side_brightness(&stock_dimmed, 0);
    assert(stock_dimmed.red == 0 && stock_dimmed.green == 0 && stock_dimmed.blue == 0);
    stock_dimmed = color;
    nuphybar_apply_stock_side_brightness(&stock_dimmed, 144);
    assert((unsigned)stock_dimmed.red + stock_dimmed.green + stock_dimmed.blue <
           (unsigned)color.red + color.green + color.blue);
    stock_dimmed = color;
    nuphybar_apply_stock_side_brightness(&stock_dimmed, 255);
    assert(stock_dimmed.red == color.red && stock_dimmed.green == color.green &&
           stock_dimmed.blue == color.blue);
    assert(nuphybar_battery_segments(0) == 0);
    assert(nuphybar_battery_segments(1) == 1);
    assert(nuphybar_battery_segments(20) == 1);
    assert(nuphybar_battery_segments(21) == 2);
    assert(nuphybar_battery_segments(80) == 4);
    assert(nuphybar_battery_segments(100) == 5);
    assert(nuphybar_battery_segments(0xff) == 5);
    nuphybar_rgb_t full_status;
    assert(nuphybar_status_color(&state, 0, 1050, &full_status));

    snapshot(packet, 8);
    packet[3] |= (uint8_t)(8u << 4);
    packet[14] = 0x72; /* new long-press mode, controlled prefix 1...3 */
    packet[15] = nuphybar_crc8(packet, 15);
    assert(nuphybar_receive(&state, packet, 1050, acknowledgment) ==
           NUPHYBAR_PACKET_ACCEPTED);
    assert(state.brightness_level == 8);
    assert(state.active_key_count == 3);
    assert(state.trigger_position == 0xFF);
    assert(nuphybar_slot_color(&state, 0, 1050, &color));
    assert(color.red < 48 && color.green < 48 && color.blue < 48);
    /* Assigned payload values beyond the configured prefix must not regain
     * control merely because a malformed/legacy sender left them populated. */
    assert(!nuphybar_slot_color(&state, 3, 1050, &color));
    assert(nuphybar_status_color(&state, 0, 1050, &color));
    assert(color.red == full_status.red && color.green == full_status.green &&
           color.blue == full_status.blue);

    assert(nuphybar_receive(&state, packet, 1100, acknowledgment) ==
           NUPHYBAR_PACKET_IGNORED);
    packet[15] ^= 1;
    assert(nuphybar_receive(&state, packet, 1200, acknowledgment) ==
           NUPHYBAR_PACKET_INVALID);
    assert(state.mode == NUPHYBAR_ORDINARY);

    snapshot(packet, 9);
    assert(nuphybar_receive(&state, packet, 2000, acknowledgment) ==
           NUPHYBAR_PACKET_ACCEPTED);
    assert(!nuphybar_tick(&state, 6999));
    assert(nuphybar_tick(&state, 7000));
    assert(state.mode == NUPHYBAR_ORDINARY);

    snapshot(packet, 10);
    assert(nuphybar_receive(&state, packet, 8000, acknowledgment) ==
           NUPHYBAR_PACKET_ACCEPTED);
    memset(packet, 0, sizeof(packet));
    packet[0] = 0xA5;
    packet[1] = NUPHYBAR_VERSION;
    packet[2] = 3;
    set_u32(&packet[4], 11);
    packet[8] = 0xFF;
    packet[13] = 5;
    packet[14] = 0xFF;
    packet[15] = nuphybar_crc8(packet, 15);
    assert(nuphybar_receive(&state, packet, 8100, acknowledgment) ==
           NUPHYBAR_PACKET_ACCEPTED);
    assert(state.mode == NUPHYBAR_ORDINARY);

    snapshot(packet, 12);
    packet[14] = (uint8_t)(90u | 0x80u);
    packet[15] = nuphybar_crc8(packet, 15);
    assert(nuphybar_receive(&state, packet, 8200, acknowledgment) ==
           NUPHYBAR_PACKET_ACCEPTED);
    assert(state.brightness_level == 0);
    assert(nuphybar_slot_color(&state, 0, 8200, &color));
    assert(color.red == 0 && color.green == 0 && color.blue == 0);
    assert(nuphybar_status_color(&state, 0, 8200, &color));
    assert(color.red > 0 || color.green > 0 || color.blue > 0);

    puts("enhanced protocol tests passed");
    return 0;
}
