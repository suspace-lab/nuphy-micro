# Changelog

## Unreleased

### NuphyMicro migration

- Created the independent `NuphyMicro` executable and `com.qiaosu.NuphyMicro`
  app bundle path from the current NuphyBar working tree, including dirty
  enhanced protocol/firmware sources and regression fixtures.
- Kept Codex Micro's native six-slot, selected-task, USB/Bluetooth, ACK,
  heartbeat, reconnect, disable, fail-open, and exit-release behavior while
  removing old Hook/Agent runtime startup from the new App.
- Added a versioned unified session/allocation boundary and documented the
  intentionally deferred Huginn sidecar; the UI may preview ten keys but the
  current wire and firmware remain six-slot.

### App

- Prevented legacy Codex hooks from showing a waiting state for permission requests routed to Auto Review, while conservatively preserving real and unknown approval prompts.

### Enhanced keyboard

- Restored the pre-V2 visible behavior across Codex Micro's transient all-empty
  remapping windows without suppressing partial slot clears or explicit source
  disconnects.
- Prioritized Bluetooth Agent Key input ahead of low-rate control/diagnostic
  frames and suppressed duplicate rising edges from one physical long press.
- Coalesced configuration/snapshot commit expectations and let a matching full
  snapshot receipt prove its included configuration, preventing stale proof
  timeouts from triggering false recovery and LONG WAKE latency.
- Documented the V2-only production boundary and the regression guards for
  brightness ownership, input priority, receipts, heartbeat, and fail-open.
- Made Bluetooth lighting use the atomic six-state snapshot path so Complete
  remains visible until the task state changes, follows Codex Micro slot
  reordering, and preserves the idle/unassigned distinction across recovery.
- Kept legacy Agent Wire terminal events persistent for compatibility; explicit
  state updates, snapshots, release, and lease expiry now provide the clear
  boundary instead of a fixed one-second/two-second timeout.
- Added Agent Wire v2 for enhanced Bluetooth firmware: persistent
  six-state snapshots make task reordering atomic, while ordinary one-slot
  changes use low-latency deltas; the current App uses no production fallback.
- Kept Bluetooth V2 on the user's persistent brightness and active USB tasks
  visible during transient Codex auto-dim, preventing zero from masquerading
  as a dropped takeover.
- Kept the v2 heartbeat supervisor restartable across task exit, reconnect, and
  transport recovery; healthy traffic renews the fast polling lease without
  repeatedly forcing LONG WAKE reacquisition.
- Added v2 device-side commit receipts for HELLO/configuration/snapshot proof
  and diagnostic state/render/counter extensions. Diagnostics remain a build-
  time option: production artifacts retain the minimal v2 control plane while
  disabling capture/state/render/counter monitoring; the source and
  diagnostics-on artifact retain the automated monitoring route.

## 0.5.9 — 2026-07-15

### App

- Added an Antigravity integration using Google's official global plugin and lifecycle Hooks, with an icon derived from the official macOS app asset.
- Replaced one-second Agent-state polling with macOS system notifications and exact expiration timers; a five-second fallback remains if notification registration fails.
- Replaced repeated HID scanning and per-command device opens with a persistent non-exclusive HID manager driven by connection and removal callbacks.
- Added bounded HID session recovery after report failures and proactive session rebuilding after Mac wake, with automatic replay of the latest Agent state when delivery is ready again.
- Coalesced Agent events that arrive during an in-flight HID report into one immediate follow-up refresh.
- Changed terminal error retention from 15 minutes to about 15 seconds, matching completion behavior.
- Removed unused source and icon assets, simplified state/effect logic, and stripped local symbols from Release binaries.

### Firmware tooling

- Replaced Python `assert`-based candidate checks with verification that remains active under optimized Python execution.
- Added a regression test proving invalid firmware candidates are rejected with `python -O`.

## 0.5.8 — 2026-07-14

### App

- Added the native NuphyBar macOS menu-bar app and compact settings window.
- Added local integrations for Codex, Claude Code, OpenCode, Grok Build, Hermes, and OpenClaw.
- Added multi-session state aggregation with error/waiting, working, complete, and idle priority.
- Added BLE NuPhy device discovery, serialized HID delivery, reconnect recovery, launch at login, Chinese/English UI, and official integration brand assets.
- Removed animation streaming: the Mac now sends only one persistent LED state report when the state changes.

### Firmware

- Added the physically verified Air60 V2 ANSI `stable-v7` minimal patch on NuPhy official v2.1.5.
- Preserved the stock Caps Lock indicator and idle lighting.
- Added local blue working wave, amber waiting double pulse, and green completion breathing effects.
- Added machine-code baseline guards, deterministic patch layout verification, effect tests, and a reproducible builder.
