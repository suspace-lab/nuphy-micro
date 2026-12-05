# NuphyMicro

[简体中文](README.zh-CN.md) · [Documentation index](docs/README.md)

NuphyMicro is a macOS menu-bar app, derived from NuphyBar, that maps Codex and
Claude Code task states to the number keys and status lights of a NuPhy Air60 V2 ANSI.
The product name is **Nuphy Micro**, bundle identifier `com.qiaosu.NuphyMicro`.

This working tree includes USB/BLE ten-key v3 and its responsive revision. These are
build-validated candidates awaiting hardware acceptance. Only V3 is supported: failed or missing
V3 negotiation leaves all keys ordinary. Install the matching App and firmware together.

## Current features

- Codex Micro Native Shim receives six native slots and selection; built-in hooks monitor Codex and Claude Code.
- Optional external CCAM and CodeIsland sources. Each Agent uses the whole task set from its highest-priority
  available source, falls back on disconnect/expiry and switches back on recovery. Sources are not merged.
- Per-key ten-key assignments, defaulting to six Codex and four Claude keys for new configurations.
  Existing configurations keep their takeover range; unavailable V3 devices receive no task state.
- Click a key for details; select an Agent to assign multiple keys or drag onto a key. Finish, Undo and Esc
  exit editing. Keyboard Default releases ownership; read-only tasks have no task-switch action.
- Brightness, key/status-bar controls, battery telemetry, ACKs, heartbeats, reconnect and lease expiry.
- Responsive BLE v3 separates binding and state versions, keeps valid input authorization during deltas,
  and uses full correction after loss. Fast events overlap the 500ms hold threshold; RF latency remains unmeasured.

The installer offers seven Agent integrations; current unified task consumption supports Codex and Claude Code.
Installation merges owned entries without replacing third-party hooks, and explicitly removed hooks remain removed.
No Huginn, Python, uv or CCAM service is embedded. See [monitoring sources](docs/MONITORING_SOURCES.zh-CN.md).

## Data flow and compatibility

```text
Codex Micro / Native Hooks / external CCAM / CodeIsland
    → MonitorRegistry → source selection per Provider → aggregation/allocation → AppModel
    → USB: ten-key Lighting v3
    → BLE: responsive v3 / base v3
    → Air60 V2 ANSI enhanced firmware
```

Six native Micro slots and ten physical keys are separate models; task selection routes through the current
mapping to the native slot. Sources never write HID. Firmware renders animation locally from committed state.
Malformed packets preserve the last valid state without renewing its lease. Disconnect, explicit release and
lease expiry restore ordinary keyboard behavior.

Both transports share `~/Library/Application Support/AgentLight/transmission.lock` with NuphyBar to prevent
interleaved writes. The current runtime does not depend on the old `AgentLight/state.json`.
Replay fixtures and shim logs live in `~/Library/Application Support/NuphyMicro`.

## Build and use

Requires macOS 14+ and Xcode / Swift 6.1.

```bash
swift test
swift build -c release --product NuphyMicro
./script/build_app.sh "$PWD/dist/NuphyMicro.app"
./script/build_and_run.sh run
```

The App checks Input Monitoring permission and refreshes the connection after returning from System Settings.
Enable enhanced mode in Settings and explicitly start the Codex Native Shim. Starting/stopping the shim
relaunches Desktop. It is an experimental in-process compatibility layer and may require adaptation after
upstream changes. Source ordering and Hook management live on the top-level Sources page.

## Firmware and validation

```bash
./firmware/air60-v2-enhanced/test.sh
git submodule update --init firmware/upstream/qmk_firmware
git -C firmware/upstream/qmk_firmware submodule update --init \
  lib/chibios lib/chibios-contrib lib/printf
./firmware/air60-v2-enhanced/build.sh
```

QMK needs an ARM toolchain; see the [enhanced firmware README](firmware/air60-v2-enhanced/README.md).
Building does not flash the keyboard. Use only an exact Air60 V2 ANSI image and keep the official recovery image.
`firmware/air60-v2` is a separate legacy binary-patch track, not the current ten-key firmware.
No 2.4G or other-model support is claimed.

Test results, candidate hashes, historical hardware evidence and remaining checks live in the
[verification record](docs/VERIFICATION.zh-CN.md). Encoding budgets are not measured latency, and candidate
builds are not release support claims. App packaging defaults to ad-hoc signing, without notarization claims.

## Privacy

Task actions interpret only reserved Agent Key reports; ordinary keystrokes are not logged.
Diagnostics and replay retain normalized states, versions, time and necessary protocol evidence,
not prompts, responses or task titles. Legacy diagnostics and ten-key read-only proof have different
scopes; see [observability](docs/OBSERVABILITY_AND_DIAGNOSTICS.zh-CN.md).
