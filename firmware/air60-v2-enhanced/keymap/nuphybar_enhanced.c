/* SPDX-License-Identifier: GPL-2.0-or-later */
#include QMK_KEYBOARD_H
#include "raw_hid.h"
#include "via.h"
#include "nuphybar_protocol.h"
#include "nuphybar_protocol_v3.h"
#include "nuphybar_ble.h"
#include "agent_light_transport.h"
#include "agent_light_control.h"
#include "agent_light_diagnostics.h"
#include "hardware_id.h"
#include "print.h"

#include <string.h>

#ifndef NUPHYBAR_DIAGNOSTICS_ENABLE
#    define NUPHYBAR_DIAGNOSTICS_ENABLE 1
#endif

#define NUPHYBAR_VIA_VALUE_PACKET 0x4E
#define NUPHYBAR_VIA_VALUE_CAPABILITY 0x4F
#if NUPHYBAR_DIAGNOSTICS_ENABLE
#    define NUPHYBAR_VIA_VALUE_DIAGNOSTIC 0x50
#endif
#define NUPHYBAR_EVENT_MAGIC 0xB6
#define NUPHYBAR_EVENT_AGENT_KEY 1
#define NUPHYBAR_MATRIX_COLUMNS 18
#define NUPHYBAR_RAW_REPORT_SIZE 32
#define NUPHYBAR_LONG_PRESS_MS 500u
#define NUPHYBAR_BLE_USAGE_HOLD_MS 70u
#define NUPHYBAR_BLE_USAGE_GAP_MS 25u
#if NUPHYBAR_DIAGNOSTICS_ENABLE
#    define NUPHYBAR_DIAGNOSTIC_USAGE_HOLD_MS 40u
#    define NUPHYBAR_DIAGNOSTIC_USAGE_GAP_MS 15u
#endif
#define NUPHYBAR_CONTROL_USAGE_HOLD_MS 40u
#define NUPHYBAR_CONTROL_USAGE_GAP_MS 15u
/* The stock BLE keyboard descriptor declares Usage Maximum 0xA4. The former
 * 0xA5-0xAC values were therefore discarded by macOS before NuphyBar could
 * observe them. International/Language usages are inside the descriptor and
 * inert on the Air60's standard ANSI layout. */
#define NUPHYBAR_BLE_AGENT_USAGE_BASE 0x87
#define NUPHYBAR_BLE_BATTERY_DIGIT_BASE 0x8D
#define NUPHYBAR_BLE_ACTIVE_ACK_USAGE 0x9B
#define NUPHYBAR_BLE_AGENT_CONTROL_BASE 0x9D
#if NUPHYBAR_DIAGNOSTICS_ENABLE
#    define NUPHYBAR_BLE_AGENT_DIAGNOSTIC_BASE 0x9D
#    define NUPHYBAR_BLE_KEYPATH_PROBE_USAGE 0x9C
#endif
#define NUPHYBAR_BLE_DISABLE_ACK_USAGE 0x98
#if NUPHYBAR_DIAGNOSTICS_ENABLE
#    define NUPHYBAR_BLE_USAGE_QUEUE_SIZE AGENT_DIAGNOSTIC_MAX_SYMBOLS
#else
#    define NUPHYBAR_BLE_USAGE_QUEUE_SIZE AGENT_CONTROL_MAX_SYMBOLS
#endif
#define NUPHYBAR_FN_B_POSITION ((4u * NUPHYBAR_MATRIX_COLUMNS) + 6u)

extern DEV_INFO_STRUCT dev_info;
extern uint8_t side_light;
extern const uint8_t side_light_table[6];
void rgb_matrix_update_pwm_buffers(void);

static const uint8_t status_leds[5] = {69, 70, 71, 72, 73};
static nuphybar_state_t nuphybar_state;
static nuphybar_v3_state_t nuphybar_v3_state;
static nuphybar_ble_receiver_t nuphybar_ble_receiver;
static agent_light_transport_t agent_light_transport;
static uint32_t diagnostic_boot_record;
static bool nuphybar_initialized;
/* The keyboard can change between USB and BLE without rebooting the MCU.
 * Keep the shared transport epoch explicit so a v2 BLE owner can never
 * survive into USB (or block compact/v2 negotiation on the next BLE epoch). */
static bool has_previous_link_mode;
static bool previous_link_was_usb;
static uint8_t pending_ble_usage;
static uint32_t pending_ble_usage_deadline;
static uint8_t pending_ble_usage_queue[NUPHYBAR_BLE_USAGE_QUEUE_SIZE];
static uint8_t pending_ble_usage_count;
static uint8_t pending_ble_usage_index;
static bool pending_ble_usage_gap;
static uint8_t chord_masks[13];
static uint8_t chord_index;
static uint8_t chord_held;
static bool chord_active;
static uint32_t chord_deadline;
static uint16_t chord_sequence;
static uint32_t ble_v3_input_generation;
static bool ble_v3_was_active;
/* A normal keyboard usage (Agent Key, disable ACK, or the legacy diagnostic
 * marker) must not cancel a framed control/diagnostic response. Keep one
 * latest ordinary usage to emit after that frame drains. These usages are
 * hints rather than state, so coalescing to the newest value is sufficient. */
static bool deferred_ble_usage_pending;
static uint8_t deferred_ble_usage;
static bool left_battery_held;
static uint32_t last_battery_telemetry;
static uint32_t last_enhanced_led_flush;
#if !NUPHYBAR_DIAGNOSTICS_ENABLE
/* Production keeps only the small capability/commit control plane. These
 * pending flags are deliberately separate from diagnostic capture state so a
 * diagnostics-off build still lets the App prove v2 receiver commits. */
static bool control_hello_pending;
static bool control_receipt_pending;
static uint32_t control_receipt_sequence;
static uint8_t control_receipt_kind;
static uint16_t control_receipt_digest;
static bool control_queued_receipt_pending;
static uint32_t control_queued_receipt_sequence;
static uint8_t control_queued_receipt_kind;
static uint16_t control_queued_receipt_digest;
static uint32_t last_control_receipt_sequence;
static bool control_frame_active;
static uint8_t control_frame_kind;
static uint32_t control_frame_sequence;
static bool control_active_ack_pending;

static void reset_ble_control_session(void) {
    control_hello_pending = true;
    control_receipt_pending = false;
    control_receipt_sequence = 0;
    control_receipt_kind = 0;
    control_receipt_digest = 0;
    control_queued_receipt_pending = false;
    control_queued_receipt_sequence = 0;
    control_queued_receipt_kind = 0;
    control_queued_receipt_digest = 0;
    last_control_receipt_sequence = 0;
    control_frame_active = false;
    control_frame_kind = 0;
    control_frame_sequence = 0;
    control_active_ack_pending = false;
}
#endif
#if NUPHYBAR_DIAGNOSTICS_ENABLE
static bool diagnostic_hello_pending;
static bool diagnostic_hello_sent;
static uint8_t diagnostic_hello_nonce;
static bool diagnostic_active_ack_pending;
static bool diagnostic_active_ack_queue_hello;
static uint32_t last_diagnostic_receipt_sequence;
static bool diagnostic_receipt_pending;
static uint32_t diagnostic_receipt_sequence;
static uint8_t diagnostic_receipt_kind;
static uint16_t diagnostic_receipt_digest;
static bool diagnostic_queued_receipt_pending;
static uint32_t diagnostic_queued_receipt_sequence;
static uint8_t diagnostic_queued_receipt_kind;
static uint16_t diagnostic_queued_receipt_digest;
static uint32_t diagnostic_frame_receipt_sequence;
static uint8_t diagnostic_frame_receipt_kind;
static uint16_t diagnostic_frame_receipt_digest;
static bool pending_render_proof;
static uint8_t pending_render_nonce;
static agent_render_proof_t pending_render_snapshot;
static agent_diagnostic_counter_snapshot_t diagnostic_counter_snapshot;
static bool diagnostic_counter_snapshot_active;
static uint8_t diagnostic_counter_snapshot_nonce;
typedef enum {
    DIAGNOSTIC_QUEUE_NONE,
    DIAGNOSTIC_QUEUE_HELLO,
    DIAGNOSTIC_QUEUE_RECEIPT,
    DIAGNOSTIC_QUEUE_PROOF,
} diagnostic_queue_kind_t;
static diagnostic_queue_kind_t diagnostic_queue_kind;
#endif
typedef enum {
    SLOT_HOLD_IDLE,
    SLOT_HOLD_PENDING,
    SLOT_HOLD_SELECTED,
    SLOT_HOLD_PASSTHROUGH,
} slot_hold_mode_t;

static slot_hold_mode_t slot_hold_mode;
static uint8_t held_slot;
static uint16_t held_slot_keycode;
static uint32_t held_slot_deadline;

static void render_enhancement(void);

#if NUPHYBAR_DIAGNOSTICS_ENABLE
static void write_u32_le(uint8_t *bytes, uint32_t value) {
    bytes[0] = (uint8_t)value;
    bytes[1] = (uint8_t)(value >> 8);
    bytes[2] = (uint8_t)(value >> 16);
    bytes[3] = (uint8_t)(value >> 24);
}
#endif

#if NUPHYBAR_DIAGNOSTICS_ENABLE
static agent_state_t usb_agent_state(uint8_t state) {
    switch (state) {
        case NUPHYBAR_THINKING: return AGENT_WORKING;
        case NUPHYBAR_REQUIRES_INPUT: return AGENT_WAITING;
        case NUPHYBAR_ERROR: return AGENT_ATTENTION;
        default: return AGENT_OFF;
    }
}

static void mirror_usb_state(uint32_t now) {
    agent_light_state_t *mirror = &agent_light_transport.state;
    memset(mirror, 0, sizeof(*mirror));
    mirror->selected_key = AGENT_LIGHT_SELECTED_NONE;
    if (nuphybar_v3_state.mode == NUPHYBAR_ACTIVE) {
        mirror->synced = true;
        mirror->last_update_ms = now;
        mirror->active_key_count = NUPHYBAR_V3_KEY_COUNT;
        if (nuphybar_v3_state.features & NUPHYBAR_FEATURE_SLOT_LIGHTS)
            mirror->features |= AGENT_LIGHT_FEATURE_SLOT_LIGHTS;
        if (nuphybar_v3_state.features & NUPHYBAR_FEATURE_STATUS_BAR)
            mirror->features |= AGENT_LIGHT_FEATURE_STATUS_BAR;
        if (nuphybar_v3_state.features & NUPHYBAR_FEATURE_TASK_SWITCHING)
            mirror->features |= AGENT_LIGHT_FEATURE_TASK_SWITCHING;
        if (nuphybar_v3_state.selected_key < NUPHYBAR_V3_KEY_COUNT)
            mirror->selected_key = nuphybar_v3_state.selected_key;
        for (uint8_t key = 0; key < NUPHYBAR_V3_KEY_COUNT; key++) {
            if (!nuphybar_v3_key_managed(&nuphybar_v3_state, key)) continue;
            uint8_t source = nuphybar_v3_state.states[key];
            mirror->keys[key] = usb_agent_state(source);
            if (source == NUPHYBAR_COMPLETE || source == NUPHYBAR_ERROR) {
                mirror->events[key].active = true;
                mirror->events[key].type = source == NUPHYBAR_COMPLETE
                    ? AGENT_EVENT_COMPLETE : AGENT_EVENT_ERROR;
                mirror->events[key].deadline = nuphybar_v3_state.lease_deadline;
            }
        }
        return;
    }
    if (nuphybar_state.mode != NUPHYBAR_ACTIVE) return;
    mirror->synced = true;
    mirror->last_update_ms = now;
    mirror->active_key_count = nuphybar_state.active_key_count;
    if (nuphybar_state.features & NUPHYBAR_FEATURE_SLOT_LIGHTS)
        mirror->features |= AGENT_LIGHT_FEATURE_SLOT_LIGHTS;
    if (nuphybar_state.features & NUPHYBAR_FEATURE_STATUS_BAR)
        mirror->features |= AGENT_LIGHT_FEATURE_STATUS_BAR;
    if (nuphybar_state.features & NUPHYBAR_FEATURE_TASK_SWITCHING)
        mirror->features |= AGENT_LIGHT_FEATURE_TASK_SWITCHING;
    if (nuphybar_state.selected_slot < NUPHYBAR_SLOT_COUNT)
        mirror->selected_key = nuphybar_state.selected_slot;
    for (uint8_t slot = 0; slot < NUPHYBAR_SLOT_COUNT; slot++) {
        uint8_t source = nuphybar_state.slots[slot];
        mirror->keys[slot] = usb_agent_state(source);
        if (source == NUPHYBAR_COMPLETE || source == NUPHYBAR_ERROR) {
            mirror->events[slot].active = true;
            mirror->events[slot].type = source == NUPHYBAR_COMPLETE
                ? AGENT_EVENT_COMPLETE : AGENT_EVENT_ERROR;
            mirror->events[slot].deadline = nuphybar_state.lease_deadline;
        }
    }
}

static void capture_usb_render_proof(uint8_t slot, uint32_t now,
                                     agent_render_proof_t *proof) {
    memset(proof, 0, sizeof(*proof));
    proof->slot = slot;
    proof->brightness_scale = (uint8_t)(nuphybar_state.brightness_level * 17u);
    if (slot >= NUPHYBAR_SLOT_COUNT ||
        !nuphybar_slot_color(&nuphybar_state, slot, now, &proof->rgb_after_scale)) {
        proof->owner = AGENT_RENDER_OWNER_FACTORY;
        proof->effect = AGENT_RENDER_EFFECT_FACTORY;
        agent_light_store_render_proof(&agent_light_transport, proof);
        return;
    }
    proof->owner = AGENT_RENDER_OWNER_AGENT;
    proof->semantic_state = usb_agent_state(nuphybar_state.slots[slot]);
    proof->selected = nuphybar_state.selected_slot == slot;
    proof->effect = proof->selected ? AGENT_RENDER_EFFECT_BREATHE
                                    : AGENT_RENDER_EFFECT_STEADY;
    if (!proof->selected && nuphybar_slot_is_releasing(
            &nuphybar_state.selection_transition, slot, now))
        proof->effect = AGENT_RENDER_EFFECT_RELEASE_FADE;
    proof->layer = proof->selected ? AGENT_RENDER_LAYER_SELECTED_OVERLAY
                                   : AGENT_RENDER_LAYER_BASE;
    switch (nuphybar_state.slots[slot]) {
        case NUPHYBAR_THINKING:
            proof->rgb_before_scale = (nuphybar_rgb_t){48, 79, 255}; break;
        case NUPHYBAR_COMPLETE:
            proof->event_active = true;
            proof->event_type = AGENT_EVENT_COMPLETE;
            proof->layer = proof->selected ? AGENT_RENDER_LAYER_SELECTED_OVERLAY
                                           : AGENT_RENDER_LAYER_EVENT;
            proof->rgb_before_scale = (nuphybar_rgb_t){0, 255, 76}; break;
        case NUPHYBAR_REQUIRES_INPUT:
            proof->rgb_before_scale = (nuphybar_rgb_t){255, 109, 0}; break;
        case NUPHYBAR_ERROR:
            proof->event_active = true;
            proof->event_type = AGENT_EVENT_ERROR;
            proof->layer = proof->selected ? AGENT_RENDER_LAYER_SELECTED_OVERLAY
                                           : AGENT_RENDER_LAYER_EVENT;
            proof->rgb_before_scale = (nuphybar_rgb_t){255, 0, 51}; break;
        default:
            proof->rgb_before_scale = (nuphybar_rgb_t){
                NUPHYBAR_IDLE_CHANNEL,
                NUPHYBAR_IDLE_CHANNEL,
                NUPHYBAR_IDLE_CHANNEL,
            };
            break;
    }
    if (agent_light_transport.diagnostic_mode &&
        agent_light_transport.diagnostic_renderer_wrong_color_slot == slot) {
        proof->semantic_state = proof->semantic_state == AGENT_OFF
            ? AGENT_WORKING : AGENT_OFF;
        proof->rgb_before_scale = (nuphybar_rgb_t){128, 32, 160};
        proof->rgb_after_scale.red = (uint8_t)(
            ((uint16_t)proof->rgb_before_scale.red * proof->brightness_scale) / 255u);
        proof->rgb_after_scale.green = (uint8_t)(
            ((uint16_t)proof->rgb_before_scale.green * proof->brightness_scale) / 255u);
        proof->rgb_after_scale.blue = (uint8_t)(
            ((uint16_t)proof->rgb_before_scale.blue * proof->brightness_scale) / 255u);
    }
    agent_light_store_render_proof(&agent_light_transport, proof);
}

static bool handle_usb_diagnostic(uint8_t *data, uint8_t length) {
    if (data[2] != NUPHYBAR_VIA_VALUE_DIAGNOSTIC ||
        data[0] != id_custom_set_value) return false;
    if (length != NUPHYBAR_RAW_REPORT_SIZE ||
        data[31] != nuphybar_crc8(data, 31)) {
        data[0] = id_unhandled;
        agent_light_transport.rejected_packets++;
        agent_light_transport.rejected_packets_by_reason[
            AGENT_REJECT_DIAGNOSTIC_REQUEST]++;
        return true;
    }
    uint8_t kind = data[3];
    uint8_t option = data[4];
    uint8_t nonce = data[5];
    uint32_t now = timer_read32();
    memset(&data[3], 0, 28);
    if (kind == 0u) {
        agent_light_transport.diagnostic_mode = true;
        agent_light_transport.diagnostic_capture_id = nonce;
        agent_light_transport.diagnostic_mode_deadline = now + 60000u;
    } else if (kind == 4u) {
        agent_light_transport.diagnostic_mode = false;
        agent_light_transport.diagnostic_retain_expired_event_slot =
            AGENT_LIGHT_SELECTED_NONE;
        agent_light_transport.diagnostic_renderer_wrong_color_slot =
            AGENT_LIGHT_SELECTED_NONE;
        pending_render_proof = false;
        diagnostic_counter_snapshot_active = false;
        data[31] = nuphybar_crc8(data, 31);
        return true;
    } else if ((!agent_light_transport.diagnostic_mode && kind != 3u) ||
               option >= AGENT_LIGHT_KEY_COUNT) {
        data[0] = id_unhandled;
        agent_light_transport.rejected_packets++;
        agent_light_transport.rejected_packets_by_reason[
            AGENT_REJECT_DIAGNOSTIC_REQUEST]++;
        return true;
    }
    agent_light_transport.diagnostic_mode_deadline = now + 60000u;
    mirror_usb_state(now);
    if (kind == 0u || kind == 1u) {
        if (kind == 1u) {
            pending_render_proof = true;
            pending_render_nonce = nonce;
            capture_usb_render_proof(option, now, &pending_render_snapshot);
        }
        agent_diagnostic_state_proof_payload(&agent_light_transport, now, &data[3]);
    } else if (kind == 2u && pending_render_proof &&
               pending_render_nonce == nonce && pending_render_snapshot.slot == option) {
        agent_diagnostic_render_proof_payload(&pending_render_snapshot, &data[3]);
        pending_render_proof = false;
    } else if (kind == 3u && option < AGENT_DIAGNOSTIC_COUNTER_PAGE_COUNT) {
        if (option == 0u) {
            agent_diagnostic_capture_counters(
                &agent_light_transport, &diagnostic_counter_snapshot);
            diagnostic_counter_snapshot_active = true;
            diagnostic_counter_snapshot_nonce = nonce;
        }
        if (!diagnostic_counter_snapshot_active ||
            diagnostic_counter_snapshot_nonce != nonce) {
            data[0] = id_unhandled;
            return true;
        }
        for (uint8_t index = 0; index < 7; index++)
            write_u32_le(&data[3u + index * 4u],
                         diagnostic_counter_snapshot.pages[option][index]);
        if (option == AGENT_DIAGNOSTIC_COUNTER_PAGE_COUNT - 1u)
            diagnostic_counter_snapshot_active = false;
    } else if (kind == 5u) {
        agent_light_transport.diagnostic_retain_expired_event_slot = option;
        agent_light_transport.state.events[option].active = true;
        agent_light_transport.state.events[option].type = AGENT_EVENT_CANCELLED;
        agent_light_transport.state.events[option].deadline = now - 1u;
    } else if (kind == 6u) {
        agent_light_transport.diagnostic_renderer_wrong_color_slot = option;
    } else {
        data[0] = id_unhandled;
        return true;
    }
    data[31] = nuphybar_crc8(data, 31);
    return true;
}
#endif

static bool fn_layer_active(void) {
    return layer_state_is(1) || layer_state_is(4);
}

static void render_left_battery(void) {
    uint8_t battery = dev_info.rf_baterry <= 100 ? dev_info.rf_baterry : 100;
    uint8_t segments = nuphybar_battery_segments(battery);
    nuphybar_rgb_t color = battery <= 20
        ? (nuphybar_rgb_t){0xff, 0x00, 0x00}
        : (battery <= 95 ? (nuphybar_rgb_t){0xff, 0x20, 0x00}
                         : (nuphybar_rgb_t){0x00, 0x80, 0x00});
    uint8_t level = side_light <= 5 ? side_light_table[side_light] : 255;
    nuphybar_apply_stock_side_brightness(&color, level);

    /* Left LEDs 64..68 run bottom to top. Keeping the lowest segments lit
     * makes the bar empty from top to bottom as battery charge falls. */
    for (uint8_t pixel = 0; pixel < 5; pixel++) {
        if (pixel < segments)
            rgb_matrix_set_color((uint8_t)(64 + pixel), color.red, color.green, color.blue);
        else
            rgb_matrix_set_color((uint8_t)(64 + pixel), 0, 0, 0);
    }
}

#if NUPHYBAR_DIAGNOSTICS_ENABLE
static void clear_diagnostic_receipt_state(void) {
    last_diagnostic_receipt_sequence = 0;
    diagnostic_receipt_pending = false;
    diagnostic_receipt_sequence = 0;
    diagnostic_receipt_kind = 0;
    diagnostic_receipt_digest = 0;
    diagnostic_queued_receipt_pending = false;
    diagnostic_queued_receipt_sequence = 0;
    diagnostic_queued_receipt_kind = 0;
    diagnostic_queued_receipt_digest = 0;
    diagnostic_frame_receipt_sequence = 0;
    diagnostic_frame_receipt_kind = 0;
    diagnostic_frame_receipt_digest = 0;
}

/* If a session boundary interrupts a receipt frame, put its value back into
 * the bounded pending queue. Ordinary usage never calls this path now, but
 * reconnect/mode-switch cancellation still must not manufacture a false
 * "sent" receipt. A newer pending value supersedes an interrupted older one. */
static void restore_diagnostic_receipt_frame(void) {
    if (diagnostic_queue_kind != DIAGNOSTIC_QUEUE_RECEIPT ||
        diagnostic_frame_receipt_sequence == 0u)
        return;
    if (!diagnostic_receipt_pending) {
        diagnostic_receipt_pending = true;
        diagnostic_receipt_sequence = diagnostic_frame_receipt_sequence;
        diagnostic_receipt_kind = diagnostic_frame_receipt_kind;
        diagnostic_receipt_digest = diagnostic_frame_receipt_digest;
    } else if (!diagnostic_queued_receipt_pending) {
        diagnostic_queued_receipt_pending = true;
        diagnostic_queued_receipt_sequence = diagnostic_frame_receipt_sequence;
        diagnostic_queued_receipt_kind = diagnostic_frame_receipt_kind;
        diagnostic_queued_receipt_digest = diagnostic_frame_receipt_digest;
    }
    diagnostic_frame_receipt_sequence = 0;
    diagnostic_frame_receipt_kind = 0;
    diagnostic_frame_receipt_digest = 0;
}
#endif

static void release_ble_usage(void) {
    if (!pending_ble_usage) return;
    del_key(pending_ble_usage);
    send_keyboard_report();
    pending_ble_usage = 0;
}

static void cancel_ble_chord(void) {
    if (chord_held) {
        for (uint8_t bit = 0; bit < 8; bit++)
            if (chord_held & (1u << bit)) del_key(0x9Du + bit);
        send_keyboard_report();
    }
    chord_held = 0;
    chord_active = false;
}

static void cancel_ble_usage_queue(void) {
    cancel_ble_chord();
#if NUPHYBAR_DIAGNOSTICS_ENABLE
    if (diagnostic_queue_kind != DIAGNOSTIC_QUEUE_NONE) {
        agent_light_transport.dropped_diagnostic_frames++;
        if (diagnostic_queue_kind == DIAGNOSTIC_QUEUE_HELLO) {
            diagnostic_hello_pending = true;
            diagnostic_hello_sent = false;
        } else if (diagnostic_queue_kind == DIAGNOSTIC_QUEUE_RECEIPT) {
            restore_diagnostic_receipt_frame();
        }
        diagnostic_queue_kind = DIAGNOSTIC_QUEUE_NONE;
    }
#else
    /* Keep the pending control-plane intent across an ordinary Agent Key or
     * battery usage preemption. The next idle housekeeping pass retries the
     * same HELLO/receipt instead of silently losing the v2 proof. */
    control_frame_active = false;
#endif
    deferred_ble_usage_pending = false;
    release_ble_usage();
    pending_ble_usage_count = 0;
    pending_ble_usage_index = 0;
    pending_ble_usage_gap = false;
}

#if NUPHYBAR_DIAGNOSTICS_ENABLE
static void abort_ble_diagnostic_queue(void) {
    /* END is an intentional session barrier, not congestion or data loss.
     * Release the currently held diagnostic usage and discard the rest of the
     * superseded frame plus any delayed ACK without incrementing
     * droppedDiagnosticFrames. */
    restore_diagnostic_receipt_frame();
    release_ble_usage();
    pending_ble_usage_count = 0;
    pending_ble_usage_index = 0;
    pending_ble_usage_gap = false;
    diagnostic_queue_kind = DIAGNOSTIC_QUEUE_NONE;
    deferred_ble_usage_pending = false;
    diagnostic_hello_pending = false;
    diagnostic_hello_sent = false;
    diagnostic_active_ack_pending = false;
    diagnostic_active_ack_queue_hello = false;
}
#endif

static void begin_ble_usage_with_hold(uint8_t usage, uint32_t hold_ms) {
    add_key(usage);
    send_keyboard_report();
    pending_ble_usage = usage;
    pending_ble_usage_deadline = timer_read32() + hold_ms;
}

static void begin_ble_usage(uint8_t usage) {
    begin_ble_usage_with_hold(usage, NUPHYBAR_BLE_USAGE_HOLD_MS);
}

static void queue_ble_usage(uint8_t usage) {
    if (chord_active) return;
#if NUPHYBAR_DIAGNOSTICS_ENABLE
    if (diagnostic_queue_kind != DIAGNOSTIC_QUEUE_NONE ||
        diagnostic_receipt_pending) {
        /* A framed receipt is the device-side commit proof. Keep it ahead of
         * key-path probes and legacy markers; replacing a held prefix with an
         * ordinary usage is what previously made the App time out every
         * snapshot even though the parser had committed it. */
        deferred_ble_usage_pending = true;
        deferred_ble_usage = usage;
        return;
    }
#else
    if (control_frame_active || control_receipt_pending) {
        deferred_ble_usage_pending = true;
        deferred_ble_usage = usage;
        return;
    }
#endif
    cancel_ble_usage_queue();
    begin_ble_usage(usage);
}

/* REGRESSION GUARD: Agent Key is interactive input, not telemetry. It must preempt a HELLO,
 * receipt, or proof frame instead of waiting hundreds of milliseconds behind
 * it. cancel_ble_usage_queue() restores an interrupted receipt/HELLO to its
 * pending slot, so the control plane resumes after this released key usage
 * without losing commit evidence. */
static void queue_ble_agent_key(uint8_t usage) {
    cancel_ble_usage_queue();
    begin_ble_usage(usage);
}

#if !NUPHYBAR_DIAGNOSTICS_ENABLE
static bool queue_ble_control_symbols(
    const uint8_t *symbols,
    uint8_t count,
    uint8_t kind,
    uint32_t sequence) {
    if (count == 0u || pending_ble_usage || pending_ble_usage_count ||
        pending_ble_usage_gap)
        return false;
    for (uint8_t index = 0; index < count; index++)
        pending_ble_usage_queue[index] =
            (uint8_t)(NUPHYBAR_BLE_AGENT_CONTROL_BASE + symbols[index]);
    pending_ble_usage_count = count;
    pending_ble_usage_index = 1;
    control_frame_active = true;
    control_frame_kind = kind;
    control_frame_sequence = sequence;
    begin_ble_usage_with_hold(
        pending_ble_usage_queue[0], NUPHYBAR_CONTROL_USAGE_HOLD_MS);
    return true;
}

static void note_control_commit_receipt(void) {
    uint8_t kind = (uint8_t)agent_light_transport.last_commit_kind;
    if (kind == AGENT_COMMIT_V3_STATE && agent_light_transport.v3.state.mode != NUPHYBAR_ACTIVE) return;
    if (!agent_light_transport.v2_supported ||
        (kind != AGENT_COMMIT_V2_CONFIGURATION &&
        kind != AGENT_COMMIT_V2_SNAPSHOT && kind != AGENT_COMMIT_V3_STATE)
    )
        return;

    uint32_t sequence = agent_light_transport.commit_sequence;
    if (sequence == 0u || sequence == last_control_receipt_sequence ||
        (control_receipt_pending && sequence == control_receipt_sequence) ||
        (control_queued_receipt_pending &&
         sequence == control_queued_receipt_sequence))
        return;

    uint16_t digest = kind == AGENT_COMMIT_V3_STATE ? agent_light_transport.v3.digest : kind == AGENT_COMMIT_V2_CONFIGURATION
        ? agent_light_v2_configuration_digest(&agent_light_transport.v2_state)
        : agent_light_v2_state_digest(&agent_light_transport.v2_state);
    if (!control_receipt_pending) {
        control_receipt_pending = true;
        control_receipt_sequence = sequence;
        control_receipt_kind = kind;
        control_receipt_digest = digest;
    } else if (!control_queued_receipt_pending) {
        control_queued_receipt_pending = true;
        control_queued_receipt_sequence = sequence;
        control_queued_receipt_kind = kind;
        control_queued_receipt_digest = digest;
    } else {
        /* A host may coalesce several state updates while the descriptor
         * carries a receipt. Preserve the newest proof in the bounded second
         * slot; ordinary deltas do not consume receipt capacity. */
        control_queued_receipt_sequence = sequence;
        control_queued_receipt_kind = kind;
        control_queued_receipt_digest = digest;
    }
}
#endif

#if NUPHYBAR_DIAGNOSTICS_ENABLE
static void note_diagnostic_commit_receipt(void) {
    uint8_t kind = (uint8_t)agent_light_transport.last_commit_kind;
    if (kind == AGENT_COMMIT_V3_STATE && agent_light_transport.v3.state.mode != NUPHYBAR_ACTIVE) return;
    if (!agent_light_transport.v2_supported ||
        (kind != AGENT_COMMIT_V2_CONFIGURATION &&
         kind != AGENT_COMMIT_V2_SNAPSHOT && kind != AGENT_COMMIT_V3_STATE))
        return;

    uint32_t sequence = agent_light_transport.commit_sequence;
    if (sequence == 0u || sequence == last_diagnostic_receipt_sequence ||
        (diagnostic_frame_receipt_sequence != 0u &&
         sequence == diagnostic_frame_receipt_sequence) ||
        (diagnostic_receipt_pending && sequence == diagnostic_receipt_sequence) ||
        (diagnostic_queued_receipt_pending &&
         sequence == diagnostic_queued_receipt_sequence))
        return;

    uint16_t digest = kind == AGENT_COMMIT_V3_STATE ? agent_light_transport.v3.digest : kind == AGENT_COMMIT_V2_CONFIGURATION
        ? agent_light_v2_configuration_digest(&agent_light_transport.v2_state)
        : agent_light_v2_state_digest(&agent_light_transport.v2_state);
    if (!diagnostic_receipt_pending) {
        diagnostic_receipt_pending = true;
        diagnostic_receipt_sequence = sequence;
        diagnostic_receipt_kind = kind;
        diagnostic_receipt_digest = digest;
    } else if (!diagnostic_queued_receipt_pending) {
        diagnostic_queued_receipt_pending = true;
        diagnostic_queued_receipt_sequence = sequence;
        diagnostic_queued_receipt_kind = kind;
        diagnostic_queued_receipt_digest = digest;
    } else {
        /* Commit sequence is monotonic within a session. If the host sends
         * several snapshots while a low-rate frame is draining, retain only
         * the newest queued proof; the App coalesces superseded snapshots. */
        diagnostic_queued_receipt_sequence = sequence;
        diagnostic_queued_receipt_kind = kind;
        diagnostic_queued_receipt_digest = digest;
    }
}

static bool queue_ble_diagnostic_symbols(
    const uint8_t *symbols,
    uint8_t count,
    diagnostic_queue_kind_t kind) {
    if (pending_ble_usage || pending_ble_usage_count || pending_ble_usage_gap) {
        agent_light_transport.dropped_diagnostic_frames++;
        return false;
    }
    for (uint8_t index = 0; index < count; index++)
        pending_ble_usage_queue[index] =
            (uint8_t)(NUPHYBAR_BLE_AGENT_DIAGNOSTIC_BASE + symbols[index]);
    pending_ble_usage_count = count;
    pending_ble_usage_index = 1;
    diagnostic_queue_kind = kind;
    begin_ble_usage_with_hold(
        pending_ble_usage_queue[0], NUPHYBAR_DIAGNOSTIC_USAGE_HOLD_MS);
    return true;
}
#endif

static void queue_ble_active_ack_with_battery(bool queue_hello) {
#if NUPHYBAR_DIAGNOSTICS_ENABLE
    if (diagnostic_queue_kind != DIAGNOSTIC_QUEUE_NONE ||
        diagnostic_receipt_pending) {
        /* Snapshot commits and periodic recovery can arrive while a long
         * State/Counters frame is being emitted. ACK is important but may be
         * delayed; cancelling the in-flight frame creates an undecodable old
         * prefix followed by a new response. */
        diagnostic_active_ack_pending = true;
        diagnostic_active_ack_queue_hello |= queue_hello;
        return;
    }
    diagnostic_active_ack_pending = false;
    diagnostic_active_ack_queue_hello = false;
#else
    if (control_frame_active || control_receipt_pending) {
        /* Do not tear an in-flight production HELLO/receipt into an
         * undecodable prefix. The active ACK is retried immediately after the
         * control frame drains. */
        control_active_ack_pending = true;
        control_hello_pending |= queue_hello;
        return;
    }
#endif
    uint8_t battery = dev_info.rf_baterry <= 100 ? dev_info.rf_baterry : 100;
    cancel_ble_usage_queue();
    pending_ble_usage_queue[0] = NUPHYBAR_BLE_ACTIVE_ACK_USAGE;
    pending_ble_usage_queue[1] = (uint8_t)(NUPHYBAR_BLE_BATTERY_DIGIT_BASE + battery / 100u);
    pending_ble_usage_queue[2] = (uint8_t)(NUPHYBAR_BLE_BATTERY_DIGIT_BASE + (battery / 10u) % 10u);
    pending_ble_usage_queue[3] = (uint8_t)(NUPHYBAR_BLE_BATTERY_DIGIT_BASE + battery % 10u);
    pending_ble_usage_queue[4] = (uint8_t)(NUPHYBAR_BLE_BATTERY_DIGIT_BASE +
        ((dev_info.rf_charge & 0x01u) ? 1u : 0u));
#if NUPHYBAR_DIAGNOSTICS_ENABLE
    pending_ble_usage_queue[5] = (uint8_t)(NUPHYBAR_BLE_AGENT_DIAGNOSTIC_BASE +
        agent_light_diagnostic_code(&agent_light_transport));
    pending_ble_usage_count = 6;
#else
    pending_ble_usage_count = 5;
#endif
    pending_ble_usage_index = 1;
    last_battery_telemetry = timer_read32();
    begin_ble_usage(pending_ble_usage_queue[0]);
#if NUPHYBAR_DIAGNOSTICS_ENABLE
    if (queue_hello) {
        /* A host can attach or restart without power-cycling the keyboard.
         * Queue a fresh HELLO after every committed Agent snapshot ACK so
         * capability discovery is scoped to the current host session rather
         * than once per MCU boot. Periodic battery ACKs must not restart it. */
        diagnostic_hello_pending = true;
        diagnostic_hello_sent = false;
        diagnostic_hello_nonce = 0;
    }
#else
    if (queue_hello)
        control_hello_pending = true;
#endif
}

#if NUPHYBAR_DIAGNOSTICS_ENABLE
static void service_agent_diagnostics(uint32_t now) {
    if (chord_active) return;
    if (agent_light_transport.diagnostic_abort_requested) {
        /* END is acknowledged only after the previous diagnostic queue has
         * actually been preempted. Echoing its nonce in HELLO gives the host a
         * loss-detecting session barrier instead of relying on a fixed delay. */
        uint8_t barrier_nonce = agent_light_transport.diagnostic_request.nonce;
        abort_ble_diagnostic_queue();
        pending_render_proof = false;
        diagnostic_counter_snapshot_active = false;
        agent_light_transport.has_diagnostic_request = false;
        agent_light_transport.diagnostic_abort_requested = false;
        diagnostic_hello_nonce = barrier_nonce;
        diagnostic_hello_pending = true;
        return;
    }
    if (pending_ble_usage || pending_ble_usage_count || pending_ble_usage_gap) return;

    uint8_t symbols[AGENT_DIAGNOSTIC_MAX_SYMBOLS];
    uint8_t count = 0;
    if (diagnostic_hello_pending) {
        count = agent_diagnostic_encode_hello(
            &agent_light_transport, diagnostic_hello_nonce, symbols, sizeof(symbols));
        if (count && queue_ble_diagnostic_symbols(
            symbols, count, DIAGNOSTIC_QUEUE_HELLO)) {
            diagnostic_hello_pending = false;
        }
        return;
    }

    /* Commit receipts are the small, authoritative control-plane proof. They
     * must drain before optional state/counter/render pages or a low-rate
     * diagnostic capture can starve the App's v2 authority handshake. */
    if (diagnostic_receipt_pending) {
        uint32_t sequence = diagnostic_receipt_sequence;
        uint8_t kind = diagnostic_receipt_kind;
        uint16_t digest = diagnostic_receipt_digest;
        count = agent_diagnostic_encode_commit_receipt_values(
            sequence, kind, digest, 0xffu,
            agent_light_transport.diagnostic_capture_id,
            symbols, sizeof(symbols));
        if (count && queue_ble_diagnostic_symbols(
            symbols, count, DIAGNOSTIC_QUEUE_RECEIPT)) {
            diagnostic_frame_receipt_sequence = sequence;
            diagnostic_frame_receipt_kind = kind;
            diagnostic_frame_receipt_digest = digest;
            diagnostic_receipt_pending = false;
            if (diagnostic_queued_receipt_pending) {
                diagnostic_receipt_pending = true;
                diagnostic_receipt_sequence = diagnostic_queued_receipt_sequence;
                diagnostic_receipt_kind = diagnostic_queued_receipt_kind;
                diagnostic_receipt_digest = diagnostic_queued_receipt_digest;
                diagnostic_queued_receipt_pending = false;
                diagnostic_queued_receipt_sequence = 0;
                diagnostic_queued_receipt_kind = 0;
                diagnostic_queued_receipt_digest = 0;
            }
        }
        return;
    }

    if (diagnostic_active_ack_pending) {
        bool queue_hello = diagnostic_active_ack_queue_hello;
        queue_ble_active_ack_with_battery(queue_hello);
        return;
    }

    agent_diagnostic_request_t request;
    if (agent_light_take_diagnostic_request(&agent_light_transport, &request)) {
        if (request.kind == 1u) {
            pending_render_proof = true;
            pending_render_nonce = request.nonce;
            agent_light_render_proof(
                &agent_light_transport, request.option, now,
                &pending_render_snapshot);
        }
        if (request.kind <= 2u) {
            count = agent_diagnostic_encode_state_proof(
                &agent_light_transport, now, request.nonce, symbols, sizeof(symbols));
        } else if (request.kind == 3u) {
            if (request.option == 0u) {
                agent_diagnostic_capture_counters(
                    &agent_light_transport, &diagnostic_counter_snapshot);
                diagnostic_counter_snapshot_active = true;
                diagnostic_counter_snapshot_nonce = request.nonce;
            }
            if (diagnostic_counter_snapshot_active &&
                request.nonce == diagnostic_counter_snapshot_nonce) {
                count = agent_diagnostic_encode_counter_snapshot(
                    &diagnostic_counter_snapshot, request.option, request.nonce,
                    symbols, sizeof(symbols));
                if (request.option == AGENT_DIAGNOSTIC_COUNTER_PAGE_COUNT - 1u && count)
                    diagnostic_counter_snapshot_active = false;
            }
        }
        if (count) queue_ble_diagnostic_symbols(
            symbols, count, DIAGNOSTIC_QUEUE_PROOF);
        return;
    }

    if (pending_render_proof) {
        count = agent_diagnostic_encode_render_snapshot(
            &pending_render_snapshot, pending_render_nonce,
            symbols, sizeof(symbols));
        if (count && queue_ble_diagnostic_symbols(
            symbols, count, DIAGNOSTIC_QUEUE_PROOF))
            pending_render_proof = false;
        return;
    }

}
#endif

static void service_ble_usage(void) {
    uint32_t now = timer_read32();
    if (chord_active && (dev_info.link_mode == LINK_USB || dev_info.rf_state != RF_CONNECT))
        cancel_ble_chord();
    if (chord_active) {
        if ((int32_t)(now - chord_deadline) < 0) return;
        if (chord_held) {
            for (uint8_t bit = 0; bit < 8; bit++)
                if (chord_held & (1u << bit)) del_key(0x9Du + bit);
            send_keyboard_report();
            chord_held = 0;
            chord_deadline = now + 15u;
        } else if (chord_index < 13u) {
            chord_held = chord_masks[chord_index++];
            for (uint8_t bit = 0; bit < 8; bit++)
                if (chord_held & (1u << bit)) add_key(0x9Du + bit);
            send_keyboard_report();
            chord_deadline = now + 40u;
        } else chord_active = false;
        return;
    }
    if (pending_ble_usage && (int32_t)(now - pending_ble_usage_deadline) >= 0) {
        release_ble_usage();
        if (pending_ble_usage_index < pending_ble_usage_count) {
            pending_ble_usage_gap = true;
#if NUPHYBAR_DIAGNOSTICS_ENABLE
            pending_ble_usage_deadline = now + (
                diagnostic_queue_kind == DIAGNOSTIC_QUEUE_NONE
                    ? NUPHYBAR_BLE_USAGE_GAP_MS
                    : NUPHYBAR_DIAGNOSTIC_USAGE_GAP_MS);
#else
                pending_ble_usage_deadline = now + (control_frame_active
                    ? NUPHYBAR_CONTROL_USAGE_GAP_MS : NUPHYBAR_BLE_USAGE_GAP_MS);
#endif
        } else {
            bool drained_framed_queue = false;
            pending_ble_usage_count = 0;
            pending_ble_usage_index = 0;
#if NUPHYBAR_DIAGNOSTICS_ENABLE
            drained_framed_queue = diagnostic_queue_kind != DIAGNOSTIC_QUEUE_NONE;
            if (diagnostic_queue_kind == DIAGNOSTIC_QUEUE_HELLO) {
                diagnostic_hello_pending = false;
                diagnostic_hello_sent = true;
            } else if (diagnostic_queue_kind == DIAGNOSTIC_QUEUE_RECEIPT) {
                last_diagnostic_receipt_sequence = diagnostic_frame_receipt_sequence;
                diagnostic_frame_receipt_sequence = 0;
                diagnostic_frame_receipt_kind = 0;
                diagnostic_frame_receipt_digest = 0;
            }
            diagnostic_queue_kind = DIAGNOSTIC_QUEUE_NONE;
#else
            drained_framed_queue = control_frame_active;
            if (control_frame_active) {
                if (control_frame_kind == AGENT_CONTROL_HELLO) {
                    control_hello_pending = false;
                } else if (control_frame_kind == AGENT_CONTROL_COMMIT_RECEIPT &&
                           control_frame_sequence == control_receipt_sequence) {
                    last_control_receipt_sequence = control_frame_sequence;
                    if (control_queued_receipt_pending) {
                        control_receipt_sequence = control_queued_receipt_sequence;
                        control_receipt_kind = control_queued_receipt_kind;
                        control_receipt_digest = control_queued_receipt_digest;
                        control_queued_receipt_pending = false;
                    } else {
                        control_receipt_pending = false;
                    }
                }
                control_frame_active = false;
            }
#endif
            if (drained_framed_queue && deferred_ble_usage_pending) {
                uint8_t usage = deferred_ble_usage;
                deferred_ble_usage_pending = false;
                begin_ble_usage(usage);
            }
        }
    } else if (!pending_ble_usage && pending_ble_usage_gap &&
               (int32_t)(now - pending_ble_usage_deadline) >= 0) {
        pending_ble_usage_gap = false;
        uint8_t usage = pending_ble_usage_queue[pending_ble_usage_index++];
#if NUPHYBAR_DIAGNOSTICS_ENABLE
        if (diagnostic_queue_kind == DIAGNOSTIC_QUEUE_NONE)
            begin_ble_usage(usage);
        else
            begin_ble_usage_with_hold(usage, NUPHYBAR_DIAGNOSTIC_USAGE_HOLD_MS);
#else
        begin_ble_usage_with_hold(usage, control_frame_active
            ? NUPHYBAR_CONTROL_USAGE_HOLD_MS : NUPHYBAR_BLE_USAGE_HOLD_MS);
#endif
    }
}

#if !NUPHYBAR_DIAGNOSTICS_ENABLE
static void service_ble_control(void) {
    if (chord_active) return;
    if (pending_ble_usage || pending_ble_usage_count || pending_ble_usage_gap ||
        control_frame_active)
        return;

    uint8_t symbols[AGENT_CONTROL_MAX_SYMBOLS];
    if (control_hello_pending) {
        uint8_t count = agent_control_encode_hello(
            &agent_light_transport, 0, symbols, sizeof(symbols));
        if (count) (void)queue_ble_control_symbols(
            symbols, count, AGENT_CONTROL_HELLO, 0);
        return;
    }
    if (control_receipt_pending) {
        uint32_t sequence = control_receipt_sequence;
        uint8_t count = agent_control_encode_commit_receipt_values(
            sequence, control_receipt_kind, control_receipt_digest,
            0, symbols, sizeof(symbols));
        if (count) (void)queue_ble_control_symbols(
            symbols, count, AGENT_CONTROL_COMMIT_RECEIPT, sequence);
        return;
    }
    if (control_active_ack_pending) {
        control_active_ack_pending = false;
        queue_ble_active_ack_with_battery(false);
    }
}
#endif

static void ensure_initialized(void) {
    if (nuphybar_initialized) return;
    nuphybar_state_init(&nuphybar_state);
    nuphybar_v3_state_init(&nuphybar_v3_state);
    nuphybar_ble_init(&nuphybar_ble_receiver);
    agent_light_transport_init(&agent_light_transport, AGENT_WIRE_AUTO);
#if !NUPHYBAR_DIAGNOSTICS_ENABLE
    reset_ble_control_session();
#endif
    /* Capability discovery must not depend on the first compact snapshot.
     * The new App can switch to v2 as soon as the BLE session is ready, while
     * an older App simply ignores this optional HELLO byte. */
#if NUPHYBAR_DIAGNOSTICS_ENABLE
    diagnostic_hello_pending = true;
#endif
    /* Both production and diagnostics HELLO must identify real MCU boots the
     * same way. This is the only per-boot EEPROM write; heartbeat and snapshot
     * traffic never touches the record. */
    hardware_id_t hardware_id = get_hardware_id();
    uint16_t boot_seed = agent_diagnostic_crc16(
        (const uint8_t *)&hardware_id, (uint8_t)sizeof(hardware_id));
    uint32_t boot_record;
    agent_light_transport.firmware_boot_id = agent_diagnostic_next_boot_id(
        eeconfig_read_kb(), boot_seed, &boot_record);
    eeconfig_update_kb(boot_record);
    diagnostic_boot_record = boot_record;
    nuphybar_initialized = true;
}

#if NUPHYBAR_DIAGNOSTICS_ENABLE
static void persist_ble_session_summary(void) {
    if (agent_light_transport.observed_raw_changes == 0u &&
        agent_light_transport.wake_count == 0u &&
        agent_light_transport.accepted_packets == 0u &&
        agent_light_transport.rejected_packets == 0u) return;
    uint8_t summary = 0u;
    if (agent_light_transport.observed_raw_changes) summary |= AGENT_DIAGNOSTIC_BLE_RAW_SEEN;
    if (agent_light_transport.wake_count) summary |= AGENT_DIAGNOSTIC_BLE_WAKE_QUALIFIED;
    if (agent_light_transport.accepted_packets) summary |= AGENT_DIAGNOSTIC_BLE_PACKET_ACCEPTED;
    if (agent_light_transport.committed_snapshots ||
        agent_light_transport.v2_committed_snapshots)
        summary |= AGENT_DIAGNOSTIC_BLE_SNAPSHOT_COMMITTED;
    if (agent_light_transport.rejected_packets) summary |= AGENT_DIAGNOSTIC_BLE_PACKET_REJECTED;
    if (agent_light_transport.capability == AGENT_WIRE_SAFE_5BIT)
        summary |= AGENT_DIAGNOSTIC_BLE_SAFE_CAPABILITY;
    else if (agent_light_transport.capability == AGENT_WIRE_FULL_8BIT)
        summary |= AGENT_DIAGNOSTIC_BLE_FULL_CAPABILITY;
    if (summary == agent_diagnostic_boot_summary(diagnostic_boot_record)) return;
    diagnostic_boot_record = agent_diagnostic_update_boot_summary(
        diagnostic_boot_record, agent_light_transport.firmware_boot_id, summary);
    eeconfig_update_kb(diagnostic_boot_record);
}
#endif

static uint8_t physical_position(const keyrecord_t *record) {
    return (uint8_t)((uint16_t)record->event.key.row * NUPHYBAR_MATRIX_COLUMNS +
                     record->event.key.col);
}

static int8_t physical_slot(uint16_t keycode, const keyrecord_t *record) {
    if (record->event.key.row == 1 && record->event.key.col >= 1 &&
        record->event.key.col <= AGENT_LIGHT_KEY_COUNT)
        return (int8_t)(record->event.key.col - 1);
    /* NuPhy's runtime matrix metadata has differed between firmware branches.
     * Keep the physical mapping above, but also recognize the ordinary number
     * keycodes so a controlled key can never silently fall through. */
    if (keycode >= KC_1 && keycode <= KC_9) return (int8_t)(keycode - KC_1);
    if (keycode == KC_0) return 9;
    return -1;
}

static void send_agent_key(uint8_t slot) {
    if (dev_info.link_mode != LINK_USB) {
        if (agent_light_transport.v3.state.mode == NUPHYBAR_ACTIVE) {
            cancel_ble_usage_queue();
            for (uint8_t index = 0; index < 6u; index++)
                if (keyboard_report->keys[index]) return;
            agent_wire_v3_event(slot, agent_light_transport.v3.state.generation,
                                ++chord_sequence, agent_light_transport.firmware_boot_id, chord_masks);
            chord_index = 0;
            chord_active = true;
            chord_deadline = timer_read32();
            return;
        }
        if (slot >= NUPHYBAR_SLOT_COUNT) return;
        queue_ble_agent_key((uint8_t)(NUPHYBAR_BLE_AGENT_USAGE_BASE + slot));
        return;
    }
    uint8_t report[NUPHYBAR_RAW_REPORT_SIZE] = {0};
    report[0] = NUPHYBAR_EVENT_MAGIC;
    bool v3_active = nuphybar_v3_state.mode == NUPHYBAR_ACTIVE;
    report[1] = v3_active ? NUPHYBAR_V3_VERSION : NUPHYBAR_VERSION;
    report[2] = NUPHYBAR_EVENT_AGENT_KEY;
    report[3] = slot;
    uint32_t generation = v3_active
        ? nuphybar_v3_state.generation : nuphybar_state.generation;
    report[4] = (uint8_t)generation;
    report[5] = (uint8_t)(generation >> 8);
    report[6] = (uint8_t)(generation >> 16);
    report[7] = (uint8_t)(generation >> 24);
    report[NUPHYBAR_RAW_REPORT_SIZE - 1] = nuphybar_crc8(
        report, NUPHYBAR_RAW_REPORT_SIZE - 1);
    raw_hid_send(report, NUPHYBAR_RAW_REPORT_SIZE);
}

static bool slot_is_controlled(uint8_t slot) {
    if (dev_info.link_mode != LINK_USB) {
        nuphybar_v3_tick(&agent_light_transport.v3.state, timer_read32());
        if (agent_light_transport.v3.claimed && agent_light_transport.v3.state.has_generation)
            return nuphybar_v3_key_actionable(&agent_light_transport.v3.state, slot);
        /* V2 is the production authority even in diagnostics-off builds. Do
         * not gate this branch on the diagnostics capability bit: the minimal
         * always-compiled control plane still provides HELLO and commit
         * receipts. Unassigned is intentionally not controlled; the App must
         * filter Codex Micro's transient all-empty remapping window before it
         * reaches this committed state. */
        if (agent_light_v2_authoritative(&agent_light_transport))
            return agent_light_v2_slot_controlled(&agent_light_transport, slot);
        /* Keep the legacy Agent Wire fallback usable for an older App, and
         * while a diagnostic capture explicitly owns the channel. Once a
         * compact snapshot has claimed BLE, follow that committed six-state
         * value instead; this keeps idle and unassigned distinct and makes a
         * reordered Complete slot select the same physical key as its LED. */
        if (!agent_light_transport.v2_supported &&
            agent_light_transport.state.synced &&
            (agent_light_transport.diagnostic_mode ||
             !nuphybar_ble_receiver.compact_authoritative)) {
            return (agent_light_transport.state.features & AGENT_LIGHT_FEATURE_SLOT_LIGHTS) &&
                slot < agent_light_transport.state.active_key_count;
        }
        return nuphybar_state.mode == NUPHYBAR_ACTIVE &&
            (nuphybar_state.features & NUPHYBAR_FEATURE_SLOT_LIGHTS) &&
            slot < NUPHYBAR_SLOT_COUNT &&
            slot < nuphybar_state.active_key_count &&
            nuphybar_state.slots[slot] != NUPHYBAR_UNASSIGNED;
    }
    if (nuphybar_v3_state.mode == NUPHYBAR_ACTIVE)
        return nuphybar_v3_key_actionable(&nuphybar_v3_state, slot);
    return nuphybar_state.mode == NUPHYBAR_ACTIVE &&
        (nuphybar_state.features & NUPHYBAR_FEATURE_SLOT_LIGHTS) &&
        slot < nuphybar_state.active_key_count &&
        slot < NUPHYBAR_SLOT_COUNT &&
        nuphybar_state.slots[slot] != NUPHYBAR_UNASSIGNED;
}

static bool ordinary_key_is_down(void) {
    for (uint8_t index = 0; index < 6u; index++) {
        uint8_t key = keyboard_report->keys[index];
        if (key && (key < 0x87u || key > 0xA4u)) return true;
    }
    return false;
}

static void fail_open_slot_hold(void) {
    if (slot_hold_mode == SLOT_HOLD_PENDING) {
        register_code16(held_slot_keycode);
        slot_hold_mode = SLOT_HOLD_PASSTHROUGH;
    }
}

static void service_slot_hold(void) {
    if (slot_hold_mode != SLOT_HOLD_PENDING) return;
    uint32_t now = timer_read32();
    nuphybar_tick(&nuphybar_state, now);
    nuphybar_v3_tick(&nuphybar_v3_state, now);
    if (!slot_is_controlled(held_slot)) {
        fail_open_slot_hold();
        return;
    }
    if ((int32_t)(timer_read32() - held_slot_deadline) < 0) return;
    send_agent_key(held_slot);
    slot_hold_mode = SLOT_HOLD_SELECTED;
}

void via_custom_value_command_kb(uint8_t *data, uint8_t length) {
    ensure_initialized();
    if (length != NUPHYBAR_RAW_REPORT_SIZE || data[1] != id_custom_channel) {
        data[0] = id_unhandled;
        return;
    }

    if (data[2] == NUPHYBAR_VIA_VALUE_CAPABILITY && data[0] == id_custom_get_value) {
        memset(&data[3], 0, length - 3);
        data[3] = 'N';
        data[4] = 'B';
        data[5] = NUPHYBAR_VERSION;
        data[6] = NUPHYBAR_PACKET_SIZE;
        data[7] = 1; /* Air60 V2 ANSI USB Raw HID */
#if NUPHYBAR_DIAGNOSTICS_ENABLE
        data[8] = AGENT_DIAGNOSTIC_SCHEMA;
        write_u32_le(&data[9], AGENT_DIAGNOSTIC_FIRMWARE_BUILD_ID);
        data[13] = (uint8_t)agent_light_transport.firmware_boot_id;
        data[14] = (uint8_t)(agent_light_transport.firmware_boot_id >> 8);
        data[15] = 0x44; /* diagnostic metadata present */
        data[16] = agent_diagnostic_boot_summary(diagnostic_boot_record);
#endif
        /* Optional extension: the legacy v2 prefix above remains unchanged,
         * so older Apps keep working while newer Apps can opt into v3. */
        data[17] = 0x33;
        data[18] = NUPHYBAR_V3_VERSION;
        data[19] = NUPHYBAR_V3_PACKET_SIZE;
        data[20] = NUPHYBAR_V3_KEY_COUNT;
        return;
    }

#if NUPHYBAR_DIAGNOSTICS_ENABLE
    if (handle_usb_diagnostic(data, length)) return;
#endif

    if (data[2] != NUPHYBAR_VIA_VALUE_PACKET || data[0] != id_custom_set_value ||
        length < 3 + NUPHYBAR_PACKET_SIZE) {
        data[0] = id_unhandled;
        return;
    }

    if (data[4] == NUPHYBAR_V3_VERSION) {
        uint8_t acknowledgment[NUPHYBAR_V3_PACKET_SIZE];
        agent_light_transport.observed_raw_changes++;
        nuphybar_receive_result_t result = nuphybar_v3_receive(
            &nuphybar_v3_state, &data[3], timer_read32(), acknowledgment);
        if (result == NUPHYBAR_PACKET_INVALID) {
            agent_light_transport.rejected_packets++;
            fail_open_slot_hold();
            data[0] = id_unhandled;
            return;
        }
        if (nuphybar_v3_state.mode != NUPHYBAR_ACTIVE) fail_open_slot_hold();
        if (result == NUPHYBAR_PACKET_ACCEPTED) {
            // A new snapshot may remap this key to another task. A hold
            // started under the previous generation must not select it.
            if (data[5] == 1u) fail_open_slot_hold();
            nuphybar_fail_open(&nuphybar_state);
            agent_light_transport.accepted_packets++;
            agent_light_transport.committed_snapshots++;
            agent_light_transport.commit_sequence++;
            agent_light_transport.last_commit_kind = AGENT_COMMIT_SNAPSHOT;
            agent_light_transport.last_commit_tick = timer_read32();
            memcpy(&data[3], acknowledgment, sizeof(acknowledgment));
            data[23] = dev_info.rf_baterry <= 100 ? dev_info.rf_baterry : 100;
            data[24] = (dev_info.rf_charge & 0x01u) ? 1 : 0;
            data[25] = 0x42;
        }
        return;
    }

    uint8_t acknowledgment[NUPHYBAR_PACKET_SIZE];
    uint8_t old_trigger = nuphybar_state.trigger_position;
    agent_light_transport.observed_raw_changes++;
    nuphybar_receive_result_t result = nuphybar_receive(
        &nuphybar_state, &data[3], timer_read32(), acknowledgment);
    if (result == NUPHYBAR_PACKET_INVALID) {
        agent_light_transport.rejected_packets++;
        fail_open_slot_hold();
        data[0] = id_unhandled;
        return;
    }
    if (old_trigger != nuphybar_state.trigger_position ||
        nuphybar_state.mode != NUPHYBAR_ACTIVE) fail_open_slot_hold();
    if (result == NUPHYBAR_PACKET_ACCEPTED) {
        if (nuphybar_v3_state.mode == NUPHYBAR_ACTIVE) fail_open_slot_hold();
        nuphybar_v3_fail_open(&nuphybar_v3_state);
        agent_light_transport.accepted_packets++;
        agent_light_transport.committed_snapshots++;
        agent_light_transport.commit_sequence++;
        agent_light_transport.last_commit_kind = AGENT_COMMIT_SNAPSHOT;
        agent_light_transport.last_commit_tick = timer_read32();
        memcpy(&data[3], acknowledgment, sizeof(acknowledgment));
        data[19] = dev_info.rf_baterry <= 100 ? dev_info.rf_baterry : 100;
        data[20] = (dev_info.rf_charge & 0x01u) ? 1 : 0;
        data[21] = 0x42; /* battery telemetry present */
    }
}

bool pre_process_record_user(uint16_t keycode, keyrecord_t *record) {
    ensure_initialized();
    // Never consume boot-report slots or delay ordinary input during a chord.
    if (record->event.pressed && chord_active) cancel_ble_chord();
    int8_t slot = physical_slot(keycode, record);
#if NUPHYBAR_DIAGNOSTICS_ENABLE
    if (slot >= 0 && record->event.pressed && dev_info.link_mode != LINK_USB)
        queue_ble_usage(NUPHYBAR_BLE_KEYPATH_PROBE_USAGE);
#endif
    if (slot >= 0 && !record->event.pressed &&
        slot_hold_mode != SLOT_HOLD_IDLE && held_slot == (uint8_t)slot) {
        if (slot_hold_mode == SLOT_HOLD_PENDING) tap_code16(held_slot_keycode);
        else if (slot_hold_mode == SLOT_HOLD_PASSTHROUGH)
            unregister_code16(held_slot_keycode);
        slot_hold_mode = SLOT_HOLD_IDLE;
        return false;
    }

    if (slot_hold_mode == SLOT_HOLD_PENDING && record->event.pressed) {
        register_code16(held_slot_keycode);
        slot_hold_mode = SLOT_HOLD_PASSTHROUGH;
    }
    if (record->event.pressed && slot >= 0 &&
        slot_hold_mode == SLOT_HOLD_IDLE && slot_is_controlled((uint8_t)slot) &&
        !(agent_light_transport.v3.claimed && ordinary_key_is_down())) {
        held_slot = (uint8_t)slot;
        held_slot_keycode = keycode;
        held_slot_deadline = timer_read32() + NUPHYBAR_LONG_PRESS_MS;
        slot_hold_mode = SLOT_HOLD_PENDING;
        return false;
    }
    return true;
}

bool process_record_user(uint16_t keycode, keyrecord_t *record) {
    ensure_initialized();
    if (nuphybar_tick(&nuphybar_state, timer_read32())) fail_open_slot_hold();
    if (nuphybar_v3_tick(&nuphybar_v3_state, timer_read32())) fail_open_slot_hold();

    uint8_t position = physical_position(record);
    if (position == NUPHYBAR_FN_B_POSITION &&
        ((record->event.pressed && fn_layer_active()) ||
         (!record->event.pressed && left_battery_held))) {
        left_battery_held = record->event.pressed;
        return false;
    }
    return true;
}

bool rgb_matrix_indicators_user(void) {
    render_enhancement();
    return true;
}

void housekeeping_task_user(void) {
    ensure_initialized();
    service_ble_usage();
    service_slot_hold();
    uint32_t now = timer_read32();
    bool link_is_usb = dev_info.link_mode == LINK_USB;
    if (!has_previous_link_mode) {
        has_previous_link_mode = true;
        previous_link_was_usb = link_is_usb;
    } else if (previous_link_was_usb != link_is_usb) {
        /* USB and BLE share the same MCU-side Agent transport and LED
         * register. A mode switch is therefore a hard ownership boundary,
         * even when the radio reports RF_CONNECT continuously. Clear both
         * decoders and make the next BLE session advertise v2 afresh. */
        previous_link_was_usb = link_is_usb;
        nuphybar_fail_open(&nuphybar_state);
        nuphybar_v3_fail_open(&nuphybar_v3_state);
        nuphybar_ble_init(&nuphybar_ble_receiver);
        agent_light_release(&agent_light_transport);
        fail_open_slot_hold();
        cancel_ble_usage_queue();
#if NUPHYBAR_DIAGNOSTICS_ENABLE
        clear_diagnostic_receipt_state();
        if (!link_is_usb) {
            diagnostic_hello_pending = true;
            diagnostic_hello_sent = false;
            diagnostic_hello_nonce = 0;
        }
#else
        if (!link_is_usb) reset_ble_control_session();
#endif
    }
    if (dev_info.link_mode != LINK_USB) {
        if (dev_info.rf_state != RF_CONNECT) {
            nuphybar_fail_open(&nuphybar_state);
            nuphybar_v3_fail_open(&nuphybar_v3_state);
            nuphybar_ble_receiver.compact_authoritative = false;
            nuphybar_ble_init(&nuphybar_ble_receiver);
            agent_light_release(&agent_light_transport);
            fail_open_slot_hold();
            cancel_ble_usage_queue();
#if NUPHYBAR_DIAGNOSTICS_ENABLE
            clear_diagnostic_receipt_state();
            /* A reconnect may be a new App process. Re-advertise the v2
             * capability rather than relying on a HELLO sent during the old
             * BLE session. */
            diagnostic_hello_pending = true;
            diagnostic_hello_sent = false;
            diagnostic_hello_nonce = 0;
#else
            reset_ble_control_session();
#endif
        } else {
            uint32_t old_snapshot_count = agent_light_transport.committed_snapshots;
#if NUPHYBAR_DIAGNOSTICS_ENABLE
            uint32_t old_accepted_packets = agent_light_transport.accepted_packets;
#endif
            bool was_v2_authoritative =
                agent_light_v2_authoritative(&agent_light_transport);
            bool was_v2_supported = agent_light_transport.v2_supported;
            bool was_v3_active = ble_v3_was_active;
            uint32_t old_generation = nuphybar_state.generation;
            bool old_has_generation = nuphybar_state.has_generation;
            extern uint8_t nuphybar_rf_led_raw(void);
            agent_light_feed_raw_byte(
                &agent_light_transport, nuphybar_rf_led_raw(), now);
            bool agent_released = agent_light_tick(&agent_light_transport, now);
            ble_v3_was_active = agent_light_transport.v3.state.mode == NUPHYBAR_ACTIVE;
            if (was_v3_active && agent_light_transport.v3.state.mode != NUPHYBAR_ACTIVE) {
                cancel_ble_usage_queue();
#if NUPHYBAR_DIAGNOSTICS_ENABLE
                clear_diagnostic_receipt_state();
#else
                reset_ble_control_session();
#endif
            }
            if (agent_light_transport.v3.state.generation != ble_v3_input_generation ||
                (agent_light_transport.v3.claimed && agent_light_transport.v3.state.mode != NUPHYBAR_ACTIVE)) {
                ble_v3_input_generation = agent_light_transport.v3.state.generation;
                if (agent_light_transport.v3.state.mode == NUPHYBAR_ACTIVE) {
                    nuphybar_fail_open(&nuphybar_state);
                    nuphybar_ble_init(&nuphybar_ble_receiver);
                }
                fail_open_slot_hold();
                cancel_ble_chord();
            }
#if NUPHYBAR_DIAGNOSTICS_ENABLE
            persist_ble_session_summary();
            note_diagnostic_commit_receipt();
#else
            /* Commit receipts are the production-side proof that a v2
             * configuration/snapshot reached the receiver. Capture the
             * digest at commit time; a later snapshot must not overwrite an
             * earlier configuration receipt before it is emitted. */
            note_control_commit_receipt();
#endif
            /* The two protocols share the Num/Scroll LED register. Keep the
             * compact decoder running as a shadow parser even while v2 owns
             * rendering. A new App process cannot know that the previous v2
             * RELEASE was lost, so its first CRC-protected compact snapshot
             * must be able to reclaim ownership and elicit a fresh HELLO.
             * Partial/corrupt compact traffic never changes nuphybar_state. */
            bool v2_authoritative = agent_light_v2_authoritative(&agent_light_transport);
            if (was_v2_authoritative != v2_authoritative ||
                was_v2_supported != agent_light_transport.v2_supported) {
                /* Drop any compact marker/frame prefix from the previous
                 * owner. A v2 release or lease expiry can happen between two
                 * compact symbols; carrying that prefix into fallback could
                 * make an unrelated later frame look valid. */
                nuphybar_ble_init(&nuphybar_ble_receiver);
            }
            if (((was_v2_authoritative && !v2_authoritative) ||
                (was_v2_supported && !agent_light_transport.v2_supported)) &&
                agent_light_transport.v3.state.mode != NUPHYBAR_ACTIVE) {
                /* This covers both an explicit v2 RELEASE and the v2 state
                 * lease expiring while capability remains negotiated. A
                 * release can also arrive before the first v2 snapshot, so
                 * track the negotiated capability transition separately from
                 * authority; otherwise an old compact snapshot could remain
                 * visible through that pre-authority window. */
                nuphybar_fail_open(&nuphybar_state);
                nuphybar_ble_receiver.compact_authoritative = false;
                fail_open_slot_hold();
#if NUPHYBAR_DIAGNOSTICS_ENABLE
                /* A RELEASE or v2 lease expiry invalidates all proofs from
                 * that state epoch. Stop an in-flight receipt before clearing
                 * its capture so completion cannot report a false ACK. */
                cancel_ble_usage_queue();
                clear_diagnostic_receipt_state();
#endif
            }
            if (!agent_light_transport.v3.claimed) {
                nuphybar_ble_observe(
                    &nuphybar_ble_receiver, &nuphybar_state, dev_info.rf_led, now);
                nuphybar_ble_tick(&nuphybar_ble_receiver, &nuphybar_state, now);
            }
            bool compact_committed = nuphybar_state.has_generation &&
                (!old_has_generation || old_generation != nuphybar_state.generation);
            bool compact_claimed = compact_committed &&
                nuphybar_state.mode == NUPHYBAR_ACTIVE &&
                nuphybar_ble_receiver.compact_authoritative;
            if (agent_light_transport.v2_supported && compact_claimed) {
                /* This is the only compact-to-v2 ownership transition: a
                 * complete versioned frame with a valid CRC. Drop every proof
                 * from the abandoned v2 epoch before ACK/HELLO is queued. */
                agent_light_release(&agent_light_transport);
                agent_released = true;
                v2_authoritative = false;
                fail_open_slot_hold();
                cancel_ble_usage_queue();
#if NUPHYBAR_DIAGNOSTICS_ENABLE
                clear_diagnostic_receipt_state();
#else
                reset_ble_control_session();
#endif
            } else if (agent_light_transport.v2_supported) {
                /* v2 remains the renderer until a complete compact snapshot
                 * claims the next host epoch. Preserve the shadow decoder's
                 * partial frame instead of clearing it on every poll. */
                nuphybar_ble_receiver.compact_authoritative = false;
                if (!was_v2_supported)
                    nuphybar_fail_open(&nuphybar_state);
            } else if (!v2_authoritative && agent_released && !compact_claimed) {
                /* RELEASE and lease expiry fail open. A compact claim already
                 * installed its replacement state and must not be erased. */
                nuphybar_fail_open(&nuphybar_state);
                nuphybar_ble_receiver.compact_authoritative = false;
                fail_open_slot_hold();
            }
            /* ACK every atomic snapshot, including after an App restart while
             * the keyboard is still synced to the previous process. */
            if (agent_light_transport.committed_snapshots != old_snapshot_count)
                queue_ble_active_ack_with_battery(true);
#if NUPHYBAR_DIAGNOSTICS_ENABLE
            else if (!agent_light_transport.v2_supported &&
                     agent_light_transport.accepted_packets != old_accepted_packets &&
                     diagnostic_queue_kind == DIAGNOSTIC_QUEUE_NONE)
                /* Do not cancel a framed diagnostic response merely to emit
                 * this optional legacy aggregate code. Finishing the frame
                 * atomically preserves sync for the following proof. */
                queue_ble_usage((uint8_t)(NUPHYBAR_BLE_AGENT_DIAGNOSTIC_BASE +
                    agent_light_diagnostic_code(&agent_light_transport)));
#endif
            /* The legacy BLE lighting state is intentionally inactive while
             * Agent Wire owns the LEDs. Failing open from that legacy state
             * therefore releases every pending number-key hold on the next
             * housekeeping pass. Only the currently committed Agent Wire
             * takeover is authoritative for semantic Bluetooth key holds. */
            if (slot_hold_mode == SLOT_HOLD_PENDING &&
                !slot_is_controlled(held_slot))
                fail_open_slot_hold();
            if (compact_committed) {
                if (nuphybar_state.mode == NUPHYBAR_ACTIVE)
                    /* A compact snapshot can be the first message from a new
                     * App process while the BLE link itself never dropped.
                     * Re-advertise v2 after its ACK so capability discovery
                     * cannot deadlock on a HELLO delivered to the old host.
                     * Once v2 is negotiated compact commits stop, bounding
                     * this bootstrap traffic naturally. */
                    queue_ble_active_ack_with_battery(true);
                else
                    queue_ble_usage(NUPHYBAR_BLE_DISABLE_ACK_USAGE);
            }
            if (nuphybar_state.mode == NUPHYBAR_ACTIVE &&
                pending_ble_usage == 0 && pending_ble_usage_count == 0 &&
                timer_elapsed32(last_battery_telemetry) >= 15000u)
                queue_ble_active_ack_with_battery(false);
        }
    } else {
#if NUPHYBAR_DIAGNOSTICS_ENABLE
        mirror_usb_state(now);
        agent_light_tick(&agent_light_transport, now);
#endif
        if (nuphybar_v3_tick(&nuphybar_v3_state, now)) fail_open_slot_hold();
        nuphybar_ble_receiver.compact_authoritative = false;
    }
#if NUPHYBAR_DIAGNOSTICS_ENABLE
    if (dev_info.link_mode != LINK_USB && dev_info.rf_state == RF_CONNECT)
        service_agent_diagnostics(timer_read32());
#else
    if (dev_info.link_mode != LINK_USB && dev_info.rf_state == RF_CONNECT)
        service_ble_control();
#endif
    /* NuPhy's keyboard-level housekeeping draws the side LEDs first. Drawing
     * once more here makes the enhanced status bar the final writer while
     * active, without changing the wireless polling cadence. NuPhy's RGB
     * matrix task may already have completed its flush before housekeeping
     * runs, so explicitly commit the enhanced buffer at the normal 60 Hz LED
     * cadence. Otherwise the next factory render can replace these values
     * before they ever reach the IS31 drivers. */
    render_enhancement();
    if ((nuphybar_state.mode == NUPHYBAR_ACTIVE ||
         nuphybar_v3_state.mode == NUPHYBAR_ACTIVE ||
         agent_light_transport.v3.state.mode == NUPHYBAR_ACTIVE ||
         agent_light_transport.state.synced ||
         agent_light_v2_authoritative(&agent_light_transport) || left_battery_held) &&
        timer_elapsed32(last_enhanced_led_flush) >= 16u) {
        rgb_matrix_update_pwm_buffers();
        last_enhanced_led_flush = timer_read32();
#if NUPHYBAR_DIAGNOSTICS_ENABLE
        agent_light_record_pwm_flush(&agent_light_transport, last_enhanced_led_flush);
#endif
    }
}

/* The keyboard-level RF driver calls this weak hook. Ordinary operation keeps
 * NuPhy's 200 ms status cadence; a detected BLE frame temporarily raises it so
 * every clocked LED symbol is observed, then automatically falls back. */
uint16_t nuphybar_rf_status_interval(void) {
    ensure_initialized();
    uint32_t now = timer_read32();
    uint16_t semantic = agent_light_poll_interval(&agent_light_transport, now);
    uint16_t legacy = nuphybar_ble_poll_interval(&nuphybar_ble_receiver, now);
    return semantic < legacy ? semantic : legacy;
}

/* Raw-channel capability probe log. With QMK console enabled this produces the
 * requested `input -> observed raw` evidence without interpreting padding bits. */
void nuphybar_rf_led_observed(uint8_t raw) {
#if NUPHYBAR_DIAGNOSTICS_ENABLE
    static uint8_t previous;
    static bool has_previous;
    if (has_previous && raw == previous) return;
    has_previous = true;
    previous = raw;
    uprintf("agentdiag v=1 boot=%u capture=%u stage=rx raw=0x%02X tick=%lu\n",
        agent_light_transport.firmware_boot_id,
        agent_light_transport.diagnostic_capture_id,
        raw, (unsigned long)timer_read32());
#else
    (void)raw;
#endif
}

static void render_enhancement(void) {
    ensure_initialized();
    if (nuphybar_tick(&nuphybar_state, timer_read32())) fail_open_slot_hold();
    if (nuphybar_v3_tick(&nuphybar_v3_state, timer_read32())) fail_open_slot_hold();
    if (left_battery_held) render_left_battery();
    uint32_t now = timer_read32();
    const nuphybar_v3_state_t *physical_state = dev_info.link_mode == LINK_USB
        ? &nuphybar_v3_state : &agent_light_transport.v3.state;
    if (physical_state->mode == NUPHYBAR_ACTIVE) {
        nuphybar_rgb_t color;
        for (uint8_t key = 0; key < NUPHYBAR_V3_KEY_COUNT; key++) {
            if ((physical_state->features & NUPHYBAR_FEATURE_SLOT_LIGHTS) == 0) break;
            if (!nuphybar_v3_key_managed(physical_state, key)) continue;
            uint8_t led = g_led_config.matrix_co[1][key + 1];
            if (led == NO_LED) continue;
            if (nuphybar_v3_key_color(physical_state, key, now, &color)) {
                rgb_matrix_set_color(led, color.red, color.green, color.blue);
            } else {
                /* Managed but currently unassigned is deliberately dark;
                 * unmanaged keys retain the keyboard's ordinary RGB layer. */
                rgb_matrix_set_color(led, 0, 0, 0);
            }
        }
        for (uint8_t pixel = 0; pixel < 5; pixel++) {
            if (nuphybar_v3_status_color(
                    physical_state, pixel, now, &color)) {
                uint8_t level = side_light <= 5 ? side_light_table[side_light] : 255;
                nuphybar_apply_stock_side_brightness(&color, level);
                rgb_matrix_set_color(status_leds[pixel], color.red, color.green, color.blue);
            }
        }
        return;
    }
    if (dev_info.link_mode != LINK_USB &&
        agent_light_v2_authoritative(&agent_light_transport)) {
        nuphybar_rgb_t agent_color;
        for (uint8_t slot = 0; slot < NUPHYBAR_SLOT_COUNT; slot++) {
            uint8_t led = g_led_config.matrix_co[1][slot + 1];
            if (led == NO_LED) continue;
            if (agent_light_v2_key_color(
                    &agent_light_transport, slot, now, &agent_color)) {
                rgb_matrix_set_color(led, agent_color.red, agent_color.green, agent_color.blue);
            } else if (agent_light_transport.v2_state.synced &&
                       (agent_light_transport.v2_state.features & AGENT_LIGHT_FEATURE_SLOT_LIGHTS) &&
                       (slot >= agent_light_transport.v2_state.active_key_count ||
                        agent_light_transport.v2_state.slots[slot] == NUPHYBAR_UNASSIGNED)) {
                /* Explicitly clear the physical slot when a task leaves the
                 * Codex window or the controlled prefix shrinks. This is what
                 * prevents a persistent Complete color from remaining at the
                 * old position after a reorder/configuration change. */
                rgb_matrix_set_color(led, 0, 0, 0);
            }
        }
        for (uint8_t pixel = 0; pixel < 5; pixel++) {
            if (agent_light_v2_status_color(
                    &agent_light_transport, pixel, now, &agent_color)) {
                uint8_t level = side_light <= 5 ? side_light_table[side_light] : 255;
                nuphybar_apply_stock_side_brightness(&agent_color, level);
                rgb_matrix_set_color(status_leds[pixel],
                    agent_color.red, agent_color.green, agent_color.blue);
            }
        }
        return;
    }
    if (agent_light_transport.state.synced &&
        (dev_info.link_mode == LINK_USB ||
         agent_light_transport.diagnostic_mode ||
         (!agent_light_transport.v2_supported &&
          !nuphybar_ble_receiver.compact_authoritative))) {
        nuphybar_rgb_t agent_color;
        for (uint8_t key = 0; key < agent_light_transport.state.active_key_count; key++) {
            uint8_t led = g_led_config.matrix_co[1][key + 1];
            if (led == NO_LED) continue;
            if (nuphybar_state.mode == NUPHYBAR_ACTIVE &&
                (nuphybar_state.features & NUPHYBAR_FEATURE_SLOT_LIGHTS) &&
                (key >= nuphybar_state.active_key_count ||
                 nuphybar_state.slots[key] == NUPHYBAR_UNASSIGNED)) {
                /* Agent Wire's legacy off state cannot distinguish an
                 * unassigned slot from an assigned idle slot. USB has the
                 * authoritative six-state packet, so preserve Codex Micro's
                 * black unassigned rendering here as BLE does below. The
                 * prefix check also clears an old LED if configuration shrinks
                 * before its next snapshot is rendered. */
                rgb_matrix_set_color(led, 0, 0, 0);
                continue;
            }
            if (agent_light_key_color(&agent_light_transport, key, now, &agent_color)) {
                uint16_t brightness = (uint16_t)nuphybar_ble_receiver.brightness_level * 17u;
                agent_color.red = (uint8_t)(((uint16_t)agent_color.red * brightness) / 255u);
                agent_color.green = (uint8_t)(((uint16_t)agent_color.green * brightness) / 255u);
                agent_color.blue = (uint8_t)(((uint16_t)agent_color.blue * brightness) / 255u);
                rgb_matrix_set_color(led, agent_color.red, agent_color.green, agent_color.blue);
            }
        }
        for (uint8_t pixel = 0; pixel < 5; pixel++) {
            if (agent_light_status_color(
                    &agent_light_transport, pixel, now, &agent_color)) {
                uint8_t level = side_light <= 5 ? side_light_table[side_light] : 255;
                nuphybar_apply_stock_side_brightness(&agent_color, level);
                rgb_matrix_set_color(status_leds[pixel],
                    agent_color.red, agent_color.green, agent_color.blue);
            }
        }
        return;
    }
    if (nuphybar_state.mode != NUPHYBAR_ACTIVE) return;

    nuphybar_rgb_t color;
    for (uint8_t slot = 0; slot < NUPHYBAR_SLOT_COUNT; slot++) {
        uint8_t led = g_led_config.matrix_co[1][slot + 1];
        if (led == NO_LED) continue;
        if (nuphybar_slot_color(&nuphybar_state, slot, now, &color)) {
            rgb_matrix_set_color(led, color.red, color.green, color.blue);
        } else if (nuphybar_state.mode == NUPHYBAR_ACTIVE &&
                   (nuphybar_state.features & NUPHYBAR_FEATURE_SLOT_LIGHTS) &&
                   nuphybar_state.slots[slot] == NUPHYBAR_UNASSIGNED) {
            /* Unlike an idle controlled slot, No assigned chat is explicitly
             * black in Codex Micro. Clear it here so a previous Complete
             * color cannot survive when a task leaves the six-slot window. */
            rgb_matrix_set_color(led, 0, 0, 0);
        }
    }
    for (uint8_t pixel = 0; pixel < 5; pixel++) {
        if (nuphybar_status_color(&nuphybar_state, pixel, now, &color)) {
            uint8_t level = side_light <= 5 ? side_light_table[side_light] : 255;
            nuphybar_apply_stock_side_brightness(&color, level);
            rgb_matrix_set_color(status_leds[pixel], color.red, color.green, color.blue);
        }
    }
}
