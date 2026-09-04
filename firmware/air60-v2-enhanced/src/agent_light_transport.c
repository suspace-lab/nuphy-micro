/* SPDX-License-Identifier: GPL-2.0-or-later */
#include "agent_light_transport.h"

#include <string.h>

#ifdef CONSOLE_ENABLE
#    include "print.h"
#    define AGENT_WIRE_LOG(...) uprintf(__VA_ARGS__)
#else
#    define AGENT_WIRE_LOG(...) ((void)0)
#endif

#define AGENT_CONTROL_HEARTBEAT 80u
#define AGENT_CONTROL_RELEASE 81u
#define AGENT_CONTROL_RESYNC 82u
#define AGENT_CONTROL_HEARTBEAT_ALT_1 83u
#define AGENT_CONTROL_HEARTBEAT_ALT_2 84u
#define AGENT_CONTROL_METADATA_A 85u
#define AGENT_CONTROL_METADATA_B 86u
#if NUPHYBAR_DIAGNOSTICS_ENABLE
#    define AGENT_CONTROL_DIAGNOSTIC_REQUEST 87u
#endif
#define AGENT_SNAPSHOT_START 96u
#define AGENT_SNAPSHOT_START_LAST 111u
#define AGENT_FULL_PART_TIMEOUT_MS 250u
#define AGENT_SAFE_PART_TIMEOUT_MS 1000u
#if NUPHYBAR_DIAGNOSTICS_ENABLE
#    define AGENT_DIAGNOSTIC_MODE_TTL_MS 60000u
#endif
#define AGENT_FAST_POLL_MS 25u
#define AGENT_NORMAL_POLL_MS 200u

static uint16_t next_firmware_boot_id;
static nuphybar_rgb_t v2_state_color(uint8_t state);
static void v2_apply_brightness(
    const agent_light_v2_state_t *state,
    nuphybar_rgb_t *color);

static bool deadline_reached(uint32_t now, uint32_t deadline) {
    return (int32_t)(now - deadline) >= 0;
}

static uint8_t triangle(uint32_t now, uint16_t period, uint8_t minimum) {
    uint16_t phase = (uint16_t)(now % period);
    uint16_t half = period / 2u;
    uint16_t rise = phase <= half ? phase : (uint16_t)(period - phase);
    return (uint8_t)(minimum + ((uint16_t)(255u - minimum) * rise) / half);
}

static uint8_t full_logical(uint8_t raw) {
    return (raw & 1u) | ((raw >> 1) & 0x7eu);
}

static uint8_t safe_symbol(uint8_t raw) {
    return (raw & 1u) | ((raw >> 1) & 0x0eu);
}

uint8_t agent_light_snapshot_crc4(uint32_t packed) {
    uint8_t crc = 0x0a;
    for (uint8_t shift = 0; shift <= 16; shift += 4)
        crc ^= (uint8_t)((packed >> shift) & 0x0f);
    return crc & 0x0f;
}

static uint16_t v2_crc16(const uint8_t *bytes, uint8_t length) {
    uint16_t crc = 0xffffu;
    for (uint8_t index = 0; index < length; index++) {
        crc ^= (uint16_t)bytes[index] << 8;
        for (uint8_t bit = 0; bit < 8; bit++)
            crc = (crc & 0x8000u) ? (uint16_t)((crc << 1) ^ 0x1021u)
                                   : (uint16_t)(crc << 1);
    }
    return crc;
}

uint16_t agent_light_v2_configuration_digest(
    const agent_light_v2_state_t *state) {
    const uint8_t bytes[4] = {
        AGENT_WIRE_V2_VERSION,
        state->active_key_count,
        (uint8_t)(state->features & 0x07u),
        (uint8_t)(state->brightness_level & 0x0fu),
    };
    return v2_crc16(bytes, sizeof(bytes));
}

uint16_t agent_light_v2_state_digest(
    const agent_light_v2_state_t *state) {
    uint8_t bytes[12] = {
        AGENT_WIRE_V2_VERSION,
        state->active_key_count,
        (uint8_t)(state->features & 0x07u),
        (uint8_t)(state->brightness_level & 0x0fu),
        state->selected_slot,
        state->synced ? 1u : 0u,
    };
    memcpy(&bytes[6], state->slots, NUPHYBAR_SLOT_COUNT);
    return v2_crc16(bytes, sizeof(bytes));
}

static void clear_state(agent_light_state_t *state) {
    memset(state, 0, sizeof(*state));
    /* Metadata is the authority for the takeover prefix. Starting with six
     * made a successfully decoded snapshot temporarily take over keys 4...6
     * whenever the preceding metadata packet was lost. Fail closed until a
     * complete metadata packet explicitly enables the requested range. */
    state->active_key_count = 0;
    state->features = 0;
    state->selected_key = AGENT_LIGHT_SELECTED_NONE;
    nuphybar_selection_transition_reset(&state->selection_transition);
}

static void clear_v2_state(agent_light_v2_state_t *state) {
    memset(state, 0, sizeof(*state));
    memset(state->slots, NUPHYBAR_UNASSIGNED, sizeof(state->slots));
    state->selected_slot = AGENT_LIGHT_SELECTED_NONE;
    state->brightness_level = 15;
    nuphybar_selection_transition_reset(&state->selection_transition);
}

void agent_light_transport_init(
    agent_light_transport_t *transport,
    agent_wire_capability_t capability) {
    memset(transport, 0, sizeof(*transport));
    transport->capability = capability;
    transport->firmware_boot_id = ++next_firmware_boot_id;
    agent_wire_v3_init(&transport->v3);
    clear_state(&transport->state);
    clear_v2_state(&transport->v2_state);
#if NUPHYBAR_DIAGNOSTICS_ENABLE
    transport->diagnostic_retain_expired_event_slot = AGENT_LIGHT_SELECTED_NONE;
    transport->diagnostic_renderer_wrong_color_slot = AGENT_LIGHT_SELECTED_NONE;
#endif
}

static void reset_decoder(agent_light_transport_t *transport, const char *reason) {
    transport->v3.pending = false;
    (void)reason;
    transport->snapshot_pending = false;
    transport->snapshot_fragment = 0;
    transport->metadata_step = 0;
    transport->safe_chunk_count = 0;
    transport->safe_sync_count = 0;
    transport->has_safe_symbol = false;
    transport->has_full_logical = false;
    transport->v2_frame_pending = false;
    transport->v2_frame_kind = 0;
    transport->v2_fragment_count = 0;
    transport->v2_expected_fragments = 0;
    transport->v2_pending_payload = 0;
    transport->v2_pending_bit_count = 0;
#if NUPHYBAR_DIAGNOSTICS_ENABLE
    transport->diagnostic_step = 0;
#endif
    AGENT_WIRE_LOG("agentdiag v=1 boot=%u capture=%u stage=parser action=reset reason=%s\n",
        transport->firmware_boot_id, transport->diagnostic_capture_id, reason);
}

void agent_light_release(agent_light_transport_t *transport) {
    agent_wire_v3_init(&transport->v3);
    clear_state(&transport->state);
    clear_v2_state(&transport->v2_state);
    transport->v2_supported = false;
    transport->v2_authoritative = false;
    reset_decoder(transport, "release");
}

static void renew_wire(agent_light_transport_t *transport, uint32_t now) {
    if (!transport->wire_fast)
        AGENT_WIRE_LOG("agentdiag v=1 boot=%u capture=%u stage=wire action=fast reason=valid-packet tick=%lu\n",
            transport->firmware_boot_id, transport->diagnostic_capture_id, (unsigned long)now);
    transport->wire_fast = true;
    transport->wire_fast_deadline = now + AGENT_WIRE_FAST_TTL_MS;
}

static void renew_state(agent_light_transport_t *transport, uint32_t now) {
    transport->state.last_update_ms = now;
}

static uint32_t part_timeout_ms(const agent_light_transport_t *transport) {
    return transport->capability == AGENT_WIRE_SAFE_5BIT
        ? AGENT_SAFE_PART_TIMEOUT_MS : AGENT_FULL_PART_TIMEOUT_MS;
}

static void reject_packet(
    agent_light_transport_t *transport,
    agent_reject_reason_t reason) {
    transport->rejected_packets++;
    transport->rejected_packets_by_reason[reason]++;
    transport->last_reject_reason = reason;
    transport->has_last_reject_reason = true;
}

static void record_commit(
    agent_light_transport_t *transport,
    uint32_t now,
    agent_commit_kind_t kind) {
    transport->commit_sequence++;
    transport->last_commit_tick = now;
    transport->last_commit_kind = kind;
}

static void commit_snapshot(agent_light_transport_t *transport, uint32_t now) {
    if (agent_light_snapshot_crc4(transport->pending_snapshot) != transport->snapshot_crc) {
        reject_packet(transport, AGENT_REJECT_SNAPSHOT_CRC);
        transport->snapshot_pending = false;
        return;
    }
    agent_light_state_t candidate = transport->state;
    for (uint8_t key = 0; key < AGENT_LIGHT_KEY_COUNT; key++) {
        candidate.keys[key] = (agent_state_t)((transport->pending_snapshot >> (key * 2u)) & 3u);
        candidate.events[key].active = false;
    }
    candidate.synced = true;
    candidate.last_update_ms = now;
    transport->state = candidate;
    transport->snapshot_pending = false;
    transport->accepted_packets++;
    transport->committed_snapshots++;
    record_commit(transport, now, AGENT_COMMIT_SNAPSHOT);
    renew_wire(transport, now);
    AGENT_WIRE_LOG("agentdiag v=1 boot=%u capture=%u stage=commit seq=%lu kind=snapshot tick=%lu\n",
        transport->firmware_boot_id, transport->diagnostic_capture_id,
        (unsigned long)transport->commit_sequence, (unsigned long)now);
}

static uint8_t v2_crc4(uint8_t frame_kind, uint32_t payload, uint8_t bit_count) {
    uint8_t crc = (uint8_t)(0x0Au ^ frame_kind);
    for (uint8_t shift = 0; shift < bit_count; shift += 4u)
        crc ^= (uint8_t)((payload >> shift) & 0x0Fu);
    return crc & 0x0Fu;
}

static bool v2_is_commit(uint8_t logical) {
    return logical >= AGENT_WIRE_V2_RESERVED_FIRST &&
        logical <= AGENT_WIRE_V2_RESERVED_LAST;
}

static void reset_v2_frame(agent_light_transport_t *transport) {
    transport->v2_frame_pending = false;
    transport->v2_frame_kind = 0;
    transport->v2_fragment_count = 0;
    transport->v2_expected_fragments = 0;
    transport->v2_pending_payload = 0;
    transport->v2_pending_bit_count = 0;
    transport->v2_frame_deadline = 0;
}

static bool v2_commit_frame(
    agent_light_transport_t *transport,
    uint8_t commit,
    uint32_t now) {
    uint8_t kind = transport->v2_frame_kind;
    uint8_t expected_crc = (uint8_t)(commit & 0x0Fu);
    if (!v2_is_commit(commit) ||
        expected_crc != v2_crc4(
            kind, transport->v2_pending_payload, transport->v2_pending_bit_count)) {
        reset_v2_frame(transport);
        reject_packet(transport, AGENT_REJECT_SNAPSHOT_CRC);
        return false;
    }

    if (!transport->v2_supported) {
        reset_v2_frame(transport);
        reject_packet(transport, AGENT_REJECT_EXPIRED_STATE);
        return false;
    }

    if (kind == 2u) { /* SNAPSHOT: six 3-bit states plus selected (3 bits). */
        if (transport->v2_state.active_key_count == 0 ||
            transport->v2_state.active_key_count > NUPHYBAR_SLOT_COUNT) {
            reset_v2_frame(transport);
            reject_packet(transport, AGENT_REJECT_METADATA_RANGE);
            return false;
        }
        agent_light_v2_state_t candidate = transport->v2_state;
        for (uint8_t slot = 0; slot < NUPHYBAR_SLOT_COUNT; slot++) {
            uint8_t state = (uint8_t)((transport->v2_pending_payload >> (slot * 3u)) & 7u);
            if (state > NUPHYBAR_ERROR) {
                reset_v2_frame(transport);
                reject_packet(transport, AGENT_REJECT_SNAPSHOT_ORDER);
                return false;
            }
            candidate.slots[slot] = state;
        }
        uint8_t selected = (uint8_t)((transport->v2_pending_payload >> 18u) & 7u);
        if (selected != 7u &&
            (selected >= NUPHYBAR_SLOT_COUNT ||
             selected >= candidate.active_key_count ||
             candidate.slots[selected] == NUPHYBAR_UNASSIGNED)) {
            reset_v2_frame(transport);
            reject_packet(transport, AGENT_REJECT_METADATA_RANGE);
            return false;
        }
        uint8_t next_selected = selected == 7u
            ? AGENT_LIGHT_SELECTED_NONE : selected;
        nuphybar_selection_transition_update(
            &candidate.selection_transition,
            candidate.selected_slot,
            next_selected,
            now);
        candidate.selected_slot = next_selected;
        candidate.synced = true;
        candidate.last_update_ms = now;
        transport->v2_state = candidate;
        transport->v2_authoritative = true;
        /* Once a versioned six-state snapshot commits, an older four-state
         * overlay must not be able to paint a stale Complete/Error value. */
        clear_state(&transport->state);
        reset_v2_frame(transport);
        transport->accepted_packets++;
        transport->v2_committed_snapshots++;
        record_commit(transport, now, AGENT_COMMIT_V2_SNAPSHOT);
        renew_wire(transport, now);
        return true;
    }

    if (kind == 3u) { /* DELTA: slot (3 bits) + six-state value (3 bits). */
        if (!transport->v2_state.synced) {
            reset_v2_frame(transport);
            reject_packet(transport, AGENT_REJECT_EXPIRED_STATE);
            return false;
        }
        uint8_t slot = (uint8_t)(transport->v2_pending_payload & 7u);
        uint8_t state = (uint8_t)((transport->v2_pending_payload >> 3u) & 7u);
        if (slot >= NUPHYBAR_SLOT_COUNT || state > NUPHYBAR_ERROR ||
            slot >= transport->v2_state.active_key_count) {
            reset_v2_frame(transport);
            reject_packet(transport, AGENT_REJECT_METADATA_RANGE);
            return false;
        }
        transport->v2_state.slots[slot] = state;
        if (state == NUPHYBAR_UNASSIGNED && transport->v2_state.selected_slot == slot) {
            nuphybar_selection_transition_update(
                &transport->v2_state.selection_transition,
                transport->v2_state.selected_slot,
                AGENT_LIGHT_SELECTED_NONE,
                now);
            transport->v2_state.selected_slot = AGENT_LIGHT_SELECTED_NONE;
        }
        transport->v2_state.last_update_ms = now;
        transport->v2_authoritative = true;
        reset_v2_frame(transport);
        transport->accepted_packets++;
        transport->v2_committed_deltas++;
        record_commit(transport, now, AGENT_COMMIT_V2_DELTA);
        renew_wire(transport, now);
        return true;
    }

    if (kind == 4u) { /* CONFIGURATION: active count, features, brightness. */
        uint8_t active = (uint8_t)(transport->v2_pending_payload & 7u);
        uint8_t features = (uint8_t)((transport->v2_pending_payload >> 3u) & 7u);
        uint8_t brightness = (uint8_t)((transport->v2_pending_payload >> 6u) & 0x0Fu);
        if (active == 0u || active > NUPHYBAR_SLOT_COUNT) {
            reset_v2_frame(transport);
            reject_packet(transport, AGENT_REJECT_METADATA_RANGE);
            return false;
        }
        transport->v2_state.active_key_count = active;
        transport->v2_state.features = features;
        transport->v2_state.brightness_level = brightness;
        /* Configuration precedes the following atomic snapshot. A smaller
         * active prefix can temporarily make the old selected slot invalid;
         * clear it here and let the snapshot install the new selection. */
        if (transport->v2_state.selected_slot != AGENT_LIGHT_SELECTED_NONE &&
            transport->v2_state.selected_slot >= active) {
            nuphybar_selection_transition_update(
                &transport->v2_state.selection_transition,
                transport->v2_state.selected_slot,
                AGENT_LIGHT_SELECTED_NONE,
                now);
            transport->v2_state.selected_slot = AGENT_LIGHT_SELECTED_NONE;
        }
        transport->v2_state.last_update_ms = now;
        reset_v2_frame(transport);
        transport->accepted_packets++;
        transport->v2_committed_configurations++;
        record_commit(transport, now, AGENT_COMMIT_V2_CONFIGURATION);
        renew_wire(transport, now);
        return true;
    }

    reset_v2_frame(transport);
    reject_packet(transport, AGENT_REJECT_UNKNOWN_LOGICAL);
    return false;
}

/* Returns true when the logical was consumed by the v2 state machine. */
static bool handle_v2_logical(
    agent_light_transport_t *transport,
    uint8_t logical,
    uint32_t now) {
    if (transport->v2_frame_pending) {
        transport->v2_frame_deadline = now + part_timeout_ms(transport);
        if (transport->v2_frame_kind == 0u) {
            if (logical == 119u || logical == 121u || logical == 122u) {
                reset_v2_frame(transport);
                agent_wire_v3_begin(&transport->v3, logical, now);
                renew_wire(transport, now);
                return true;
            }
            if (transport->v3.claimed && logical != AGENT_WIRE_V2_TYPE_HELLO) {
                reset_v2_frame(transport);
                reject_packet(transport, AGENT_REJECT_UNKNOWN_LOGICAL);
                return true;
            }
            if (logical < AGENT_WIRE_V2_RESERVED_FIRST + 1u ||
                logical > AGENT_WIRE_V2_TYPE_HEARTBEAT) {
                reset_v2_frame(transport);
                reject_packet(transport, AGENT_REJECT_SNAPSHOT_ORDER);
                return true;
            }
            transport->v2_frame_kind = logical - AGENT_WIRE_V2_RESERVED_FIRST;
            switch (logical) {
            case AGENT_WIRE_V2_TYPE_HELLO:
                /* An old/new App starts with v2 HELLO. Retire any old v3
                 * epoch so its unknown generation cannot block negotiation. */
                agent_wire_v3_init(&transport->v3);
                /* HELLO is the ownership handoff from the compact/legacy
                 * decoder. Drop any half-frame and stale four-state overlay,
                 * but keep the last atomically committed v2 state rendering
                 * while a new configuration/snapshot is negotiated. Receipt
                 * loss is not evidence that the device lost that state, and
                 * clearing here exposed stock lighting during every recovery. */
                clear_state(&transport->state);
                transport->v2_supported = true;
                transport->v2_authoritative = transport->v2_state.synced;
                if (transport->v2_state.synced)
                    transport->v2_state.last_update_ms = now;
                transport->v2_hello_count++;
                reset_decoder(transport, "v2-hello");
                transport->accepted_packets++;
                renew_wire(transport, now);
                return true;
            case AGENT_WIRE_V2_TYPE_RELEASE:
                agent_light_release(transport);
                transport->accepted_packets++;
                transport->release_count++;
                transport->v2_release_count++;
                record_commit(transport, now, AGENT_COMMIT_RELEASE);
                renew_wire(transport, now);
                return true;
            case AGENT_WIRE_V2_TYPE_HEARTBEAT:
                if (!transport->v2_supported) {
                    reset_v2_frame(transport);
                    reject_packet(transport, AGENT_REJECT_EXPIRED_STATE);
                    return true;
                }
                if (transport->v2_state.synced) transport->v2_state.last_update_ms = now;
                reset_v2_frame(transport);
                transport->accepted_packets++;
                renew_wire(transport, now);
                return true;
            case AGENT_WIRE_V2_TYPE_SNAPSHOT:
                transport->v2_expected_fragments = 3;
                transport->v2_pending_bit_count = 21;
                break;
            case AGENT_WIRE_V2_TYPE_DELTA:
                transport->v2_expected_fragments = 1;
                transport->v2_pending_bit_count = 6;
                break;
            case AGENT_WIRE_V2_TYPE_CONFIGURATION:
                transport->v2_expected_fragments = 2;
                transport->v2_pending_bit_count = 10;
                break;
            default:
                reset_v2_frame(transport);
                reject_packet(transport, AGENT_REJECT_UNKNOWN_LOGICAL);
                return true;
            }
            transport->v2_fragment_count = 0;
            transport->v2_pending_payload = 0;
            renew_wire(transport, now);
            return true;
        }

        if (transport->v2_fragment_count < transport->v2_expected_fragments) {
            /* FULL mode is a level-triggered register. The host inserts this
             * reserved spacer when two adjacent payload fragments would be
             * identical; it must not consume a fragment or alter the packed
             * value. Valid v2 payload domains never produce 127. */
            if (logical == AGENT_WIRE_V2_FULL_TRANSITION_SPACER) {
                renew_wire(transport, now);
                return true;
            }
            transport->v2_pending_payload |= (uint32_t)(logical & 0x7Fu) <<
                (transport->v2_fragment_count * 7u);
            transport->v2_fragment_count++;
            renew_wire(transport, now);
            return true;
        }
        /* A final payload fragment may equal the CRC-bearing commit code.
         * In that case the FULL sender inserts 127 to create a visible level
         * transition before the real commit. At this point 127 is a spacer
         * unless it is itself the valid CRC code (CRC=15), in which case it
         * must be committed normally. */
        uint8_t expected_commit = AGENT_WIRE_V2_COMMIT_BASE |
            v2_crc4(
                transport->v2_frame_kind,
                transport->v2_pending_payload,
                transport->v2_pending_bit_count);
        if (logical == AGENT_WIRE_V2_FULL_TRANSITION_SPACER &&
            expected_commit != AGENT_WIRE_V2_FULL_TRANSITION_SPACER) {
            renew_wire(transport, now);
            return true;
        }
        (void)v2_commit_frame(transport, logical, now);
        return true;
    }

    if (logical == AGENT_WIRE_V2_VERSION_MARKER) {
        transport->v2_frame_pending = true;
        transport->v2_frame_kind = 0;
        transport->v2_fragment_count = 0;
        transport->v2_expected_fragments = 0;
        transport->v2_pending_payload = 0;
        transport->v2_pending_bit_count = 0;
        transport->v2_frame_deadline = now + part_timeout_ms(transport);
        renew_wire(transport, now);
        return true;
    }
    return false;
}

static void handle_logical(agent_light_transport_t *transport, uint8_t logical, uint32_t now) {
    if (transport->v3.pending) {
        if (logical == 126u) {
            transport->v3.pending = false;
        } else {
            int8_t result = agent_wire_v3_feed(&transport->v3, logical, now);
            if (result < 0) reject_packet(transport, AGENT_REJECT_SNAPSHOT_CRC);
            else renew_wire(transport, now);
            if (result > 0) {
                clear_state(&transport->state);
                clear_v2_state(&transport->v2_state);
                transport->v2_authoritative = false;
                transport->v2_supported = true;
                transport->accepted_packets++;
                if (transport->v3.packet[2] == 3u) record_commit(transport, now, AGENT_COMMIT_RELEASE);
                else record_commit(transport, now, AGENT_COMMIT_V3_STATE);
            }
            return;
        }
    }
#if NUPHYBAR_DIAGNOSTICS_ENABLE
    if (transport->diagnostic_step == 1) {
        uint8_t kind = logical >> 4;
        uint8_t option = logical & 0x0fu;
        if (kind > 6u ||
            ((kind == 1u || kind == 2u || kind == 5u || kind == 6u) &&
             option >= AGENT_LIGHT_KEY_COUNT) ||
            (kind == 3u && option >= AGENT_DIAGNOSTIC_COUNTER_PAGE_COUNT)) {
            transport->diagnostic_step = 0;
            reject_packet(transport, AGENT_REJECT_DIAGNOSTIC_REQUEST);
            return;
        }
        transport->pending_diagnostic_args = logical;
        transport->diagnostic_step = 2;
        transport->diagnostic_request_deadline = now + part_timeout_ms(transport);
        renew_wire(transport, now);
        return;
    }
    if (transport->diagnostic_step == 2) {
        transport->diagnostic_step = 0;
        uint8_t kind = transport->pending_diagnostic_args >> 4;
        /* A bounded App capture ends at the same 60 s deadline as firmware
         * diagnostic mode. Permit only read-only COUNTERS after that deadline
         * so the App can obtain its frozen after-snapshot without re-enabling
         * proofs, engineering faults, or continuous diagnostic traffic. */
        if (kind != 0u && kind != 3u && kind != 4u && !transport->diagnostic_mode) {
            reject_packet(transport, AGENT_REJECT_DIAGNOSTIC_REQUEST);
            return;
        }
        transport->diagnostic_request.kind = kind;
        transport->diagnostic_request.option = transport->pending_diagnostic_args & 0x0fu;
        transport->diagnostic_request.nonce = logical;
        transport->has_diagnostic_request = true;
        if (transport->diagnostic_request.kind == 0u) {
            transport->diagnostic_abort_requested = false;
            transport->diagnostic_mode = true;
            transport->diagnostic_capture_id = logical;
            transport->diagnostic_mode_deadline = now + AGENT_DIAGNOSTIC_MODE_TTL_MS;
        } else if (transport->diagnostic_request.kind == 4u) {
            transport->diagnostic_mode = false;
            transport->diagnostic_abort_requested = true;
            transport->diagnostic_retain_expired_event_slot = AGENT_LIGHT_SELECTED_NONE;
            transport->diagnostic_renderer_wrong_color_slot = AGENT_LIGHT_SELECTED_NONE;
        } else if (transport->diagnostic_request.kind == 5u) {
            uint8_t slot = transport->diagnostic_request.option;
            transport->diagnostic_retain_expired_event_slot = slot;
            transport->state.events[slot].active = true;
            transport->state.events[slot].type = AGENT_EVENT_CANCELLED;
            transport->state.events[slot].deadline = now - 1u;
        } else if (transport->diagnostic_request.kind == 6u) {
            transport->diagnostic_renderer_wrong_color_slot =
                transport->diagnostic_request.option;
        }
        transport->accepted_packets++;
        renew_wire(transport, now);
        return;
    }
#endif
    if (handle_v2_logical(transport, logical, now)) return;
    if (transport->v3.claimed) return;
    if (transport->metadata_step == 1) {
        uint8_t count = (logical & 0x0fu) + 1u;
        if ((logical & 0x60u) != 0 || count > AGENT_LIGHT_KEY_COUNT) {
            transport->metadata_step = 0;
            reject_packet(transport, AGENT_REJECT_METADATA_RANGE);
            return;
        }
        transport->pending_active_key_count = count;
        transport->pending_features = (logical & 0x10u)
            ? AGENT_LIGHT_FEATURE_SLOT_LIGHTS : 0;
        transport->metadata_step = 2;
        renew_wire(transport, now);
        return;
    }
    if (transport->metadata_step == 2) {
        if (logical != AGENT_CONTROL_METADATA_B) {
            transport->metadata_step = 0;
            reject_packet(transport, AGENT_REJECT_METADATA_ORDER);
            return;
        }
        transport->metadata_step = 3;
        renew_wire(transport, now);
        return;
    }
    if (transport->metadata_step == 3) {
        uint8_t selected = logical & 0x0fu;
        if ((logical & 0x40u) != 0 ||
            (selected != 15u && selected >= transport->pending_active_key_count)) {
            transport->metadata_step = 0;
            reject_packet(transport, AGENT_REJECT_METADATA_RANGE);
            return;
        }
        if (logical & 0x10u) transport->pending_features |= AGENT_LIGHT_FEATURE_STATUS_BAR;
        if (logical & 0x20u) transport->pending_features |= AGENT_LIGHT_FEATURE_TASK_SWITCHING;
        transport->state.active_key_count = transport->pending_active_key_count;
        transport->state.features = transport->pending_features;
        uint8_t next_selected = selected == 15u
            ? AGENT_LIGHT_SELECTED_NONE : selected;
        nuphybar_selection_transition_update(
            &transport->state.selection_transition,
            transport->state.selected_key,
            next_selected,
            now);
        transport->state.selected_key = next_selected;
        transport->metadata_step = 0;
        transport->accepted_packets++;
        transport->committed_metadata++;
        record_commit(transport, now, AGENT_COMMIT_METADATA);
        renew_wire(transport, now);
        AGENT_WIRE_LOG("agentdiag v=1 boot=%u capture=%u stage=commit seq=%lu kind=metadata tick=%lu\n",
            transport->firmware_boot_id, transport->diagnostic_capture_id,
            (unsigned long)transport->commit_sequence, (unsigned long)now);
        return;
    }

    if (transport->snapshot_pending) {
        uint8_t fragment = logical >> 5;
        if (fragment != transport->snapshot_fragment || fragment >= 4) {
            transport->snapshot_pending = false;
            reject_packet(transport, AGENT_REJECT_SNAPSHOT_ORDER);
            return;
        }
        transport->pending_snapshot |= (uint32_t)(logical & 0x1f) << (fragment * 5u);
        transport->snapshot_fragment++;
        transport->snapshot_deadline = now + part_timeout_ms(transport);
        renew_wire(transport, now);
        if (transport->snapshot_fragment == 4) commit_snapshot(transport, now);
        return;
    }

    if (logical >= AGENT_SNAPSHOT_START && logical <= AGENT_SNAPSHOT_START_LAST) {
        transport->snapshot_pending = true;
        transport->snapshot_crc = logical & 0x0f;
        transport->snapshot_fragment = 0;
        transport->pending_snapshot = 0;
        transport->snapshot_deadline = now + part_timeout_ms(transport);
        renew_wire(transport, now);
        return;
    }
    if (logical == AGENT_CONTROL_METADATA_A) {
        transport->metadata_step = 1;
        renew_wire(transport, now);
        return;
    }
#if NUPHYBAR_DIAGNOSTICS_ENABLE
    if (logical == AGENT_CONTROL_DIAGNOSTIC_REQUEST) {
        transport->diagnostic_step = 1;
        transport->diagnostic_request_deadline = now + part_timeout_ms(transport);
        renew_wire(transport, now);
        return;
    }
#endif
    if (logical < 40) {
        renew_wire(transport, now);
        if (!transport->state.synced) {
            reject_packet(transport, AGENT_REJECT_EXPIRED_STATE);
            return;
        }
        uint8_t key = logical >> 2;
        transport->state.keys[key] = (agent_state_t)(logical & 3u);
        transport->state.events[key].active = false;
        transport->accepted_packets++;
        transport->committed_deltas++;
        renew_state(transport, now);
        record_commit(transport, now, AGENT_COMMIT_DELTA);
        AGENT_WIRE_LOG("agentdiag v=1 boot=%u capture=%u stage=commit seq=%lu kind=delta slot=%u tick=%lu\n",
            transport->firmware_boot_id, transport->diagnostic_capture_id,
            (unsigned long)transport->commit_sequence, key, (unsigned long)now);
        return;
    }
    if (logical < 80) {
        renew_wire(transport, now);
        if (!transport->state.synced) {
            reject_packet(transport, AGENT_REJECT_EXPIRED_STATE);
            return;
        }
        uint8_t value = logical - 40u;
        uint8_t key = value >> 2;
        agent_event_t *event = &transport->state.events[key];
        event->active = true;
        event->type = (agent_event_type_t)(value & 3u);
        /* Complete and error are Codex Micro task states, not toast-like
         * notifications. Keep them until the next authoritative snapshot or
         * slot delta explicitly clears the event. The remaining event kinds
         * retain bounded lifetimes because they are genuinely transient. */
        event->deadline = (event->type == AGENT_EVENT_COMPLETE ||
                           event->type == AGENT_EVENT_ERROR)
            ? 0u : now + 1000u;
        transport->accepted_packets++;
        transport->committed_events++;
        renew_state(transport, now);
        record_commit(transport, now, AGENT_COMMIT_EVENT);
        AGENT_WIRE_LOG("agentdiag v=1 boot=%u capture=%u stage=commit seq=%lu kind=event slot=%u tick=%lu\n",
            transport->firmware_boot_id, transport->diagnostic_capture_id,
            (unsigned long)transport->commit_sequence, key, (unsigned long)now);
        return;
    }
    if (logical == AGENT_CONTROL_HEARTBEAT ||
        logical == AGENT_CONTROL_HEARTBEAT_ALT_1 ||
        logical == AGENT_CONTROL_HEARTBEAT_ALT_2) {
        transport->accepted_packets++;
        renew_wire(transport, now);
        if (transport->state.synced) renew_state(transport, now);
        AGENT_WIRE_LOG("agentdiag v=1 boot=%u capture=%u stage=rx kind=heartbeat tick=%lu\n",
            transport->firmware_boot_id, transport->diagnostic_capture_id, (unsigned long)now);
    } else if (logical == AGENT_CONTROL_RELEASE) {
        agent_light_release(transport);
        renew_wire(transport, now);
        transport->accepted_packets++;
        transport->release_count++;
        record_commit(transport, now, AGENT_COMMIT_RELEASE);
        AGENT_WIRE_LOG("agentdiag v=1 boot=%u capture=%u stage=commit seq=%lu kind=release tick=%lu\n",
            transport->firmware_boot_id, transport->diagnostic_capture_id,
            (unsigned long)transport->commit_sequence, (unsigned long)now);
    } else if (logical == AGENT_CONTROL_RESYNC) {
        transport->state.synced = false;
        transport->accepted_packets++;
        renew_wire(transport, now);
        AGENT_WIRE_LOG("agentdiag v=1 boot=%u capture=%u stage=rx kind=resync tick=%lu\n",
            transport->firmware_boot_id, transport->diagnostic_capture_id, (unsigned long)now);
    } else {
        reject_packet(transport, AGENT_REJECT_UNKNOWN_LOGICAL);
    }
}

static void feed_safe(agent_light_transport_t *transport, uint8_t raw, uint32_t now) {
    uint8_t symbol = safe_symbol(raw);
    if (transport->has_safe_symbol && symbol == transport->last_safe_symbol) {
        reject_packet(transport, AGENT_REJECT_DUPLICATE);
        return;
    }
    if (transport->has_safe_symbol &&
        ((symbol ^ transport->last_safe_symbol) & 8u) == 0) {
        reject_packet(transport, AGENT_REJECT_SAFE_PHASE_SYNC);
        transport->safe_sync_count = 0;
        transport->safe_chunk_count = 0;
    }
    transport->has_safe_symbol = true;
    transport->last_safe_symbol = symbol;
    uint8_t payload = symbol & 7u;

    if (transport->safe_chunk_count == 0) {
        if (payload == 7u) {
            transport->safe_sync_count++;
            if (transport->safe_sync_count == 2) {
                transport->safe_sync_count = 0;
                transport->safe_chunk_count = 1;
            }
        } else {
            transport->safe_sync_count = 0;
        }
        return;
    }

    transport->safe_chunks[transport->safe_chunk_count - 1] = payload;
    transport->safe_chunk_count++;
    if (transport->safe_chunk_count != 4) return;
    transport->safe_chunk_count = 0;
    uint8_t logical = (uint8_t)((transport->safe_chunks[0] << 4) |
        (transport->safe_chunks[1] << 1) | (transport->safe_chunks[2] & 1u));
    if (transport->capability == AGENT_WIRE_AUTO) {
        if (logical != AGENT_CONTROL_METADATA_A &&
            !(logical >= AGENT_SNAPSHOT_START && logical <= AGENT_SNAPSHOT_START_LAST) &&
            logical != AGENT_WIRE_V2_VERSION_MARKER) return;
        transport->capability = AGENT_WIRE_SAFE_5BIT;
    }
    transport->last_logical = logical;
    handle_logical(transport, logical, now);
}

static void feed_protocol_raw(
    agent_light_transport_t *transport, uint8_t raw_byte, uint32_t now) {
    /* AUTO shares the physical LED register with the compact fallback. Low
     * compact symbols can accidentally form a valid SAFE bootstrap logical
     * and permanently lock the receiver into SAFE before the host has even
     * attempted Agent Wire. A real Agent Wire session always begins with a
     * qualified LONG WAKE, so keep AUTO inert until that unambiguous boundary
     * has been observed. Once capability is selected, healthy warm traffic
     * continues without another wake as before. */
    if (transport->capability == AGENT_WIRE_AUTO && transport->wake_count == 0u)
        return;

    if (transport->capability != AGENT_WIRE_FULL_8BIT && (raw_byte & 0xe0u) == 0) {
        feed_safe(transport, raw_byte, now);
        /* A FULL snapshot start always uses at least one high raw bit. Low-only
         * bytes are therefore unambiguously SAFE while capability is unknown. */
        return;
    }

    uint8_t logical = full_logical(raw_byte);
    if (transport->capability == AGENT_WIRE_AUTO) {
        if (logical != AGENT_CONTROL_METADATA_A &&
            !(logical >= AGENT_SNAPSHOT_START && logical <= AGENT_SNAPSHOT_START_LAST) &&
            logical != AGENT_WIRE_V2_VERSION_MARKER &&
            !transport->snapshot_pending) return;
        transport->capability = AGENT_WIRE_FULL_8BIT;
    }
    if (transport->capability != AGENT_WIRE_FULL_8BIT) return;
    if (transport->has_full_logical && logical == transport->last_full_logical) {
        reject_packet(transport, AGENT_REJECT_DUPLICATE);
        return;
    }
    transport->has_full_logical = true;
    transport->last_full_logical = logical;
    transport->last_logical = logical;
    handle_logical(transport, logical, now);
}

static bool raw_is_wake(uint8_t raw_byte) {
    return (raw_byte & AGENT_WAKE_RAW_MASK) == AGENT_WAKE_RAW_VALUE;
}

static void observe_wake(agent_light_transport_t *transport, uint32_t now) {
    if (!transport->wake_candidate) {
        transport->wake_candidate = true;
        transport->wake_qualified = false;
        transport->wake_candidate_started_ms = now;
        if (!transport->wire_fast)
            AGENT_WIRE_LOG("agentdiag v=1 boot=%u capture=%u stage=wire action=fast reason=wake tick=%lu\n",
                transport->firmware_boot_id, transport->diagnostic_capture_id, (unsigned long)now);
        AGENT_WIRE_LOG("agentdiag v=1 boot=%u capture=%u stage=rx kind=wake tick=%lu\n",
            transport->firmware_boot_id, transport->diagnostic_capture_id, (unsigned long)now);
        transport->wire_fast = true;
        transport->wire_fast_deadline = now + AGENT_WIRE_FAST_TTL_MS;
        return;
    }

    if (!transport->wake_qualified &&
        (uint32_t)(now - transport->wake_candidate_started_ms) >= AGENT_WAKE_QUALIFY_MS) {
        transport->wake_qualified = true;
        transport->wake_count++;
        reset_decoder(transport, "long-wake");
        AGENT_WIRE_LOG("agentdiag v=1 boot=%u capture=%u stage=rx kind=long-wake count=%lu tick=%lu\n",
            transport->firmware_boot_id, transport->diagnostic_capture_id,
            (unsigned long)transport->wake_count, (unsigned long)now);
    }
    if (transport->wake_qualified)
        transport->wire_fast_deadline = now + AGENT_WIRE_FAST_TTL_MS;
}

void agent_light_feed_raw_byte(
    agent_light_transport_t *transport,
    uint8_t raw_byte,
    uint32_t now) {
    if (!transport->has_raw_byte || raw_byte != transport->last_raw_byte)
        transport->observed_raw_changes++;
    bool wake = raw_is_wake(raw_byte);
    if (wake) {
        observe_wake(transport, now);
        transport->has_raw_byte = true;
        transport->last_raw_byte = raw_byte;
        return;
    }

    /* The NRF register is level-triggered and is sampled repeatedly while a
     * symbol is held. Only a change represents a new protocol observation;
     * treating every poll as a duplicate flooded counters and obscured the
     * first real parser failure. Repeated WAKE is handled above because its
     * duration is semantically significant. */
    if (transport->has_raw_byte && raw_byte == transport->last_raw_byte) return;

    if (transport->wake_candidate) {
        /* In FULL mode the reserved raw value can occur only as snapshot
         * fragment 2. A normal 30 ms fragment never qualifies as LONG WAKE;
         * replay it before the newly observed raw byte. SAFE mode can never
         * generate the high-bit WAKE value. */
        if (!transport->wake_qualified &&
            transport->capability == AGENT_WIRE_FULL_8BIT) {
            feed_protocol_raw(
                transport, transport->last_raw_byte,
                transport->wake_candidate_started_ms);
        }
        transport->wake_candidate = false;
        transport->wake_qualified = false;
    }

    transport->has_raw_byte = true;
    transport->last_raw_byte = raw_byte;
    feed_protocol_raw(transport, raw_byte, now);
}

bool agent_light_tick(agent_light_transport_t *transport, uint32_t now) {
    bool released = false;
    if (transport->v3.pending && deadline_reached(now, transport->v3.deadline)) {
        transport->v3.pending = false;
        reject_packet(transport, AGENT_REJECT_SNAPSHOT_TIMEOUT);
    }
    if (nuphybar_v3_tick(&transport->v3.state, now)) {
        released = true;
        transport->state_expirations++;
    }
    if (transport->snapshot_pending && deadline_reached(now, transport->snapshot_deadline)) {
        reset_decoder(transport, "snapshot-timeout");
        reject_packet(transport, AGENT_REJECT_SNAPSHOT_TIMEOUT);
    }
    if (transport->v2_frame_pending &&
        deadline_reached(now, transport->v2_frame_deadline)) {
        reset_v2_frame(transport);
        reject_packet(transport, AGENT_REJECT_SNAPSHOT_TIMEOUT);
    }
#if NUPHYBAR_DIAGNOSTICS_ENABLE
    if (transport->diagnostic_step != 0 &&
        deadline_reached(now, transport->diagnostic_request_deadline)) {
        transport->diagnostic_step = 0;
        reject_packet(transport, AGENT_REJECT_DIAGNOSTIC_REQUEST);
    }
    if (transport->diagnostic_mode &&
        deadline_reached(now, transport->diagnostic_mode_deadline)) {
        transport->diagnostic_mode = false;
        transport->diagnostic_retain_expired_event_slot = AGENT_LIGHT_SELECTED_NONE;
        transport->diagnostic_renderer_wrong_color_slot = AGENT_LIGHT_SELECTED_NONE;
    }
#endif
    for (uint8_t key = 0; key < AGENT_LIGHT_KEY_COUNT; key++) {
        agent_event_t *event = &transport->state.events[key];
        if (event->active && event->deadline != 0u &&
            deadline_reached(now, event->deadline)
#if NUPHYBAR_DIAGNOSTICS_ENABLE
            && key != transport->diagnostic_retain_expired_event_slot
#endif
        )
            event->active = false;
    }
    if (transport->wire_fast && deadline_reached(now, transport->wire_fast_deadline)) {
        transport->wire_fast = false;
        transport->wire_slow_transitions++;
        reset_decoder(transport, "wire-fast-ttl");
        AGENT_WIRE_LOG("agentdiag v=1 boot=%u capture=%u stage=wire action=slow count=%lu tick=%lu\n",
            transport->firmware_boot_id, transport->diagnostic_capture_id,
            (unsigned long)transport->wire_slow_transitions, (unsigned long)now);
    }
    if (transport->state.synced &&
        (uint32_t)(now - transport->state.last_update_ms) >= AGENT_STATE_TTL_MS) {
        transport->state_expirations++;
        AGENT_WIRE_LOG("agentdiag v=1 boot=%u capture=%u stage=commit kind=expiration count=%lu tick=%lu\n",
            transport->firmware_boot_id, transport->diagnostic_capture_id,
            (unsigned long)transport->state_expirations, (unsigned long)now);
        agent_light_release(transport);
        AGENT_WIRE_LOG("agentdiag v=1 boot=%u capture=%u stage=commit kind=release reason=state-ttl tick=%lu\n",
            transport->firmware_boot_id, transport->diagnostic_capture_id, (unsigned long)now);
        released = true;
    }
    if (transport->v2_state.synced &&
        (uint32_t)(now - transport->v2_state.last_update_ms) >= AGENT_WIRE_V2_STATE_TTL_MS) {
        transport->v2_state_expirations++;
        transport->v2_release_count++;
        transport->release_count++;
        AGENT_WIRE_LOG("agentdiag v=1 boot=%u capture=%u stage=commit kind=v2-expiration count=%lu tick=%lu\n",
            transport->firmware_boot_id, transport->diagnostic_capture_id,
            (unsigned long)transport->v2_state_expirations, (unsigned long)now);
        clear_state(&transport->state);
        clear_v2_state(&transport->v2_state);
        reset_v2_frame(transport);
        transport->v2_authoritative = false;
        AGENT_WIRE_LOG("agentdiag v=1 boot=%u capture=%u stage=commit kind=v2-release reason=state-ttl tick=%lu\n",
            transport->firmware_boot_id, transport->diagnostic_capture_id, (unsigned long)now);
        released = true;
    }
    return released;
}

bool agent_light_take_diagnostic_request(
    agent_light_transport_t *transport,
    agent_diagnostic_request_t *request) {
#if NUPHYBAR_DIAGNOSTICS_ENABLE
    if (!transport->has_diagnostic_request) return false;
    *request = transport->diagnostic_request;
    transport->has_diagnostic_request = false;
    return true;
#else
    (void)transport;
    (void)request;
    return false;
#endif
}

uint16_t agent_light_poll_interval(
    const agent_light_transport_t *transport,
    uint32_t now) {
    (void)now;
    return transport->wire_fast ? AGENT_FAST_POLL_MS : AGENT_NORMAL_POLL_MS;
}

static bool render_proof_equal(
    const agent_render_proof_t *left,
    const agent_render_proof_t *right) {
    return left->owner == right->owner && left->layer == right->layer &&
        left->semantic_state == right->semantic_state &&
        left->event_active == right->event_active &&
        left->event_type == right->event_type && left->selected == right->selected &&
        left->effect == right->effect &&
        memcmp(&left->rgb_before_scale, &right->rgb_before_scale,
            sizeof(left->rgb_before_scale)) == 0 &&
        left->brightness_scale == right->brightness_scale &&
        memcmp(&left->rgb_after_scale, &right->rgb_after_scale,
            sizeof(left->rgb_after_scale)) == 0;
}

void agent_light_store_render_proof(
    agent_light_transport_t *transport,
    agent_render_proof_t *proof) {
    if (proof->slot >= AGENT_LIGHT_KEY_COUNT) return;
    agent_render_proof_t *mirror = &transport->render_mirror[proof->slot];
    uint32_t previous_sequence = transport->has_render_mirror[proof->slot]
        ? mirror->render_sequence : 0;
    uint32_t last_flush = transport->has_render_mirror[proof->slot]
        ? mirror->last_pwm_flush_tick : 0;
    if (!transport->has_render_mirror[proof->slot] || !render_proof_equal(mirror, proof))
        previous_sequence++;
    proof->render_sequence = previous_sequence;
    proof->last_pwm_flush_tick = last_flush;
    *mirror = *proof;
    transport->has_render_mirror[proof->slot] = true;
}

bool agent_light_render_proof(
    agent_light_transport_t *transport,
    uint8_t key,
    uint32_t now,
    agent_render_proof_t *proof) {
    if (key >= AGENT_LIGHT_KEY_COUNT) return false;
    memset(proof, 0, sizeof(*proof));
    proof->slot = key;
    proof->brightness_scale = 255;
    if (agent_light_v2_authoritative(transport)) {
        const agent_light_v2_state_t *state = &transport->v2_state;
        if (!(state->features & AGENT_LIGHT_FEATURE_SLOT_LIGHTS) ||
            key >= state->active_key_count ||
            state->slots[key] == NUPHYBAR_UNASSIGNED) {
            proof->owner = AGENT_RENDER_OWNER_FACTORY;
            proof->layer = AGENT_RENDER_LAYER_NONE;
            proof->effect = AGENT_RENDER_EFFECT_FACTORY;
        } else {
            uint8_t value = state->slots[key];
            proof->owner = AGENT_RENDER_OWNER_AGENT;
            proof->semantic_state = value == NUPHYBAR_THINKING
                ? AGENT_WORKING
                : (value == NUPHYBAR_REQUIRES_INPUT
                    ? AGENT_WAITING
                    : (value == NUPHYBAR_ERROR ? AGENT_ATTENTION : AGENT_OFF));
            proof->selected = state->selected_slot == key;
            proof->rgb_before_scale = v2_state_color(value);
            proof->event_active = value == NUPHYBAR_COMPLETE || value == NUPHYBAR_ERROR;
            proof->event_type = value == NUPHYBAR_ERROR
                ? AGENT_EVENT_ERROR : AGENT_EVENT_COMPLETE;
            proof->layer = proof->event_active
                ? AGENT_RENDER_LAYER_EVENT : AGENT_RENDER_LAYER_BASE;
            proof->effect = AGENT_RENDER_EFFECT_STEADY;
            proof->brightness_scale = nuphybar_slot_animation_brightness(
                &state->selection_transition, state->selected_slot, key, now);
            if (proof->selected) {
                proof->layer = AGENT_RENDER_LAYER_SELECTED_OVERLAY;
                proof->effect = AGENT_RENDER_EFFECT_BREATHE;
            } else if (nuphybar_slot_is_releasing(
                           &state->selection_transition, key, now)) {
                proof->effect = AGENT_RENDER_EFFECT_RELEASE_FADE;
            }
            proof->rgb_after_scale = proof->rgb_before_scale;
            proof->rgb_after_scale.red = (uint8_t)(
                ((uint16_t)proof->rgb_after_scale.red * proof->brightness_scale) / 255u);
            proof->rgb_after_scale.green = (uint8_t)(
                ((uint16_t)proof->rgb_after_scale.green * proof->brightness_scale) / 255u);
            proof->rgb_after_scale.blue = (uint8_t)(
                ((uint16_t)proof->rgb_after_scale.blue * proof->brightness_scale) / 255u);
            v2_apply_brightness(state, &proof->rgb_after_scale);
        }
#if NUPHYBAR_DIAGNOSTICS_ENABLE
        if (transport->diagnostic_mode &&
            transport->diagnostic_renderer_wrong_color_slot == key) {
            proof->semantic_state = proof->semantic_state == AGENT_OFF
                ? AGENT_WORKING : AGENT_OFF;
            proof->rgb_before_scale = (nuphybar_rgb_t){128, 32, 160};
            proof->rgb_after_scale = proof->rgb_before_scale;
        }
#endif
        agent_light_store_render_proof(transport, proof);
        return proof->owner == AGENT_RENDER_OWNER_AGENT;
    }
    if (!transport->state.synced ||
        !(transport->state.features & AGENT_LIGHT_FEATURE_SLOT_LIGHTS) ||
        key >= transport->state.active_key_count) {
        proof->owner = AGENT_RENDER_OWNER_FACTORY;
        proof->layer = AGENT_RENDER_LAYER_NONE;
        proof->effect = AGENT_RENDER_EFFECT_FACTORY;
    } else {
        proof->owner = AGENT_RENDER_OWNER_AGENT;
        proof->semantic_state = transport->state.keys[key];
        proof->selected = transport->state.selected_key == key;
    const agent_event_t *event = &transport->state.events[key];
    if (event->active) {
        proof->layer = AGENT_RENDER_LAYER_EVENT;
        proof->event_active = true;
        proof->event_type = event->type;
        if (event->type == AGENT_EVENT_ERROR)
            proof->rgb_before_scale = (nuphybar_rgb_t){255, 0, 51};
        else if (event->type == AGENT_EVENT_CANCELLED)
            proof->rgb_before_scale = (nuphybar_rgb_t){128, 32, 160};
        else if (event->type == AGENT_EVENT_NOTIFICATION)
            proof->rgb_before_scale = (nuphybar_rgb_t){0, 180, 255};
        else
            proof->rgb_before_scale = (nuphybar_rgb_t){0, 255, 76};
    } else {
        proof->layer = AGENT_RENDER_LAYER_BASE;
        switch (transport->state.keys[key]) {
            case AGENT_OFF:
                proof->rgb_before_scale = (nuphybar_rgb_t){
                    NUPHYBAR_IDLE_CHANNEL,
                    NUPHYBAR_IDLE_CHANNEL,
                    NUPHYBAR_IDLE_CHANNEL,
                };
                break;
            case AGENT_WORKING: proof->rgb_before_scale = (nuphybar_rgb_t){48, 79, 255}; break;
            case AGENT_WAITING: proof->rgb_before_scale = (nuphybar_rgb_t){255, 109, 0}; break;
            case AGENT_ATTENTION: proof->rgb_before_scale = (nuphybar_rgb_t){255, 0, 51}; break;
        }
    }
    proof->rgb_after_scale = proof->rgb_before_scale;
    proof->effect = AGENT_RENDER_EFFECT_STEADY;
    proof->brightness_scale = nuphybar_slot_animation_brightness(
        &transport->state.selection_transition,
        transport->state.selected_key,
        key,
        now);
    if (proof->selected) {
        proof->layer = AGENT_RENDER_LAYER_SELECTED_OVERLAY;
        proof->effect = AGENT_RENDER_EFFECT_BREATHE;
    } else if (nuphybar_slot_is_releasing(
                   &transport->state.selection_transition, key, now)) {
        proof->effect = AGENT_RENDER_EFFECT_RELEASE_FADE;
    }
    if (proof->brightness_scale < 255u) {
        proof->rgb_after_scale.red = (uint8_t)(
            ((uint16_t)proof->rgb_after_scale.red * proof->brightness_scale) / 255u);
        proof->rgb_after_scale.green = (uint8_t)(
            ((uint16_t)proof->rgb_after_scale.green * proof->brightness_scale) / 255u);
        proof->rgb_after_scale.blue = (uint8_t)(
            ((uint16_t)proof->rgb_after_scale.blue * proof->brightness_scale) / 255u);
    }
#if NUPHYBAR_DIAGNOSTICS_ENABLE
    if (transport->diagnostic_mode &&
        transport->diagnostic_renderer_wrong_color_slot == key) {
        proof->semantic_state = proof->semantic_state == AGENT_OFF
            ? AGENT_WORKING : AGENT_OFF;
        proof->rgb_before_scale = (nuphybar_rgb_t){128, 32, 160};
        proof->rgb_after_scale = proof->rgb_before_scale;
    }
#endif
    }

    agent_light_store_render_proof(transport, proof);
    return proof->owner == AGENT_RENDER_OWNER_AGENT;
}

bool agent_light_key_color(
    agent_light_transport_t *transport,
    uint8_t key,
    uint32_t now,
    nuphybar_rgb_t *color) {
    agent_render_proof_t proof;
    bool owned = agent_light_render_proof(transport, key, now, &proof);
    if (owned) *color = proof.rgb_after_scale;
    return owned;
}

bool agent_light_v2_authoritative(const agent_light_transport_t *transport) {
    return transport->v2_authoritative && transport->v2_state.synced;
}

bool agent_light_v2_slot_controlled(
    const agent_light_transport_t *transport,
    uint8_t slot) {
    return agent_light_v2_authoritative(transport) &&
        (transport->v2_state.features & AGENT_LIGHT_FEATURE_SLOT_LIGHTS) &&
        slot < NUPHYBAR_SLOT_COUNT &&
        slot < transport->v2_state.active_key_count &&
        transport->v2_state.slots[slot] != NUPHYBAR_UNASSIGNED;
}

static nuphybar_rgb_t v2_state_color(uint8_t state) {
    switch (state) {
        case NUPHYBAR_IDLE:
            return (nuphybar_rgb_t){
                NUPHYBAR_IDLE_CHANNEL,
                NUPHYBAR_IDLE_CHANNEL,
                NUPHYBAR_IDLE_CHANNEL,
            };
        case NUPHYBAR_THINKING: return (nuphybar_rgb_t){48, 79, 255};
        case NUPHYBAR_COMPLETE: return (nuphybar_rgb_t){0, 255, 76};
        case NUPHYBAR_REQUIRES_INPUT: return (nuphybar_rgb_t){255, 109, 0};
        case NUPHYBAR_ERROR: return (nuphybar_rgb_t){255, 0, 51};
        default: return (nuphybar_rgb_t){0, 0, 0};
    }
}

static void v2_apply_brightness(
    const agent_light_v2_state_t *state,
    nuphybar_rgb_t *color) {
    uint16_t brightness = (uint16_t)state->brightness_level * 17u;
    color->red = (uint8_t)(((uint16_t)color->red * brightness) / 255u);
    color->green = (uint8_t)(((uint16_t)color->green * brightness) / 255u);
    color->blue = (uint8_t)(((uint16_t)color->blue * brightness) / 255u);
}

bool agent_light_v2_key_color(
    const agent_light_transport_t *transport,
    uint8_t key,
    uint32_t now,
    nuphybar_rgb_t *color) {
    if (!agent_light_v2_slot_controlled(transport, key)) return false;
    *color = v2_state_color(transport->v2_state.slots[key]);
    uint8_t selected_brightness = nuphybar_slot_animation_brightness(
        &transport->v2_state.selection_transition,
        transport->v2_state.selected_slot,
        key,
        now);
    color->red = (uint8_t)(((uint16_t)color->red * selected_brightness) / 255u);
    color->green = (uint8_t)(((uint16_t)color->green * selected_brightness) / 255u);
    color->blue = (uint8_t)(((uint16_t)color->blue * selected_brightness) / 255u);
    v2_apply_brightness(&transport->v2_state, color);
    return true;
}

static uint8_t v2_aggregate_state(const agent_light_v2_state_t *state) {
    uint8_t aggregate = NUPHYBAR_UNASSIGNED;
    for (uint8_t slot = 0; slot < state->active_key_count; slot++) {
        uint8_t value = state->slots[slot];
        if (value == NUPHYBAR_ERROR) return NUPHYBAR_ERROR;
        if (value == NUPHYBAR_REQUIRES_INPUT) aggregate = NUPHYBAR_REQUIRES_INPUT;
        else if (value == NUPHYBAR_THINKING && aggregate < NUPHYBAR_REQUIRES_INPUT)
            aggregate = NUPHYBAR_THINKING;
        else if (value == NUPHYBAR_COMPLETE && aggregate == NUPHYBAR_UNASSIGNED)
            aggregate = NUPHYBAR_COMPLETE;
        else if (value == NUPHYBAR_IDLE && aggregate == NUPHYBAR_UNASSIGNED)
            aggregate = NUPHYBAR_IDLE;
    }
    return aggregate;
}

bool agent_light_v2_status_color(
    const agent_light_transport_t *transport,
    uint8_t pixel,
    uint32_t now,
    nuphybar_rgb_t *color) {
    if (!agent_light_v2_authoritative(transport) ||
        !(transport->v2_state.features & AGENT_LIGHT_FEATURE_STATUS_BAR) ||
        pixel >= 5) return false;
    uint8_t aggregate = v2_aggregate_state(&transport->v2_state);
    if (aggregate == NUPHYBAR_UNASSIGNED || aggregate == NUPHYBAR_IDLE) return false;
    *color = v2_state_color(aggregate);
    uint8_t brightness;
    if (aggregate == NUPHYBAR_THINKING) {
        brightness = triangle(
            now + ((uint32_t)pixel * 120u),
            1000,
            NUPHYBAR_STATUS_ANIMATION_MINIMUM);
    } else if (aggregate == NUPHYBAR_COMPLETE) {
        brightness = triangle(now, 1800, NUPHYBAR_STATUS_ANIMATION_MINIMUM);
    } else {
        uint16_t phase = (uint16_t)(now % 1000u);
        brightness = (phase < 130u || (phase >= 240u && phase < 370u)) ? 255 : 56;
    }
    color->red = (uint8_t)(((uint16_t)color->red * brightness) / 255u);
    color->green = (uint8_t)(((uint16_t)color->green * brightness) / 255u);
    color->blue = (uint8_t)(((uint16_t)color->blue * brightness) / 255u);
    return true;
}

void agent_light_record_pwm_flush(agent_light_transport_t *transport, uint32_t now) {
    for (uint8_t key = 0; key < AGENT_LIGHT_KEY_COUNT; key++) {
        if (transport->has_render_mirror[key] &&
            transport->render_mirror[key].owner == AGENT_RENDER_OWNER_AGENT)
            transport->render_mirror[key].last_pwm_flush_tick = now;
    }
}

static uint8_t aggregate_state(const agent_light_transport_t *transport) {
    uint8_t aggregate = 0;
    for (uint8_t key = 0; key < transport->state.active_key_count; key++) {
        const agent_event_t *event = &transport->state.events[key];
        if (event->active && event->type == AGENT_EVENT_ERROR) return 4;
        if (transport->state.keys[key] == AGENT_ATTENTION) return 4;
        if (transport->state.keys[key] == AGENT_WAITING) aggregate = aggregate < 3 ? 3 : aggregate;
        else if (transport->state.keys[key] == AGENT_WORKING) aggregate = aggregate < 2 ? 2 : aggregate;
        else if (event->active && event->type == AGENT_EVENT_COMPLETE && aggregate == 0)
            aggregate = 1;
    }
    return aggregate;
}

uint8_t agent_light_diagnostic_code(const agent_light_transport_t *transport) {
    if (agent_light_v2_authoritative(transport)) {
        if (transport->v2_state.active_key_count == 0) return 1;
        if (!(transport->v2_state.features & AGENT_LIGHT_FEATURE_SLOT_LIGHTS)) return 2;
        if (!(transport->v2_state.features & AGENT_LIGHT_FEATURE_STATUS_BAR)) return 3;
        bool has_working = false;
        bool has_attention = false;
        bool has_event = false;
        for (uint8_t key = 0; key < transport->v2_state.active_key_count; key++) {
            uint8_t state = transport->v2_state.slots[key];
            if (state == NUPHYBAR_COMPLETE || state == NUPHYBAR_ERROR)
                has_event = true;
            if (state == NUPHYBAR_THINKING) has_working = true;
            if (state == NUPHYBAR_REQUIRES_INPUT || state == NUPHYBAR_ERROR)
                has_attention = true;
        }
        if (has_event) return 7;
        if (has_attention) return 6;
        if (has_working) return 5;
        return 4;
    }
    if (!transport->state.synced) return 0;
    if (transport->state.active_key_count == 0) return 1;
    if (!(transport->state.features & AGENT_LIGHT_FEATURE_SLOT_LIGHTS)) return 2;
    if (!(transport->state.features & AGENT_LIGHT_FEATURE_STATUS_BAR)) return 3;

    bool has_working = false;
    bool has_attention = false;
    bool has_event = false;
    for (uint8_t key = 0; key < transport->state.active_key_count; key++) {
        if (transport->state.events[key].active) has_event = true;
        if (transport->state.keys[key] == AGENT_WORKING) has_working = true;
        if (transport->state.keys[key] == AGENT_WAITING ||
            transport->state.keys[key] == AGENT_ATTENTION)
            has_attention = true;
    }
    if (has_event) return 7;
    if (has_attention) return 6;
    if (has_working) return 5;
    return 4;
}

bool agent_light_status_color(
    const agent_light_transport_t *transport,
    uint8_t pixel,
    uint32_t now,
    nuphybar_rgb_t *color) {
    if (!transport->state.synced ||
        !(transport->state.features & AGENT_LIGHT_FEATURE_STATUS_BAR) || pixel >= 5) return false;
    uint8_t aggregate = aggregate_state(transport);
    if (aggregate == 0) return false;
    uint8_t brightness;
    if (aggregate == 4) {
        *color = (nuphybar_rgb_t){255, 0, 51};
        uint16_t phase = (uint16_t)(now % 1000u);
        brightness = (phase < 130u || (phase >= 240u && phase < 370u)) ? 255 : 56;
    } else if (aggregate == 3) {
        *color = (nuphybar_rgb_t){255, 109, 0};
        uint16_t phase = (uint16_t)(now % 1000u);
        brightness = (phase < 130u || (phase >= 240u && phase < 370u)) ? 255 : 56;
    } else if (aggregate == 2) {
        *color = (nuphybar_rgb_t){48, 79, 255};
        brightness = triangle(
            now + ((uint32_t)pixel * 120u),
            1000,
            NUPHYBAR_STATUS_ANIMATION_MINIMUM);
    } else {
        *color = (nuphybar_rgb_t){0, 255, 76};
        brightness = triangle(now, 1800, NUPHYBAR_STATUS_ANIMATION_MINIMUM);
    }
    color->red = (uint8_t)(((uint16_t)color->red * brightness) / 255u);
    color->green = (uint8_t)(((uint16_t)color->green * brightness) / 255u);
    color->blue = (uint8_t)(((uint16_t)color->blue * brightness) / 255u);
    return true;
}
