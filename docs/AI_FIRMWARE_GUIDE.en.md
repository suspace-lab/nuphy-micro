# Build or port firmware with a coding agent

[简体中文](AI_FIRMWARE_GUIDE.zh-CN.md)

Choose the track first: current ten-key work uses QMK sources in `firmware/air60-v2-enhanced`.
`firmware/air60-v2` is the separate legacy official-binary patch track. Do not mix their protocols,
recovery baselines or images. Commands and physical checks live in the
[development standard](DEVELOPMENT_STANDARD.zh-CN.md) and each firmware README.

## Prompt for the current Air60 V2 ANSI candidate

```text
Inspect and build the Air60 V2 ANSI enhanced candidate in the NuphyMicro repository.
Read AGENTS.md, docs/README.md, the development standard and firmware/air60-v2-enhanced/README.md.
Check the pinned QMK version and toolchain; run relevant Swift/C tests and full diagnostics on/off builds.
Preserve Caps Lock, ordinary input, lease fail-open, version negotiation and bounded polling TTL.
Report behavior changes, test results, absolute artifact paths, exact model, build ID, SHA-256 and untested items.
This request authorizes inspection, fixes and building, but does not authorize flashing.
```

## Porting another model

Specify the exact model, ANSI/ISO layout and QMK/NuPhy IO track. Inspect its official source,
recovery image, HID descriptor, matrix/LED topology and wireless bridge; record versions and hashes.
Never reuse Air60 addresses, LED indexes or images. Define supported state/input/lease semantics before
choosing a protocol. Render animations locally; do not stream animation frames or permanently accelerate RF polling.

A new model needs its own implementation, tests, artifact name, recovery path and staged hardware acceptance.
Without that evidence, describe it as a port candidate, not a supported model.

## Flashing boundary

Building does not imply flashing authorization. Before flashing, obtain explicit user authorization and
verify the actual model/layout, candidate hash, recovery image, necessary VIA backup and a unique matching
DFU target. Existing explicit authorization remains valid within its scope; no exact confirmation phrase
is required. Reconfirm scope if the model, artifact or target changes.

After flashing, apply the development standard's typing, Caps Lock, USB/BLE, state, short/long press,
disconnect, sleep and TTL checks with exact App/firmware versions. Preserve failure evidence and restore
the matching official image when needed. A successful build is not hardware acceptance.
