# Contributing to NuphyMicro

Start with [AGENTS.md](AGENTS.md) and the [documentation index](docs/README.md).
The [development standard](docs/DEVELOPMENT_STANDARD.zh-CN.md) is the single source
for architecture constraints, commands, required tests, hardware checks and release gates.
Use the protocol document for the negotiated transport/version, rather than an old migration plan.

Describe the behavior being changed, exact keyboard model/layout and transport when relevant.
Keep host and firmware semantics, failure recovery, tests and documentation in the same change.
Preserve existing unrelated work. A successful build does not establish hardware support;
record candidates and measurements separately in the [verification record](docs/VERIFICATION.zh-CN.md).

Building firmware does not authorize flashing it. New model ports require a dedicated
implementation, recovery baseline and physical verification; Air60 images are not interchangeable
with other Air/Halo models. The [firmware collaboration guide](docs/AI_FIRMWARE_GUIDE.en.md)
explains how to scope that work.

App code and ordinary documentation are MIT. QMK/NuPhy-derived firmware remains
GPL-2.0-or-later. Preserve source notices and third-party artwork attribution.
Do not include generated binaries, recovery images, VIA backups, device dumps or private
Agent configuration/logs in a pull request.
