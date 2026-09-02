# Contributing

Thanks for helping improve NuphyBar.

The normative engineering and review requirements are documented in
[`docs/DEVELOPMENT_STANDARD.zh-CN.md`](docs/DEVELOPMENT_STANDARD.zh-CN.md).
Protocol work must also follow
[`docs/AGENT_WIRE_PROTOCOL.zh-CN.md`](docs/AGENT_WIRE_PROTOCOL.zh-CN.md).
Observability and fault attribution must follow
[`docs/OBSERVABILITY_AND_DIAGNOSTICS.zh-CN.md`](docs/OBSERVABILITY_AND_DIAGNOSTICS.zh-CN.md).

## Before changing code

1. Open an issue describing the exact NuPhy model, layout, connection mode, and firmware track (QMK or NuPhy IO).
2. Never assume that two Air/Halo sizes share LED indices or a flashable binary.
3. Keep Mac-to-keyboard traffic state-based. Animation belongs in firmware; do not stream frames over BLE or accelerate the stock RF polling loop.

## App checks

```bash
swift test
swift build -c release
bash -n script/*.sh firmware/air60-v2/*.sh firmware/air60-v2-enhanced/*.sh
```

## Air60 V2 firmware checks

```bash
./firmware/air60-v2/test.sh
./firmware/air60-v2/build.sh /path/to/official-v2.1.5.bin
```

The Release firmware must reproduce SHA-256 `c573c7939a53994b50f29313744f27f9af30b90cd064f13fc019f87710b89ac0` with the documented GCC 8.5.0 toolchain.

## Air60 V2 enhanced firmware checks

```bash
./firmware/air60-v2-enhanced/test.sh
./firmware/air60-v2-enhanced/build.sh
shasum -a 256 \
  firmware/air60-v2-enhanced/build/NuphyBar-Air60-V2-enhanced.bin
```

Changes to HID usages, protocol markers, polling, leases, long-press input, or
fail-open behavior require the physical matrix in the development standard.
A successful build is not evidence of physical verification.

## Protocol and documentation changes

- Keep host and firmware constants, valid ranges, and recovery behavior in sync.
- Prove that new wire markers do not collide with every value produced by old encodings.
- Update protocol docs, user-facing README text, tests, and firmware hashes in the same change.
- State whether a result is unit-tested, build-verified, or physically verified.

## New keyboard ports

A port is not “supported” until it has:

- an exact model and layout;
- an official source/recovery baseline with hashes;
- model-specific LED indices or audited function signatures;
- tests for state decoding and effects;
- a dedicated output filename that includes the model;
- staged physical verification of typing, Caps Lock, every state, reconnect, sleep, and recovery.

Do not include user VIA backups, full-flash dumps, old experiments, official recovery binaries, or local Agent configuration in a pull request.

## Licensing

App changes are MIT. Firmware changes derived from QMK/NuPhy must remain GPL-2.0-or-later and retain relevant copyright notices. Third-party logos must include a primary source and must not be presented as project-owned artwork.
