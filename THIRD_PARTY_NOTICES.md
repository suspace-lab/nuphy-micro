# Third-party notices

NuphyMicro's source tree retains small Agent brand images only as migration and
compatibility test material; the shipped minimal UI does not bundle the legacy
multi-Agent asset set. Those names, logos, and trademarks remain the property
of their respective owners and are not licensed under NuphyMicro's MIT license.

| Asset | Source |
|---|---|
| Codex / OpenAI | [OpenAI brand guidelines](https://openai.com/brand/) and the OpenAI provider asset in the official [OpenCode repository](https://github.com/anomalyco/opencode) |
| Claude Code | Official [Anthropic Claude Code VS Code extension](https://marketplace.visualstudio.com/items?itemName=anthropic.claude-code) |
| Antigravity | Icon from the official [Google Antigravity](https://antigravity.google/) macOS application bundle |
| OpenCode | [OpenCode brand page](https://opencode.ai/brand) and official [OpenCode repository](https://github.com/anomalyco/opencode) |
| Grok | [Grok favicon](https://grok.com/images/favicon.svg) |
| Hermes | Official [NousResearch/hermes-agent](https://github.com/NousResearch/hermes-agent) repository |
| OpenClaw | Official [openclaw/openclaw](https://github.com/openclaw/openclaw) repository |

The Air60 V2 firmware patches link against and modify NuPhy/QMK firmware behavior. The firmware directories are distributed under GPL-2.0-or-later and preserve the original NuPhy/QMK licensing boundary. The source-built enhanced USB firmware pins NuPhy's [nuphy-src/qmk_firmware](https://github.com/nuphy-src/qmk_firmware) commit `f1856912d603800eaca227ae2e1c5c8548fdf261`; the repository is fetched at build time and is not vendored here.

The experimental Codex Micro interoperability decoder was independently implemented from interface facts documented by [FreeMicro](https://github.com/eliBenven/freemicro), Copyright © 2026 Eli Benveniste, MIT License. No FreeMicro source code or binaries are bundled. Protocol observations were cross-checked against the MIT-licensed [Codex Micro Open](https://github.com/arthurcolle/codex-micro-open) project and [Codex Micro Lab](https://github.com/42libft/codex-micro-lab). These are unofficial community projects and their observations are not an OpenAI compatibility commitment.

The optional process-local Codex Micro `node-hid` shim is adapted from [maxxspotter/codex-micro-app](https://github.com/maxxspotter/codex-micro-app) at commit `cf323ada1e9716073d0748caea503f6e0974ba1c`, Copyright © 2026 Codex Micro Phone contributors, MIT License. That project credits and adapts Marcel Pociot's [codex-micro-stream-deck-emulator](https://github.com/mpociot/codex-micro-stream-deck-emulator), Copyright © 2026 Marcel Pociot, MIT License. Both license texts are bundled beside the shim. The shim is unofficial, affects only the ChatGPT process NuphyBar launches, and may require updates when ChatGPT changes its Electron HID integration.

The independent USB VIA module follows protocol and macOS Raw HID implementation patterns from [Keprun/KeebTool](https://github.com/Keprun/KeebTool) at commit `57210be8011a5fa3321bda661081e37d4a7aa533`, Copyright © 2026 Keprun, MIT License. NuphyMicro does not include KeebTool's Keychron-specific UI, firmware, battery, or wireless code.

NuphyMicro is not affiliated with or endorsed by NuPhy, OpenAI, Anthropic, Google, xAI, OpenCode, Nous Research, or OpenClaw.
