# 可观测性实现与验收状态

> 历史记录：NuphyBar 2026-08 的实验与实机证据。文中“当前”、常量、路径和 UI 均指记录当时，
> 不代表 NuphyMicro 当前工作树，也不能作为十键 v3 已实机验证的依据。
> 当前入口见 [文档索引](../README.md)，验证范围见 [验证记录](../VERIFICATION.zh-CN.md)。

本文按 [`OBSERVABILITY_AND_DIAGNOSTICS.zh-CN.md`](../OBSERVABILITY_AND_DIAGNOSTICS.zh-CN.md)
逐项记录当前实现证据。状态区分“已由自动证据证明”“已由实机证据证明”
“已实现但待实机证明”和“未完成”；构建通过不得替代实机结论。

## 证据链与关联

| 要求 | 状态 | 当前证据 |
| --- | --- | --- |
| S0 Source、S1 Normalize、S2 Plan、S3 Encode/Send | 已由自动证据证明 | `DiagnosticTrace` 闭合 schema；source/normalize/plan/transmission 埋点；隐私与 ring-buffer tests |
| F0 RX | 已由实机证据证明 | USB、BLE SAFE、BLE FULL 均返回 raw-change、accepted/rejected 分类 counters；两轮干净 BLE 抓取均为零 reject |
| F1 Commit | 已由自动证据证明 | commit sequence/kind/digest、Commit Receipt、State Proof、C golden vector tests |
| F2 Render | 已由自动证据证明 | owner/layer/effect/RGB/render sequence/PWM tick mirror；State/Render 在同一 tick 冻结 |
| O0 Output | 已由实机证据证明 | UI 可记录“与 proof 一致”“保持原厂灯效”或“闪紫”，带槽位与单调时间；正常分支已确认数字 1 的蓝色呼吸与同 capture Render Proof 一致；factory 分支已确认数字 7 保持原厂灯效并保存 `observedFactoryEffect=true`；异常分支已确认数字 1 呈紫色，并保存 `observedFlashingPurple=true` |
| appSessionId、txSequence、captureId | 已由自动证据证明 | 64-bit 随机 session、32-bit 单调 tx、32-bit capture；timeline tests |
| wireNonce 关联 | 已由自动证据证明 | trace schema 4 为出站 DIAG_REQUEST 与入站 HELLO/Receipt/State/Render/Counters 保存 7-bit nonce，并为原厂实物观察保存闭合布尔字段；END barrier 同时要求新 HELLO epoch 与精确 nonce，tests |
| firmwareBuildId | 已由实机与自动证据证明 | build wrapper 对排序后的 `keymap/src/patches` 内容生成稳定 32-bit 指纹；当前实机为 `0xA1A6D165`，已由 BLE HELLO、完整 before/after counters 和两类固件故障包共同核对 |
| firmwareBootId | 已由实机证据证明 | 初版重复 `34069` 后改为 keyboard EEPROM 持久递增；最终固件连续冷启动为 `34363 → 34364`，wrap/初始化另有 host tests |
| commitSequence、renderSequence | 已由自动证据证明 | transport/render mirror host tests |

## 状态证明、协议和运行时边界

| 要求 | 状态 | 当前证据 |
| --- | --- | --- |
| 14-byte canonical state 与 CRC16-CCITT | 已由自动证据证明 | Swift/C 相同 golden vector `6FB8`，reserved/inactive bits fail closed |
| State Proof event remaining time | 已由自动证据证明 | 100ms 单位的 10 槽 remaining 值及 decode tests |
| Render Proof | 已由自动证据证明 | factory/agent、layer、event、selected、缩放前后 RGB、flush tick |
| 2,048 条/10 分钟 ring | 已由自动证据证明 | age/capacity tests |
| 60 秒会话且不续 Agent TTL | 已由自动证据证明 | begin timeout、半包 timeout、TTL anchor firmware tests |
| HELLO 能力门槛与旧固件兼容 | 已由自动证据证明 | App 仅在合法 HELLO 后开放 logical 87；legacy usage decoder tests |
| framed usage、CRC、重复 symbol、截断、超时、中断 | 已由自动证据证明 | Swift codec tests 与 C encoder tests |
| proof/receipt 队列不破坏帧边界 | 已由实机证据证明 | 延迟 active ACK 固件刷入后，真实 App 60 秒会话完整取得同 nonce State/Render Proof 与前后四页 counters；会话内 reject/drop 增量均为 0，timeline 无 interrupted/invalid/CRC/timeout |
| counters before/after | 已由实机证据证明 | 每种 reject reason 可独立观察；四页同 nonce、同一固件冻结快照；实机量得首个 page 因队头长帧可在约 8.8 秒到达，App 已把单页等待从 8 秒提高到有余量的 20 秒；A1 固件进一步在诊断超时后仅允许只读 COUNTERS，真实故障包已取得 `diagnosticMode=false` 的完整 after snapshot |
| BLE 跨重启定位摘要 | 已由自动证据证明 | keyboard EEPROM 保存上一段 BLE 会话的 raw/wake/accepted/commit/reject/capability 位图；USB `0x4F` byte 16 只读返回，且不包含按键或任务内容；初始化、迁移、递增、wrap 有 host tests |
| QMK Console 关联日志 | 已由源码审计证明 | 对 firmware `uprintf`/console 出口的全量静态检查显示，所有新增日志均使用 `agentdiag v/boot/capture/stage/...` 闭合前缀；pinned QMK 构建同时证明这些出口可编译 |
| USB 同等级 State/Render Proof | 已由实机证据证明 | PID `0x3255`；真实 `0x4F` schema/build/boot、Lighting ACK、begin/capture State、同 nonce Render、四页 Counters 全部通过；expected 与 firmware canonical JSON 无差异 |
| TRACE_CHUNK 工程 ring | 未完成 | §6.2 仅把它列为工程模式建议类型，P2 完成定义不要求；frame type 已保留，当前 QMK Console 结构化 trace 已可用 |

## App、归因和支持包

| 要求 | 状态 | 当前证据 |
| --- | --- | --- |
| 设置页 build/boot/capability/generation/sequence/digest | 已由自动证据证明 | Diagnostics UI 与 Swift 编译测试 |
| 十槽对账表和槽位抓取 | 已由自动证据证明 | Source/App/Firmware/Event/Selected/Owner/RGB/Verdict 表 |
| 自动归因第一处不一致 | 已由自动证据证明 | Source、Normalize、Plan、Encoder、HID、RX、Parser、Commit、Render、Factory、Output fixture matrix |
| capture 时冻结 source/expected | 已由实机证据证明 | App 在入口先建立 raw-disabled capture，再重采 S0/S1；槽位抓取时把最新 S0/S1 冻结为同一证据对，source 消失时不回填旧 prelude/current expected；自动测试证明 before-counters 完整后才开放 raw symbols；真实 BLE 包 `NuphyBar-Diagnostics-20260829-112407-3472808546` 的 `source-state.json` 精确选择同 capture 最后一条 source（monotonic `185106179`），而非入口 source（`185041487`）或 30 秒 prelude 的未标记 source |
| 诊断 single-flight | 已由自动证据证明 | preflight/活动 capture/after-counters 期间 UI 禁用重复开始，模型入口使用同一纯函数 gate 再校验；回归测试覆盖活动会话、counter 阶段和 transport 未就绪 |
| 诊断包固定文件集与缺失证据显式标记 | 已由自动证据证明 | schema 2 固定 12-file package，增加 `fault-injection.json`；拒绝覆盖已有目录 |
| 隐私边界 | 已由自动证据证明 | 闭合 Codable schema；无任务 ID/标题/提示词/正文/用户名/完整路径/普通按键；入站 raw 仅接收保留的 3-bit diagnostic usage 且仅在活动 capture 保存；tests |
| capture-scoped timeline | 已由自动证据证明 | 支持包保留本次 BEGIN 前 30 秒、60 秒 capture 及其后 60 秒；遇到下一 capture 立即截断，并排除其他 capture 的事件；边界 test |
| system-log.txt | 已由自动证据证明 | 最近十分钟当前进程 HID OSLog，经 marker 白名单、路径/邮箱脱敏与行长限制后导出 |
| App build/commit | 已由自动证据证明 | bundle version/build 与 `CFBundleGitCommit`（含 dirty 标记）进入 UI 和 manifest |
| CLI 时间线与 expected-state 导出 | 已由实机证据证明 | USB、BLE SAFE、BLE FULL 均产生 manifest、expected、State/Render Proof、四页 counters 与 timeline；BLE expected/actual 逐字段一致 |
| Desktop 去敏录制与 mock 回放 | 已由实机证据证明 | Native Shim 实录 50 条、12 种槽位组合；schema 2 仅含规范化槽位/选择/generation/时间；完整顺序回放后 UI 显示 `source=50(mock)`，无需重启 Desktop |

## 故障注入与 P4

| 要求 | 状态 | 当前证据 |
| --- | --- | --- |
| 十类故障的归因规则 | 已由自动证据证明 | `DiagnosticVerdictTests` 覆盖 11 个首个失败层级；受限 probe 与 App engineering picker 只暴露闭合语义故障，不开放任意 HID byte；picker 也可在已确认 SAFE capability 时发送受限 phase 注错；firmware kind 5/6 分别覆盖过期 event 与错误颜色，END/60 秒超时自动清除 |
| 每种 firmware reject reason | 已由自动证据证明 | `test_diagnostics.c` 独立注入 10 种原因 |
| 一次真实 60 秒会话内完成十类注入 | 部分实机证明 | 真实 App UI 已完成 Native Shim、normalize、delivery policy、HID write、snapshot CRC 与 metadata missing 六类完整包；A1 上的过期 event、renderer wrong color 和 SAFE phase 也都已取得完整 before/after counters、State/Render 和 fault record；factory owner 正常边界与 BLE 重连亦已完成。其余注入组合仍以自动 fixture 为证，不合并冒充一次会话内十类全部实测 |
| SAFE、FULL、USB 实机矩阵 | 已由实机证据证明 | Air60 V2 ANSI：USB PID `0x3255`、SAFE capability `2`、FULL capability `1`；三种承载均完成同 nonce State/Render 与四页 counters |
| Mac 唤醒、BLE 重连、输入/TTL/功耗 | 部分实机证明 | BLE OFF→蓝牙重连后 A1 HELLO、FULL capability、增强开关和 mock 自动恢复；第二次物理重连由同一 macOS bootUUID 的 unified-log `machTimestamp` 闭合为 disconnect→App HID ready `7431.584292 ms`，固件 boot `34366→34367`；强杀 App 且不发送 RELEASE 后，用户确认约 20 秒内数字 1 恢复原厂灯效，随后 App 重启与 mock 回放可再次接管；增强接管开启时，用户完整输入并原样返回 `1234567890 qwertyuiop asdfghjkl zxcvbnm`，功能层面未见丢键、乱序或拦截；Mac 完成 13 秒真实睡眠并因 HID Activity 唤醒，App 自动恢复蓝牙、A1/FULL、mock source、digest match 与增强接管，用户确认数字 1 蓝色 Agent 灯效恢复。精确输入延迟、wake-to-ready 与功耗仍待实测 |
| O0 实物观察 | 已由实机证据证明 | 正常 capture 中用户确认数字 1 的蓝色呼吸与 Render Proof `41,67,218` 一致；factory capture 中用户确认数字 7 保持原厂灯效，timeline schema 4 保存 `observedSlot=6`、`observedFactoryEffect=true`，verdict 为 `consistent/high`；错误颜色 capture 中用户确认数字 1 呈紫色（呼吸幅度不明显），同一 timeline 保存 `observedSlot=0`、`observedFlashingPurple=true`，verdict 为 `firmwareRenderer/high` |

## 当前自动验证基线

- Swift Testing：158 tests passed（含 App 内 SAFE phase 闭合注错入口、factory owner、超时后实物观察关联、wake/reconnect 单调时钟、缺失 source 降级，以及禁止从 prelude/其他 capture 或其他 App session 回填 source）。
- Firmware host tests：protocol 与 diagnostic codec passed。
- pinned QMK build：passed；当前候选文件大小 `77440` bytes（QMK payload `77424` bytes）。
- 当前实机 build ID：`0xA1A6D165`；binary SHA-256：
  `217f517d4a4e10ed1d380afd6c22f8a82f90361549c0cae09fc90919d8a76e0a`。

当前实机已运行 `0xA1A6D165`。它允许诊断模式 60 秒自动退出后只读 COUNTERS，
以闭合 after-snapshot，同时继续拒绝 State/Render/fault；该路径已由真实 BLE 支持包
复验。任何后续固件修改都必须
重新构建并更新候选 ID/hash，不得把自动构建证据写成实机通过。

## P4 实机执行门槛与记录

### 最终结果（2026-08-29）

- USB Raw HID：build `0x20260829`、schema 1、PID `0x3255`；expected 与
  firmware canonical state 一致，State/Render Proof 与四页 counters 完整，零 reject、
  零 dropped frame。
- BLE SAFE 干净抓取：capability `2`、boot ID `34362`、commit sequence `2`；
  expected 与 firmware state 逐字段一致；slot 0 为
  `owner=agent/layer=base/state=off/RGB=48,48,48`；96 次 raw change、5 个 accepted
  packets、零 reject、零 dropped frame。HELLO 至最后 counter page 的 timeline 为约
  60 秒，证明长帧在真实 BLE 链路可连续完成。
- BLE FULL 干净抓取：capability `1`、boot ID `34364`、commit sequence `2`；
  expected 与 firmware state 逐字段一致；同一 slot Render Proof 为
  `owner=agent/layer=base/state=off/RGB=48,48,48`；29 次 raw change、9 个 accepted
  packets、零 reject、零 dropped frame。
- 冷启动身份：实机连续返回 boot ID `34363 → 34364`。
- 真实 App / Native Shim：App `0.5.9(25,328c6de23664-dirty)` 收到 Desktop source，
  通过 BLE FULL 完成一次真实 60 秒 UI 会话。该次支持包的 frozen expected 与同次
  State Proof 均为 `B41C`；UI 曾错误地把它与会话结束后的新 heartbeat receipt `4D44`
  比较，现已改为只比较同次不可变 proof。随后实录 50 条 Desktop 状态（12 种组合），
  完整 mock 回放得到 `source=50(mock)`，证明后续回归不需要再次重启 Desktop。
- 随后的完整 UI 审计发现，App 周期 recovery snapshot 的 active ACK 会在固件端取消
  正在发送的 State/Counters frame，表现为 `diagnosticInterrupted`、`invalidFrame`、
  `invalidCRC`，并让槽位按钮在 60 秒内始终禁用。host decoder 已修正为允许 ACK、
  电量和 Agent Key 与诊断帧交错；固件已改为 in-flight proof 完成后再发延迟 ACK。
  该结论来自两份真实支持包。修复固件刷入后的支持包
  `NuphyBar-Diagnostics-20260829-064004-2597814855` 已完成最终复验：同次
  expected/firmware digest 均为 `A43D`，slot 0 Render Proof 为
  `owner=agent/layer=3/effect=breathe/RGB=41,67,218`；用户确认实物一致，verdict 为
  `consistent/high`。前后 counters 均完整，60 秒内 accepted/commit 增加 29，reject
  保持 3、dropped frame 保持 0，timeline 无新增 interrupted/invalid/CRC/timeout。
- 此轮还发现并修复了一个 App-only 刷新缺陷：四页前置 counters 已完整收到，但
  `diagnosticCounterCapturePhase` 被 Observation 忽略，使槽位按钮仍显示禁用。将该阶段
  恢复为可观察状态后，按钮在约 3 秒内解锁并完成同次 State/Render capture；不需要
  再重启或重刷键盘。完整 Swift 基线仍为 141 tests passed。
- 实机闭环中额外修复三处只会在真实链路暴露的问题：macOS 9-byte shared endpoint
  release report 的 report ID 被误判为普通键中断；HELLO 被错误限制为每次 MCU boot
  仅发送一次；FULL logical `87` 与 LONG WAKE raw byte 冲突。对应回归测试已进入
  141 项 Swift 基线。
- A1 固件 `0xA1A6D165` 刷入后，BLE HELLO 返回该 build ID。过期事件完整包
  `NuphyBar-Diagnostics-20260829-095352-3330052755` 在 slot 6 保存
  `firmwareRetainsExpiredEvent`，verdict 为 `firmwareStateLifecycle/high`、
  `firstMismatch=expiredEventRetained`；before/after counters 均 available，after 明确为
  `diagnosticMode=false`。这证明诊断超时后只读 COUNTERS 的收尾路径已在真机闭环。
- 错误颜色完整包 `NuphyBar-Diagnostics-20260829-100138-1813731236` 在 slot 0 保存
  `rendererWrongColor`，Render Proof 为 `owner=agent`、`layer=selected overlay`、
  `effect=breathe`、`RGB=128,32,160`，verdict 为 `firmwareRenderer/high` 且无缺失证据。
  用户同时确认数字 1 呈紫色（呼吸幅度肉眼不明显）；同一 timeline 保存
  `observedFlashingPurple=true`，before/after counters 均完整且 after 为
  `diagnosticMode=false`。
- 新 boot `34364` 的第一组有效 metadata/snapshot 已把 A1 锁定为 SAFE；App UI 明确显示
  capability `SAFE`，正常 expected/actual digest 均为 `847F`。随后完整包
  `NuphyBar-Diagnostics-20260829-101757-466433753` 在 slot 0 保存 `safePhase`，正常
  State/Render 仍一致，而 before/after counters 的 `safePhaseSync` reject 从 `65` 增至
  `67`，verdict 为 `firmwareParser/high`、`firstMismatch=parserReject.safePhaseSync`，
  无缺失证据且 after 为 `diagnosticMode=false`。外部 probe 因 macOS HID 权限被拒且没有
  发送帧；因此同一受限注错被接入已获授权的 App 工程 picker，并由 151 项 Swift tests
  覆盖后部署。
- SAFE 验收后 App 偏好恢复 FULL，下一次物理重启返回 boot `34365` 并锁定 FULL。随后
  键盘 OFF 5 秒再回蓝牙，App 自动重新枚举，boot 增至 `34366`，A1 HELLO、FULL capability、
  50 条 mock source 与增强开关均恢复。为验证真正的 Agent lease fail-open，测试用
  `SIGKILL` 终止 App，确保没有正常 shutdown RELEASE；用户确认数字 1 的蓝色接管灯在
  约 20 秒后消失并恢复原厂灯效。重新启动 App、回放 mock 后，同一 boot `34366` 再次
  返回 FULL HELLO 并恢复增强接管。
- factory owner 正常边界最终包
  `NuphyBar-Diagnostics-20260829-104639-443471664` 在 active key count 为 3 时抓取
  slot 6（数字 7）：State Proof 为 off，Render Proof 为 `owner=factory`、
  `effect=factory`、`RGB=0,0,0`（该 RGB 表示 Agent 不渲染，并非把原厂动态颜色伪装成
  黑色）。用户确认实物保持原厂灯效；timeline schema 4 保存同一 captureId 的
  `observedSlot=6`、`observedFactoryEffect=true`，verdict 为 `consistent/high`、无缺失证据。
  before/after counters 均完整，reject 与 dropped frame 无新增，after 明确为
  `diagnosticMode=false`。同时修复了两处由此次实测发现的 App 归因问题：预期的 factory
  owner 不再被误报为 `factoryRGB/high`；超过原始 60 秒才完成的人眼观察仍关联原 capture，
  但不会重新开放 raw-byte 采集。
- 在增强接管与 50 条 mock source 均启用时，用户按要求输入
  `1234567890 qwertyuiop asdfghjkl zxcvbnm`，返回文本逐字符一致。该证据只证明功能层面
  未见丢键、乱序或普通按键被 Agent 协议拦截，不替代精确延迟仪器测量。
- macOS `pmset` 记录 18:48:48 因合盖进入 Sleep，18:49:01 因 HID Activity 从
  Deep Idle 唤醒，睡眠 13 秒。唤醒后 App 无人工重连即显示 Air60 V2 蓝牙已连接、
  A1 build `0xA1A6D165`、同一 boot `34366`、FULL capability、`source=50(mock)`、
  expected/actual `B41C` match，增强开关保持开启；用户确认数字 1 已恢复蓝色 Agent
  灯效。该证据证明功能恢复，不把人工看到界面时刻冒充精确的 wake-to-recovery 延迟。
- 修复 capture 入口顺序后，真实 BLE 包
  `NuphyBar-Diagnostics-20260829-111147-4284120004` 复验了同一 capture 的来源闭环：manifest、
  两条 `sourceSnapshot` 与超出 raw 窗口后记录的 `observedOutput` 均为
  `captureId=4284120004`；包内固定 12 个文件齐全，State/Render Proof nonce 同为 `3`，
  verdict 为 `consistent/high` 且 `missingEvidence=[]`。全部 JSON 可解析；对用户名、完整
  `/Users/` 路径以及本轮普通输入样本的实际内容扫描均无命中；573 条带 raw 的事件全部属于
  本 capture，单条最多 7 bytes。该包没有 `systemWake`，与 `pmset`
  在本次用户报告恢复前后未记录新 Sleep/Wake 一致，不能用来声称取得了精确唤醒延迟。
- 部署进一步收紧的导出边界后，真实 BLE 包
  `NuphyBar-Diagnostics-20260829-112407-3472808546` 证明槽位抓取会把最新 S0/S1 作为一对
  冻结：`source-state.json` 为同 capture 的后一条 source，monotonic `185106179`，而不是
  入口 source `185041487`，也不是 30 秒 prelude 中无 captureId 的 35 条 replay source。
  固定 12 文件与全部 JSON 校验通过，State/Render 一致；因本轮没有把先前肉眼观察冒充新
  观察，verdict 正确保留为 `consistent/medium`、`missingEvidence=[observedOutput]`。
- 第二次 BLE OFF→蓝牙复验在 App 仍运行时发生：macOS unified log 对 NuPhy 的
  `Device disconnected` 为 19:27:06.050920、`NuPhy Bluetooth keyboard HID session is ready`
  为 19:27:13.482504；两条记录的 bootUUID 均为
  `090B186F-0725-487F-8A37-CD6350824B47`，`machTimestamp` 分别为
  `13214623768508` 与 `13214802126531`。本机 `mach_timebase_info=125/3`，因此连续时钟
  disconnect→ready 为 `(178358023 × 125/3) ns = 7431.584292 ms`。固件 boot 同时由
  `34366` 增至 `34367`，最终 App 恢复 A1/FULL、50 条 mock 与增强接管。该数值是
  Bluetooth stack 断开到 App HID ready 的端到端单调耗时，不把开关 OFF 的人工停留时间
  计入，也不冒充尚未完成的输入或 wake-to-ready 测量。
- 首次尝试刷入 A1 后曾出现键盘完全不枚举、QMK Toolbox 与 `dfu-util` 均无设备的恢复
  事件。通过有线模式下的硬件 DFU 入口重新刷写后，USB/蓝牙与 A1 HELLO 均恢复。
  现有证据不能区分首次写入不完整、模式/线材状态或候选固件启动异常，因此不把原因
  武断归给任一层；但后续刷写步骤必须保留官方恢复固件并先验证硬件 DFU 可达。

因此 SAFE/FULL/USB 的协议与 proof 矩阵、真实 App 60 秒正常路径、Agent 与 factory
两条 O0 正常实物路径、两类固件故障、SAFE phase parser 故障、紫灯异常 O0 路径、
BLE 重连、Mac 睡眠/唤醒、TTL fail-open 以及普通输入功能检查均已通过。仍未完成的是
FULL/SAFE/USB 各自完整执行十类注入矩阵、factory owner 下的真实紫色原厂灯效注入，
以及精确输入延迟、wake-to-ready 与功耗测量；这些项目不得由自动 fixture 或当前功能性
证据代替。

### 调试历史（已闭环）

2026-08-29 的只读 HID 枚举只发现 Bluetooth Low Energy 设备
`NuPhy Air60 V2-1`，未发现 USB Raw HID 或 STM32 DFU 接口。随后运行现有固件的
BLE 诊断探针：连接成功，但 20 秒内没有收到合法 HELLO；host 按能力门槛停止，
没有发送 DIAG_REQUEST，也没有生成伪造 proof。这证明当前键盘固件不足以完成 P4，
而不是链路根本找不到设备。因此本轮没有刷写，也没有把自动测试结果冒充为实机
验收。刷写属于会改写键盘固件的高风险操作，必须由用户明确授权，并把 Air60 V2
ANSI 切到有线/DFU 后才能继续。

用户随后报告已完成刷写，但 host 枚举仍只看到 BLE PID `0x3246`。分别以 FULL
8-bit 和 SAFE 5-bit 发送 recovery snapshot 均未在五秒内收到基础 ACK，诊断导出
也未收到 HELLO。此结果不能证明新 binary 已在 STM32 上运行：下一步必须先把键盘
物理切到有线模式，看到预期 USB Raw HID PID `0x3255`，再读取 `0x4F` 中的 build
ID/boot ID；在完成该校验前不把“已刷写”记为通过。

用户将键盘切到有线模式后，BLE PID `0x3246` 已从枚举中消失，证明模式切换确实
发生；但 macOS 的 IOUSB topology 与 `hidutil list` 均未出现任何 NuPhy、vendor
`0x19F5` 或 Raw HID PID `0x3255`。因此当前阻塞点是 USB 数据设备未枚举（线材、
接口、hub、供电/重插或模式），尚未进入 USB capability/协议校验阶段。

重新插入数据线后 USB PID `0x3255` 正常枚举。真实抓取返回 firmware build
`0x20260829`、schema 1、capability auto；expected 与 firmware canonical state
逐字段完全相同，slot 0 Render Proof 为 `owner=agent/layer=base/state=off/RGB=48,48,48`，
四页 counters 显示一次 snapshot commit、零 reject、零 dropped frame。抓取同时发现
两次冷启动 boot ID 都为 `34069`，推动 boot ID 改为 EEPROM 递增。该阶段 binary
`05bd0a4c…26342dc6` 刷入后，两次冷启动分别返回 `34363`、`34364`；两轮 expected
与 firmware canonical state 都无差异，且均为一次 commit、零 reject、零 dropped
frame。至此 USB proof 与 boot identity 已由最终固件实机证明。

随后 BLE SAFE 抓取在基础 snapshot ACK 前超时；切回 USB 会重启 STM32，原先的 RAM
counters 因而无法区分 nRF 未转发与 STM32 decoder 未接受。为把下一轮失败精确定位，
当时待刷 binary 在 keyboard EEPROM boot record 中加入隐私安全的上一段 BLE 会话摘要，
并由 USB capability byte 16 暴露：bit 0 raw seen、bit 1 wake qualified、bit 2 packet
accepted、bit 3 snapshot committed、bit 4 rejected、bit 5 SAFE、bit 6 FULL。摘要只在
位图变化时写入，不保存普通按键、任务或用户内容。该版本已通过 136 项 Swift tests、
firmware host tests 和 pinned QMK build。实机 SAFE→USB 读回摘要为十进制 `23`
（raw、qualified WAKE、accepted、rejected；无 snapshot commit），证明 nRF 转发、
LONG WAKE 与至少一个 logical packet 已通过，失败收敛到 SAFE symbol/snapshot parser。
同轮 USB counters 暴露同一 raw 电平被每次 25ms poll 错计为 duplicate，累计
`346282` 次 reject；这不是 346282 个真实无线包。

基于该证据，当时待刷 binary 把 SAFE symbol hold 从 30ms 提高到 60ms，以覆盖至少
两个 25ms poll；固件忽略非 WAKE 的未变化 raw 电平，并在完整 bootstrap logical 后
把 AUTO 锁定为 SAFE。新增 host tests 覆盖 AUTO→SAFE 和 held-level 非 duplicate，完整
Swift 136 tests、firmware host tests 与 pinned QMK build 均通过；仍需下一轮实机证明
snapshot commit、ACK 与 HELLO。

60ms SAFE host 与上述固件刷入后的第二轮实机摘要为十进制 `55`：raw、qualified
WAKE、accepted、rejected、SAFE 均置位；counters 仅有 4 次 reject，其中 2 次
snapshot timeout、2 次因 timeout 后 fragment 被当作未同步 delta 的 expired-state，
且 48 次预期 raw 变化全部被观察。这证明漏采已经消失，剩余问题是 SAFE 一个 logical
需要约 300ms，而 snapshot/DIAG_REQUEST 仍共用 FULL 的 250ms 半包 deadline。当时
待刷 binary 因此保留 FULL 250ms，并把 SAFE 半包 deadline 调整为 500ms；新增边界
host test，firmware host tests 与 pinned QMK build 均通过，仍待实机最终确认。

500ms 版本的第三轮结果仍为摘要 `55`，但 `observedRawChanges=48` 且
`lastLogical=96`（全 off snapshot 的最后一个 fragment），证明五个 snapshot logical
均已解出。整轮命令的 wall time 扣除 8 秒 ACK wait 后约为 5.7 秒，显示实机每次
`IOHIDDeviceSetReport` 还有约 40ms 阻塞开销，使相邻 SAFE logical 接近 500ms 并命中
deadline。当时待刷 binary 将 SAFE 半包 deadline 提高到严格有界的 1000ms，FULL 仍为
250ms；对应 999/1000ms 边界 host test 与完整 QMK build 通过，仍待实机确认。

纯 BLE 正常路径继续暴露了跨 transport/process epoch 的陈旧证据问题。App 现已在
USB 断开或接通时清空 BLE wire snapshot/metadata 缓存；50 条录制消息 replay 结束后
强制补发 authoritative snapshot；诊断 BEGIN 使用 capture nonce 过滤 State Proof，
并在 BLE transport preflight 完成后才发送 BEGIN。后续完成性审计又发现
preflight 只重发 base snapshot，遗漏 `complete/error` event overlay；现已按冻结 snapshot
逐槽补发 recovery event。真实 App verdict 也已从简化的 expected/firmware/render 比较
接到完整 pipeline evidence builder：当时的 trace schema 3（后续升级为 4）保留隐私安全的 event type 与
request/response `wireNonce`，按
txSequence 重放 metadata/snapshot/delta/event logical codes，并优先归因 normalize、plan、
encoder 与 HID send 的首个不一致。新增回归测试证明 event 完整时为 consistent、缺失
event 定位 encoder、写失败定位 HID；raw-byte capture 不再从按钮点击开始，而是等待
transport preflight、preflight BEGIN/State Proof 以及完整 before-counters，第二次 BEGIN
成功发送后才锚定严格 60 秒；失败 BEGIN 会取消 capture 而保留去敏 prelude。parser
reject delta 也已从 commit-window 分支中独立出来，
即使普通 slot capture 本来不产生新 commit，前后 counters 的分类增量仍优先定位到
firmware parser。支持包 timeline 也已限定为本次 BEGIN 前 30 秒、60 秒 capture 及
其后 60 秒，并在下一 capture 开始处截断，避免跨会话混入后续无 capture 事件。
对应 Swift 基线为 148 tests passed。实机日志进一步证明：前一个被终止 App 留下的
长诊断帧可在固件队列持续超过 40 秒；旧候选上 App 发送 END 后仍因 FIFO 排队而无法
建立新会话。build `0x199FBCD4` 已刷入并由 BLE HELLO 实机确认，证明抢占实现本身可
使一轮真实 App BEGIN 返回 `commit=32 / expected=B41C / actual=B41C`。但连续复验也证明
BLE 输入侧偶发丢失单次 END 时，固定等待仍不能证明 barrier 已成立：
`NuphyBar-Diagnostics-20260829-073733-1903133143` 在 BEGIN 后只记录旧队列尾部和普通
`HELLO(nonce=0)`，没有同 nonce State Proof。

为避免只看到完整 frame 才能判断，App 新增保留 usage `0x9D...0xA4` 的入站 3-bit symbol
trace；仅活动 capture 保存 raw 值，普通按键永不进入该流。包
`NuphyBar-Diagnostics-20260829-073340-290542163` 的 918 个 symbol 证明 State Proof、
Commit Receipt 和 counters frame 都完整到达；真正的问题是 App 的 8 秒 page timer 在
首个实机 counters 约 8.8 秒到达前已发起重试，重复长帧随后使页面永久错位。单页等待
现为有余量的 20 秒。

当前候选进一步把 END 变成 nonce 关联的可确认 barrier：固件完成抢占后回送
`HELLO(END nonce)`；App 必须收到同 nonce HELLO，最多有界重试三次，随后发送 authoritative
snapshot 并等到新的 `HELLO(nonce=0)`，才发送 preflight BEGIN。当前候选已由实机报告
`0x047214E6`，文件大小 `77096` bytes（QMK payload `77080` bytes），SHA-256 为
`0f32a26de29f0f3ff3432bdcfc2a0dc0a0b10fa06566cbb5067222b928a5d732`；binary 中已核对
little-endian 指纹 `E6 14 72 04`。包
`NuphyBar-Diagnostics-20260829-075158-201282244` 真实记录了
`END(nonce=2) → HELLO(nonce=2) → HELLO(nonce=0) → BEGIN(nonce=68)`，随后同 nonce
State Proof 与 Commit Receipt 一致，证明 nonce barrier 已在 BLE 实机成立。该包同时暴露
了新的 UI 编排缺陷：before-counters 四页约占 40 秒，旧实现从 preflight BEGIN 就开始
倒计时，导致槽位按钮几乎没有可用窗口且 after-counters 不完整。App 现改为 before-counters
完整后再次发送同 capture nonce 的 BEGIN，同时重新武装固件超时；只有第二次 BEGIN 发送
成功才激活 raw bytes 并开始严格 60 秒窗口。transport/diagnostic host tests、Swift 148 tests、
`git diff --check` 与 pinned QMK build 均通过。修正后的包
`NuphyBar-Diagnostics-20260829-080042-2600090768` 已完成真实 BLE 复验：before/after
counters 均完整，reject 与 dropped-frame 增量均为 0，结束时 `diagnosticMode=false`；槽位 1
返回 `owner=agent/layer=selectedOverlay/breathe/RGB=43,71,230`，结合 O0 人工“一致”记录得到
`consistent/high`。长会话也证明 2048 条 trace 容量会被 3-bit symbol 挤满，因此默认有界
容量提高到 8192，确保同一最终包保留最早的 END/HELLO barrier 与 after-counters。

第一轮真实 parser 故障注入还修正了两处 harness 编排问题。独立 probe 过去默认 SAFE，
若目标 App 会话为 FULL，所谓坏 CRC 帧会被另一 capability 解释成合法 logical 并改写状态；
`agent-wire-probe --inject-agent-wire-fault` 现强制要求显式
`--agent-wire-mode full|safe`。随后包
`NuphyBar-Diagnostics-20260829-081216-1078676358` 在正确 FULL 模式下证明 after-counters
相对 before 新增一个 `snapshotCRC` reject，canonical state 保持 `B41C`。该包也暴露 App
只在 State/Render Proof 到达时计算 verdict、after-counters 完成后未重算，导致 UI 仍停留
`consistent`；现已在完整 counters 组装后立即重新运行归因。后续实机复验先发现普通
30ms 工程注入在 25ms firmware poll
上仍可能漏一个 FULL fragment，使故障降级成 `snapshotTimeout`；probe 的有界故障帧现统一
使用 60ms symbol 间隔。最终包
`NuphyBar-Diagnostics-20260829-082259-258089015` 已精确通过：UI 与导出均为
`firmwareParser/high`、`firstMismatch=parserReject.snapshotCRC`，before→after 只有
snapshotCRC counter 从 1 增到 2，其他 reject 分类不变，`droppedDiagnosticFrames=0`，
结束时 `diagnosticMode=false`。

metadata-missing probe 也改为在同一个跨进程 transmission lock 内原子发送
`RELEASE + snapshot-without-metadata`，避免运行中的 App 在两帧之间补入 metadata。实机包
`NuphyBar-Diagnostics-20260829-083408-157680635` 返回
`firmwareParser/high`、`firstMismatch=parserReject.metadataRange`；before→after 的
`releaseCount` 增加 1、`committedMetadata` 保持 50，证明 fault 窗口没有 metadata commit。
该轮槽位 capture 发起过晚，未取得 matching State/Render Proof；但 parser 归因只依赖同一
capture 的完整 classified before/after counters，因此该结论仍为高置信度。

App 内的 engineering picker 现已完成四类受限语义注错实测；每个支持包都以 schema 2
manifest 和独立 `fault-injection.json` 明示注入内容，不接受任意 HID byte：

- `NuphyBar-Diagnostics-20260829-085852-3879005679`：空槽 source 被改写，定位
  `stateSource/high`、`firstMismatch=sourceState`；同 nonce State/Render 与前后 counters
  完整，reject 与 dropped frame 无增长，结束时 diagnostic mode 已关闭；
- `NuphyBar-Diagnostics-20260829-090226-2628004495`：S0 保持原值、S1 被改写，定位
  `appNormalize/high`、`firstMismatch=normalizedState`；
- `NuphyBar-Diagnostics-20260829-090603-3695936809`：S1 正确、S2 丢失 delta，定位
  `appDeliveryPolicy/high`、`firstMismatch=plannedState`；
- `NuphyBar-Diagnostics-20260829-091153-3632636350`：tx sequence 33 / nonce 3 只有
  `plan` 与 `kind=failure, errorCode=reportFailed, rawByteCount=0, durationMs=0`，没有成功
  encode/send 或 matching State/Render，定位 `hidTransport/high`、
  `firstMismatch=hidWrite`；前后 counters 完整且 diagnostic mode 最终关闭。

这轮 BLE UI 抓取还发现诊断 logical 原先只保持 30ms，最后一个 nonce symbol 偶发未跨过
25ms firmware poll；失败包 `NuphyBar-Diagnostics-20260829-085306-3145661351` 因而收到
后一条 heartbeat 组成的 nonce 80 proof，而非请求 nonce 3。host 现将每个诊断 logical
保持 60ms。后续失败包 `NuphyBar-Diagnostics-20260829-092233-4129728681` 又证明旧循环
只在 logical 之间等待，最后一个 logical 实际仍可被 heartbeat 立即覆盖：counter nonce
再次变成 80，最终 metadata 的 selected key 也未提交。发送循环现对最后一个 logical 同样
执行驻留；回归测试同时校验 hold 数量等于 packet logical 数量。修复后实机 preflight 的
expected/actual 均恢复为 `B41C`，四页 before-counters 一次完成。

build `0xD8C53535` 上的过期 event 实测包
`NuphyBar-Diagnostics-20260829-092911-3735529176` 已取得 nonce 3 State/Render Proof：槽位 7
的 Source/App 为 off + none，firmware 却保留 `cancelled` 且 `eventRemainingMs=0`，归因
`firmwareStateLifecycle/high`、`firstMismatch=expiredEventRetained`，注错文件明确记录
`fault=firmwareRetainsExpiredEvent, slot=6`。该包同时暴露 60 秒边界竞态：固件先自动退出，
App 随后的 after-counters 被“非活动会话”规则拒绝。新候选只放行超时后的只读 COUNTERS，
不重新开启诊断模式或 fault；完整闭环仍待刷入复验。

反复部署 App 时还发现 `shutdown()` 为释放键盘接管复用了“用户关闭增强”的路径，导致
每次 Command-Q 都把 `enhancedKeyboardEnabled` 持久化为 false。现已区分 user disable 与
app shutdown：退出仍发送 disable 并释放运行时状态，但保留用户开启偏好；自动测试与一次
真实退出→重启均确认开关保持 on。

SAFE phase 复验前已把 App 临时切为 SAFE，但当时 firmware boot 已由早先 FULL metadata/
snapshot 将 AUTO capability 锁定为 FULL；SAFE 帧按设计被忽略且不会返回 HELLO。之后通过
键盘 USB→蓝牙切换取得新 boot `34364`，第一条有效 SAFE metadata/snapshot 成功锁定 SAFE，
并完成上述 parser 注错包。验收后 App 偏好已恢复 FULL，避免日常使用留在慢速 SAFE。

P4 收尾状态继续遵循“失败时保留支持包、不覆盖既有结论”：

1. `0xA1A6D165` 的过期 event、renderer 错色、新 boot SAFE phase、factory owner 与 BLE 重连均已闭合；
2. BLE 断开/重连、20 秒 Agent TTL、Mac 睡眠/唤醒和普通输入功能均已实机通过，BLE disconnect→App HID ready 的单调耗时为 `7431.584292 ms`；精确输入延迟、wake-to-ready 与功耗仍需外部仪器或新实机 capture；
3. factory owner 的真实输出观察已与 owner/layer/effect 对账，并以独立 `factoryEffect` 语义记录，避免把交还原厂误写成 RGB 黑色。
4. P4 的 FULL/SAFE/USB 全注入矩阵和 factory-owner 紫色实物注入尚未完成；已有单项实机包与自动 fixture 不能替代该矩阵。
