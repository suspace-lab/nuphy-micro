# NuphyMicro Air60 V2 enhanced firmware

Source-built firmware for **NuPhy Air60 V2 ANSI**. The App and firmware only run V3;
install matching versions together. This candidate has automated/build validation,
not hardware acceptance. Building does not authorize flashing.

USB requires the V3 capability prefix (`NB`, 3, 20) and ten-key descriptor.
BLE discovers with `[126,112]`, then requires HELLO bit 2 before transmitting state.
Discovery never takes over keys or renews a state lease. V2, compact and legacy state
traffic is rejected at startup and during V3 ownership. Missing V3 means ordinary keyboard input.

Both links commit one ten-key packet atomically. Sparse managed masks are independent
of Codex Micro's six native slots. BLE responsive V3 (bit 3) separates binding generation
from state revision and supports delta/refresh plus fast events. Release, disconnect and
lease expiry restore ordinary input and stock lighting. Ordinary held keys pause synthetic
telemetry; interrupted HELLO/receipt frames restart after release.

Protocol details: [USB V3](../../docs/LIGHTING_PROTOCOL_V3.zh-CN.md),
[BLE V3](../../docs/BLE_TEN_KEY_IMPLEMENTATION.zh-CN.md),
[responsive V3](../../docs/BLE_RESPONSIVE_V3.zh-CN.md).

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
task switching, heartbeat leases, recovery, and the V3 control plane remain
enabled in both builds. The control plane emits a CRC-protected capability HELLO
and V3 state commit receipts through `0x9D...0xA4`; it carries no
task content or ordinary key data. The diagnostics-on build additionally advertises
capture support and provides State/Render Proof plus five counter pages. The
diagnostic setting is included in `firmwareBuildId`, so the two variants cannot
claim the same build identity.

On Bluetooth, both builds advertise a CRC-protected V3 capability HELLO through
the descriptor-defined `0x9D`–`0xA4` usages. Diagnostics-on builds set the
additional capture capability bit. The retained legacy diagnostic model supports bounded
60-second capture, State/Render proofs, counters and support packages. The current UI does not
expose the full legacy workbench. Ten-key capture uses the separate read-only proof documented in the
responsive revision. See the scope and privacy rules in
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
build made on the same date. Verify this ID in the capability/HELLO response after
flashing.
Flashing remains an explicit manual operation; keep NuPhy's official recovery
image and never flash this image to another model.
