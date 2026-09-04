# NuphyMicro

NuphyMicro is a small macOS menu-bar app that keeps the Codex Micro lighting
path running in the background. It is the independent successor to NuphyBar:
the current release preserves the verified Codex Micro six-slot protocol and
Air60 V2 enhanced firmware behavior, while leaving non-Codex sources behind a
small, explicit extension seam.

The product name is **Nuphy Micro** and the app bundle identifier is
`com.qiaosu.NuphyMicro`. The old source tree at `../nuphybar` was not modified;
the migration copied its current dirty working tree, including untracked
enhanced-protocol files and fixtures, before simplifying the runtime surface.

## What works now

- Codex Micro Native Shim with the native six-slot states:
  `unassigned`, `idle`, `thinking`, `complete`, `requiresInput`, and `error`.
- Selected task preservation and physical Agent Key task selection.
- Enhanced Air60 V2 lighting over USB Raw HID and Bluetooth LED Output Report.
- ACK/commit proof handling, heartbeats, reconnect/recovery, disable, lease
  expiry, fail-open behavior, and release on app shutdown.
- User brightness, active number-key prefix (`1`–`6`), slot lights, status bar,
  Codex replay fixture, and battery/charging telemetry paths.
- A deterministic `AgentStateSource` boundary and fixed/shared/hybrid six-key
  allocation engine backed by a live `MonitorRegistry`.
- Built-in Codex and Claude Code lifecycle monitoring through merge-safe hooks,
  a short-lived `nuphy-hook-bridge`, and a user-private Unix socket.
- An Agent Keys workspace that edits assignments directly on the rendered
  keyboard: choose an Agent and click multiple keys, or drag an Agent token to
  one key. Keyboard Default releases a key back to its ordinary behavior.
- A single drag-sortable monitoring-source priority list with live reorder
  preview and persistent ordering.
- Inline Native Hooks management for Codex, Claude Code, OpenCode, Grok Build,
  Hermes, OpenClaw, and Antigravity.

CCAM is never embedded or run as an application dependency. An independently
running CCAM instance can be consumed through the lightweight optional
`CcamMonitorSource`; if it is absent, the source remains unavailable without
affecting the rest of the app.

The UI reserves space for a ten-key number row so a future protocol can grow,
but the current wire format, firmware, and runtime activation are deliberately
limited to six keys. No ten-slot data is sent to the keyboard.

The packaged app idempotently merges its own hooks without replacing user,
CCAM, CodeIsland, or other monitor entries. Install/uninstall choices made in
the Source page persist, so an explicitly removed hook is not silently restored
at the next launch. Hook delivery fails open when the app is not running. No
Python, uv, network service, or legacy hook state file is required.

## Runtime architecture

```text
Codex / Claude hooks ──→ nuphy-hook-bridge ──→ private Unix socket ─┐
Codex Micro ────────────────────────────────────────────────────────┤
external CCAM (optional) ──────────────────────────────────────────┤
external CodeIsland webhook (optional) ───────────────────────────┤
                                                                  ▼
             MonitorRegistry → adapters → provider source filter → aggregation
                                          │
                                          ▼
                         AppModel / enhanced delivery state machine
      ├── USB: negotiated 20-byte LightingPacketV3 (10 keys), v2 fallback → Raw HID
      └── BLE: negotiated ten-key v3, six-key v2 fallback → LED Output Report ID 1
                                      │
                                      ▼
                         Air60 V2 enhanced firmware
```

The Source page owns one ordered list rather than a separate selector for each
provider. Each provider uses the first compatible source in that list: Codex
Micro supports Codex, while Native Hooks, external CCAM, and CodeIsland support
Codex and Claude Code. Reordering previews live and persists. Inactive source
snapshots remain cached for an immediate switch, but cannot affect tasks, UI,
or Bluetooth.

CodeIsland connects through its opt-in Webhook Forwarding setting. Point it to
`http://127.0.0.1:48321/codeisland/events` and leave the event filter empty.
NuphyMicro never installs, launches, or supervises CodeIsland.

State sources do not know about HID. The allocation engine only maps normalized
sessions to keys. The current Codex-only coordinator keeps native slot indexes
unchanged, which is required for selected-task and physical-key semantics.
Both enhanced transports share the filesystem transmission lease at
`~/Library/Application Support/AgentLight/transmission.lock`; the legacy path
name is intentional so an old NuphyBar process cannot interleave reports with
NuphyMicro. Replay fixtures and shim logs use the independent NuphyMicro path:

```text
~/Library/Application Support/NuphyMicro/
  codex-micro-replay.json
  codex-micro-shim.log
```

The app does not read or write the old `AgentLight/state.json` and does not post
or observe the old Agent notification. Native monitoring uses the bundled
bridge executable and socket monitor instead. Compatibility source and tests remain in
the package so the migrated protocol regression suite stays intact.

## Build and run

Requirements: macOS 14 or later, Xcode/Swift 6.1, and a NuPhy Air60 V2 ANSI
keyboard flashed with the matching enhanced firmware for real HID behavior.

```bash
# Compile and run the complete Swift regression suite.
swift test

# Build the product executable without opening an app bundle.
swift build -c release --product NuphyMicro

# Build, ad-hoc sign, and deep-verify a menu-bar app.
./script/build_app.sh "$PWD/dist/NuphyMicro.app"

# Install into ~/Applications and launch it (macOS UI required).
./script/build_and_run.sh run

# Install, launch, and perform the basic process smoke check.
./script/build_and_run.sh --verify
```

The app is an accessory application, so it stays in the menu bar and can run
without a visible main window. On first use:

1. Open the keyboard page and grant Input Monitoring when macOS asks.
2. Enable the enhanced keyboard path and verify the keyboard reports as Air60
   V2 enhanced.
3. On the Codex Micro page, start Native Shim. ChatGPT is relaunched once with
   the bundled shim; stop it to terminate that shim-launched instance and
   reopen ChatGPT normally.

The shim is an unofficial compatibility boundary with ChatGPT's Electron
`node-hid` integration. If ChatGPT changes that private integration, the app
reports `incompatible` and fails open rather than guessing state.

## Firmware tests and build

The source-built enhanced firmware and its protocol fixtures are in
[`firmware/air60-v2-enhanced`](firmware/air60-v2-enhanced). Run the standalone C
regression tests (no QMK checkout required):

```bash
./firmware/air60-v2-enhanced/test.sh
```

Building a flashable image requires the pinned NuPhy QMK checkout and ARM
toolchain. The large QMK dependency is intentionally not copied into this
independent working tree:

```bash
git submodule update --init firmware/upstream/qmk_firmware
git -C firmware/upstream/qmk_firmware submodule update --init \
  lib/chibios lib/chibios-contrib lib/printf
./firmware/air60-v2-enhanced/build.sh
```

The USB and negotiated BLE ten-key v3 paths are experimental, build-tested
candidates, not yet hardware-validated. Older BLE peers retain six-key v2. See the
[v3 protocol and validation record](docs/LIGHTING_PROTOCOL_V3.zh-CN.md) for
negotiation, sparse ownership, recovery, hashes and outstanding validation.
The [BLE v3 specification](docs/BLE_TEN_KEY_IMPLEMENTATION.zh-CN.md) covers
capability gating, compact heartbeat, event chords and their timing budgets.

Only flash an Air60 V2 ANSI image. Keep NuPhy's official recovery image. The
v3 candidate implements all ten keys and normal-key fail-open behavior;
older v2 firmware remains limited to six keys.

## Verification status

The migrated Swift suite contains the copied Codex Micro, HID, ACK, heartbeat,
diagnostic, reconnect, and fixture tests plus unified-model/allocation,
multi-source, integration-installer, and ten-key-preview tests (252 tests,
0 failures in the latest run on 2026-09-02). The standalone
enhanced-firmware C tests cover protocol, diagnostics, control, leases, Agent
Key, and fail-open paths. Exact commands and results are recorded in
[`docs/VERIFICATION.zh-CN.md`](docs/VERIFICATION.zh-CN.md).

Real keyboard, ChatGPT relaunch, Bluetooth RF timing, sleep/wake, firmware
flashing, code-signing identity, notarization, and a clean machine without the
QMK/toolchain still require a physical macOS validation pass. The release
script uses ad-hoc signing only and deliberately makes no notarization claim.

See [`docs/MIGRATION_AND_CAPABILITY_MATRIX.zh-CN.md`](docs/MIGRATION_AND_CAPABILITY_MATRIX.zh-CN.md)
for the old-to-new capability map and deferred work. `plan.md` remains the
source development plan and is intentionally preserved.

## Privacy and safety

Only the reserved Agent Key usages are interpreted for task selection. Ordinary
keystrokes, prompts, transcripts, task titles, and paths are not persisted or
uploaded. Replay data contains normalized six-slot states, generation,
selection, and timestamps only. Any malformed input, missing ACK, transport
loss, lease expiry, or app exit releases the takeover so the keyboard returns
to ordinary NuPhy behavior.
