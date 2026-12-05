/* SPDX-License-Identifier: GPL-2.0-or-later */
/* Execute the production keymap queue with a simulated QMK report/clock.
 * test_ble_input.py extracts whole sections, never copies their behavior. */
#include <assert.h>
#include <stdbool.h>
#include <stdint.h>
#include <stdio.h>
#include <string.h>
#include "nuphybar_protocol.h"
#include "nuphybar_protocol_v3.h"
#include "nuphybar_ble.h"
#include "agent_light_transport.h"
#include "agent_light_control.h"
#include "agent_light_diagnostics.h"
#define LINK_USB 0
#define RF_CONNECT 1
#define NKRO_ENABLE
static struct { uint8_t link_mode, rf_state, rf_baterry, rf_charge; } dev_info = {1, 1, 75, 0};
static struct { uint8_t keys[6]; } report, *keyboard_report = &report;
static struct { uint8_t bits[30]; } nkro, *nkro_report = &nkro;
static struct { bool nkro; } keymap_config;
static bool keyboard_protocol = true;
static uint8_t mods;
static uint32_t now, reports, synthetic_downs;
static uint8_t get_mods(void) { return mods; }
static uint8_t get_weak_mods(void) { return 0; }
static uint32_t timer_read32(void) { return now; }
static void add_key(uint8_t key) {
    if (key >= 0x87 && key <= 0xA4) synthetic_downs++;
    for (unsigned i = 0; i < 6; i++) if (!report.keys[i]) { report.keys[i] = key; return; }
    assert(false);
}
static void del_key(uint8_t key) {
    for (unsigned i = 0; i < 6; i++) if (report.keys[i] == key) report.keys[i] = 0;
}
static void send_keyboard_report(void) { reports++; }
static void register_code16(uint16_t key) { add_key((uint8_t)key); }
static void unregister_code16(uint16_t key) { del_key((uint8_t)key); }
static void tap_code16(uint16_t key) { register_code16(key); unregister_code16(key); }
typedef struct { struct { bool pressed; } event; } keyrecord_t;
static void ensure_initialized(void) {}
static int8_t physical_slot(uint16_t key, const keyrecord_t *record) { (void)record; return key == 0x1e ? 0 : -1; }
static bool slot_is_controlled(uint8_t slot) { (void)slot; return false; }
#include "ble_input_under_test.inc"

static void service(void) {
    service_ble_usage();
#if NUPHYBAR_DIAGNOSTICS_ENABLE
    service_agent_diagnostics(now);
#else
    service_ble_control();
#endif
}
static void press(uint8_t key) {
    keyrecord_t record = {.event.pressed = true};
    assert(pre_process_record_user(key, &record));
    add_key(key);
}
static void drain(void) {
    for (unsigned i = 0; i < 2000; i++) { now += 100; service(); }
}
int main(void) {
    agent_light_transport_init(&agent_light_transport, AGENT_WIRE_AUTO);
    // A physical key interrupts an in-flight HELLO. No new synthetic edge
    // may appear even as ACKs/probes arrive throughout a 60-second hold.
#if NUPHYBAR_DIAGNOSTICS_ENABLE
    diagnostic_hello_pending = true;
#else
    control_hello_pending = true;
#endif
    service();
    assert(pending_ble_usage);
    const uint8_t keys[] = {0x50, 0x4f, 0x2a, 0x4c}; // left/right/backspace/delete
    for (unsigned k = 0; k < sizeof(keys); k++) {
        press(keys[k]);
        uint32_t before = synthetic_downs;
        for (unsigned i = 0; i < 600; i++) {
            now += 100;
            queue_ble_active_ack_with_battery(true);
            queue_ble_usage(0x98);
            service();
            assert(synthetic_downs == before);
            assert(ordinary_key_is_down());
        }
        del_key(keys[k]);
        drain();
        assert(synthetic_downs > before);
        assert(!pending_ble_usage && !pending_ble_usage_count);
#if NUPHYBAR_DIAGNOSTICS_ENABLE
        assert(diagnostic_hello_sent && !diagnostic_active_ack_pending);
#else
        assert(!control_hello_pending && !control_active_ack_pending);
#endif
    }
    // Interrupted receipts restart from the prefix and retain their sequence.
    agent_light_transport.v3.state.mode = NUPHYBAR_ACTIVE;
    agent_light_transport.last_commit_kind = AGENT_COMMIT_V3_STATE;
    agent_light_transport.commit_sequence = 17;
#if NUPHYBAR_DIAGNOSTICS_ENABLE
    note_diagnostic_commit_receipt();
#else
    note_control_commit_receipt();
#endif
    service();
    assert(pending_ble_usage);
    press(0x2a);
    uint32_t before = synthetic_downs;
    now += 60000;
    service();
    assert(synthetic_downs == before);
    del_key(0x2a);
    service();
    assert(pending_ble_usage_index == 1); // restart, never resume a stale suffix
    drain();
#if NUPHYBAR_DIAGNOSTICS_ENABLE
    assert(last_diagnostic_receipt_sequence == 17);
#else
    assert(last_control_receipt_sequence == 17);
#endif
    // Two held keys: releasing one cannot reopen telemetry.
    press(0x50); press(0x2a);
    del_key(0x50);
    before = synthetic_downs;
    queue_ble_active_ack_with_battery(false); service();
    assert(synthetic_downs == before);
    del_key(0x2a); drain();
    assert(synthetic_downs > before);
    // Modifier and NKRO reports use the same gate; synthetic usages alone
    // cannot deadlock the queue. No physical-key log or shadow state is needed.
    mods = 2; assert(ordinary_key_is_down()); mods = 0;
    keymap_config.nkro = true;
    nkro.bits[0x2a / 8] = 1u << (0x2a % 8);
    assert(ordinary_key_is_down());
    before = synthetic_downs;
    queue_ble_active_ack_with_battery(false); service();
    assert(synthetic_downs == before);
    memset(&nkro, 0, sizeof(nkro));
    nkro.bits[0x9d / 8] = 1u << (0x9d % 8);
    assert(!ordinary_key_is_down());
    keymap_config.nkro = false;
    drain();
    // A physical key preempts a v3 chord before its ordinary key-down.
    chord_active = true;
    chord_held = 1;
    add_key(0x87);
    press(0x2a);
    assert(!chord_active && !chord_held);
    before = synthetic_downs;
    service(); assert(synthetic_downs == before);
    // Session cancellation drops stale telemetry, but leaves the held key.
    queue_ble_usage(0x98);
    cancel_ble_usage_queue();
    assert(ordinary_key_is_down() && !deferred_ble_usage_pending);
    del_key(0x2a); drain();
    assert(synthetic_downs == before);
    // Deadline wrap during an ordinary hold must not reopen the gate.
    press(0x4f); now = UINT32_MAX - 50;
    before = synthetic_downs;
    queue_ble_active_ack_with_battery(false);
    now += 100; service(); assert(synthetic_downs == before);
    del_key(0x4f); drain(); assert(synthetic_downs > before);
    puts("BLE ordinary-input isolation passed");
}
