# NuphyMicro Air60 V2 enhanced firmware

This is a separate, source-built enhanced firmware for **NuPhy Air60 V2 ANSI**.
It does not replace or modify the verified `stable-v7` builder.

It adds compatible NuphyMicro Lighting Protocol v2/v3 endpoints through
QMK/VIA Raw HID. The C symbol and keymap names still say `nuphybar` where they
are part of the wire/build compatibility surface; they are not a second app.

- USB v3 can configure sparse ownership across all ten number-row keys
  (`1`–`9`, `0`); legacy USB v2 and Bluetooth v2 retain a six-key prefix;
- the right five LEDs show the aggregate state;
- a short press on a controlled number key types normally, while a 500 ms hold
  emits its Agent Key event; number keys outside the configured range remain
  completely ordinary;
- NuphyMicro/Codex brightness scales only overridden number keys;
- the right status bar follows NuPhy's stock six-level side-light brightness;
- holding `Fn+B` shows battery charge on the left five LEDs; the bar empties
  from top to bottom and restores ordinary lighting when released;
- invalid legacy packets, disable, or a transport-specific state lease timeout atomically
  return all keys and LEDs to NuPhy's ordinary behavior (5 seconds for USB,
  15 seconds for the compact BLE path, and 20 seconds for legacy Agent Wire).

USB negotiates a 20-byte v3 packet through an optional capability extension,
while preserving the 16-byte v2 prefix/endpoint for older Apps and firmware.
The ten-key USB path is **experimental: build/unit-test validated, not yet
flashed or hardware-validated**. Its sparse mask, ACK layout, leases, golden
vector and remaining BLE/diagnostic boundaries are specified in
[`../../docs/LIGHTING_PROTOCOL_V3.zh-CN.md`](../../docs/LIGHTING_PROTOCOL_V3.zh-CN.md).
Malformed v3 packets preserve the previous snapshot without renewing its lease;
disable, link changes and TTL expire its ownership normally.

The negotiated Bluetooth ten-key v3 candidate uses atomic sparse snapshots,
20-second leases, digest receipts and 13-chord input events. See the
[BLE v3 specification](../../docs/BLE_TEN_KEY_IMPLEMENTATION.zh-CN.md).
It has not been flashed or hardware-validated. For v2 compatibility, Bluetooth first discovers
the Agent Wire v2 capability in both production and diagnostics-on enhanced
firmware, then uses the same standard Keyboard LED Output Report ID 1 for
low-latency state delivery: a one-slot change is a delta, while selected or
multi-slot/reorder changes are one atomic six-state snapshot. Complete/Error
are persistent states, idle and unassigned remain distinct, and a moved task's
green light follows its new slot. Recovery replays a fresh snapshot after
startup, reconnect, transport failure, or commit-proof timeout; healthy
heartbeats only renew the lease.
Bluetooth bootstraps V2 and opts into ten-key V3 after HELLO bit 2; both use the user's persistent NuphyMicro
brightness so a transient Codex Auto Dim zero cannot look like a dropped
takeover. USB keeps active tasks visible at zero and permits a real zero only
when no visible task remains. The firmware retains compact/legacy decoders for
diagnostic isolation and older external App builds, but the current NuphyMicro
App never selects them as a production fallback.

The legacy Agent Wire delta/event path remains available for older App versions
and diagnostic compatibility. Its Complete/Error events are persistent on
enhanced firmware and are cleared by an explicit state update, authoritative
snapshot, release, or lease expiry; they are no longer one-second/two-second
effects. Agent Wire v2 reserves logical `112...127`, negotiates support through
the optional ninth HELLO payload byte, carries six 3-bit states plus selected,
and uses a four-logical delta (about 120 ms in FULL mode, about 1.2 s in the
default SAFE mode). FULL duplicate payload levels use reserved logical `127` as
an in-frame transition spacer. During diagnostics the legacy barrier owns the
LED register; END releases it and the App re-arms v2 with a fresh snapshot.
Agent Wire's 20-bit legacy snapshot is CRC-protected and atomically committed
after four indexed fragments. A 450 ms out-of-band LONG WAKE can always
bootstrap the NRF status poll from 200 ms back to 25 ms before recovery traffic.
Fast polling has an independent six-second TTL; the last confirmed Agent state
remains visible for up to twenty seconds, while a three-second heartbeat keeps a
healthy session alive.
Protocol details and the required raw-bit probe are in
[`../../docs/AGENT_WIRE_PROTOCOL.zh-CN.md`](../../docs/AGENT_WIRE_PROTOCOL.zh-CN.md).
Changes to protocol, input takeover, polling, leases, or fail-open behavior must
follow the review and validation gates in
[`../../docs/DEVELOPMENT_STANDARD.zh-CN.md`](../../docs/DEVELOPMENT_STANDARD.zh-CN.md).
Previously regressed V2 invariants—empty remapping windows, receipt coalescing,
Agent Key priority/debounce, brightness ownership, and heartbeat recovery—are
listed in
[`../../docs/ENHANCED_V2_REGRESSION_GUARDS.zh-CN.md`](../../docs/ENHANCED_V2_REGRESSION_GUARDS.zh-CN.md).
Agent Key events return as ANSI-inert keyboard usages `0x87`–`0x8C`, which NuphyMicro
filters from the raw BLE input report. Valid snapshot and disable frames return
the Revision 5 active ACK `0x9B` and disable ACK `0x98`; all values remain
within the stock NRF keyboard descriptor's declared `0xA4` Usage Maximum. The
App only reports enhanced mode after receiving the firmware ACK. The public NRF
firmware still has no Raw HID bridge, so this deliberately does not claim
Bluetooth Raw HID support.
An Agent Key preempts a low-priority HELLO/receipt/diagnostic frame; the
interrupted control intent is restored and resumes afterward. The App suppresses
a second rising edge for the same slot within 400 ms because BLE report
interleaving can otherwise turn one physical 500 ms hold into two focus actions.
An active ACK is followed by four digit usages carrying the keyboard's exact
battery percentage and charging flag; the sequence repeats every 15 seconds.
USB acknowledgments carry the same telemetry in reserved Raw HID bytes.
The diagnostics-on USB capability response also advertises diagnostic
schema/build/boot metadata.
VIA custom value `0x50` provides CRC-protected State Proof, frozen Render Proof,
and five-page Counters with the same semantics as the Bluetooth diagnostic frames;
the fifth page carries v2 hello/commit/expiration/release counters and its last
authoritative update tick.

Diagnostic and debug support is selected at build time. It is enabled by default
to preserve the observable engineering build:

```bash
./firmware/air60-v2-enhanced/build.sh
```

Build the normal feature firmware without console logging, diagnostic capture
usages, state/render/counter proofs, key-path probes, EEPROM diagnostic
summaries, USB diagnostic commands, or engineering fault injection with:

```bash
NUPHYBAR_DIAGNOSTICS=no ./firmware/air60-v2-enhanced/build.sh
```

Active/disable acknowledgments, the battery handshake, Agent Key events, lighting,
task switching, heartbeat leases, recovery, and the small v2 control plane remain
enabled in both builds. The control plane emits a CRC-protected capability HELLO
and configuration/snapshot commit receipts through `0x9D...0xA4`; it carries no
task content or ordinary key data. The diagnostics-on build additionally advertises
capture support and provides State/Render Proof plus five counter pages. The
diagnostic setting is included in `firmwareBuildId`, so the two variants cannot
claim the same build identity.

On Bluetooth, both builds advertise a CRC-protected v2 control HELLO through
the descriptor-defined `0x9D`–`0xA4` usages. Diagnostics-on builds set the
additional capture capability bit, after which NuphyMicro can run a bounded
60-second capture, request same-tick state/render proofs for a slot, compare
atomic counter snapshots, accept a privacy-safe visible-output annotation, and
export the support package described in
[`../../docs/OBSERVABILITY_AND_DIAGNOSTICS.zh-CN.md`](../../docs/OBSERVABILITY_AND_DIAGNOSTICS.zh-CN.md).
An explicit diagnostic END preempts any stale response and is acknowledged by
a HELLO that echoes the END nonce; the App does not start the next session until
that loss-detecting barrier is confirmed.
Ordinary keyboard reports are never placed in that package.
For an engineering-only CLI capture, use `swift run agent-wire-probe
--diagnostic-export <new-directory> --slot <1...10>` from the repository root.
For USB Raw HID use `swift run agent-wire-probe --usb-diagnostic-export
<new-directory> --slot <1...6>`. Both commands refuse to overwrite an existing
path.
If a Bluetooth capture times out, switch back to USB and run `swift run
agent-wire-probe --usb-counter-inspect`. The capability response includes a
privacy-safe EEPROM-backed bitset describing whether the preceding Bluetooth
session reached raw input, qualified LONG WAKE, accepted a packet, committed a
snapshot, or rejected a packet, plus the observed SAFE/FULL mode. It stores no
raw bytes, ordinary keystrokes, or task content.

Build against the pinned NuPhy QMK commit stored in this repository as a
submodule:

On Apple Silicon macOS the tested prerequisites are QMK CLI, `dfu-util`, and
the Homebrew `osx-cross/arm/arm-gcc-bin@8` toolchain (which includes newlib).
Initialize the checkout's submodules and Python requirements before building.

```bash
git submodule update --init firmware/upstream/qmk_firmware
git -C firmware/upstream/qmk_firmware submodule update --init \
  lib/chibios lib/chibios-contrib lib/printf
./firmware/air60-v2-enhanced/build.sh
```

An explicit QMK checkout path can still be passed as the first argument when
testing another local checkout. The build refuses any commit except
`f1856912d603800eaca227ae2e1c5c8548fdf261`.

The output defaults to
`firmware/air60-v2-enhanced/build/NuphyMicro-Air60-V2-enhanced.bin`.
The build also prints a deterministic 32-bit `firmwareBuildId` derived from
the sorted `keymap`, `src`, and `patches` inputs. The same sources reproduce
the same ID, while a changed firmware binary no longer masquerades as another
build made on the same date. Verify this ID in NuphyMicro's diagnostic row after
flashing.
Flashing remains an explicit manual operation; keep NuPhy's official recovery
image and never flash this image to another model.
