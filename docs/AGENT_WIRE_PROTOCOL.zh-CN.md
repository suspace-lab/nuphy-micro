# Agent Wire v2 与 legacy 兼容协议

> 2026-09-06：V2/compact/legacy 运行路径已退役。本文六键握手、回退与接管描述只保留为历史证据，
> 当前 App/固件只运行 V3；能力缺失时零接管。普通键隔离、Caps Lock、原子提交与 fail-open 约束仍适用。
> 当前协议见 [BLE V3](BLE_TEN_KEY_IMPLEMENTATION.zh-CN.md) 与 [USB V3](LIGHTING_PROTOCOL_V3.zh-CN.md)。


实机开发中遇到的回归、诊断证据和验证清单见
[`AIR60_V2_AGENT_LIGHT_ENGINEERING_NOTES.zh-CN.md`](archive/AIR60_V2_AGENT_LIGHT_ENGINEERING_NOTES.zh-CN.md)。
修改本协议时必须遵守
[`DEVELOPMENT_STANDARD.zh-CN.md`](DEVELOPMENT_STANDARD.zh-CN.md) 中的协议演进、验证和 review 规范。

本协议只使用 BLE HID Keyboard Output Report ID 1，不修改 nRF 固件、HID descriptor、Feature Report 或 Output Report ID 2。STM32 同时保存完整 `rf_led_raw`，标准锁灯逻辑只读取 `raw & 0x07`，Agent decoder 永远不占用 Caps Lock bit 1。

本文的 metadata/delta/event 与 2-bit 编码属于 legacy，持久六态属于 v2。十键 v3 见
[基础协议](BLE_TEN_KEY_IMPLEMENTATION.zh-CN.md) 与 [responsive 修订](BLE_RESPONSIVE_V3.zh-CN.md)，
不得跨版本套用帧格式、诊断 mirror 或延迟预算。

## 逻辑码

协议先编码为 7-bit logical code，再映射到 wire byte：

| logical | 含义 |
| --- | --- |
| `0...39` | `DELTA(key = logical / 4, state = logical % 4)` |
| `40...79` | `EVENT(key = (logical - 40) / 4, type = logical % 4)` |
| `80`、`83`、`84` | heartbeat 及 legacy FULL collision spacer |
| `81` | release |
| `82` | request resync |
| `85, A, 86, B` | metadata：接管键数、功能开关、selected key |
| `96...111` | snapshot start；低 4 bit 是 CRC4 |

基础状态为 off/idle、working、waiting、attention。接管范围内的 off/idle
继续渲染原有的低亮基础色 `RGB(48, 48, 48)`，不会熄黑；selected 键在基础色
上也会播放 3000ms 呼吸；新 selected 键从满亮开始自己的呼吸周期，不会因全局
相位发生亮度跳变；旧键从切换瞬间的呼吸亮度在 400ms 内平滑恢复到满亮。事件为
complete、error、cancelled、notification；
其中 Complete/Error 是持久终态，直到显式 delta、snapshot、release 或 Agent
state lease 到期才清除；cancelled/notification 仍是短时事件。

Metadata 是低频、原子提交的四 logical code 控制包。`A` 的低 4 bit 是
`activeKeyCount - 1`（协议范围 1–10），bit 4 是数字键状态灯开关；`B` 的低
4 bit 是 selected key（`15` 表示无选择），bit 4/5 分别是右侧状态栏与任务
切换开关。当前 App 为 Air60 V2 提供 1–6 的可调接管范围，协议与固件保留
1–10 的能力上限。动画完全由固件按这些语义状态和 metadata 在本地播放。

FULL 模式把 logical bit 0 放到 raw bit 0，把 logical bit 1...6 放到 raw bit 2...7，再合并真实 Caps bit。一次普通 delta/event 只有一次 HID write。若逻辑值恰好等于上一次写入值，host 先插入 heartbeat spacer，避免 nRF 状态寄存器没有变化而让 STM32 看不到重复事件。

SAFE 模式只使用 raw bit 0、2、3、4（连同真实 Caps 合计 descriptor 的低 5 bit）。因为 4 个自定义位不可能一次表示 40 种 delta，logical code 会封装成两个 sync symbol 和三个 3-bit payload symbol；全局 phase 每次 write 翻转，确保轮询能观察到每个 symbol。

## Slow-poll-safe LONG WAKE

恢复路径使用 out-of-band raw `0xAD`，Caps Lock 开启时为 `0xAF`；固件比较时
屏蔽真实 Caps bit 1。SAFE 编码永远不会产生带高位的这个值。FULL snapshot 的
第三个 fragment 在一种数据组合下可能短暂出现相同 raw，因此 FULL decoder 以
持续时间区分：普通 fragment 约 30ms，LONG WAKE 持续 450ms，并在 200ms 后
确认。固件第一次观察到 WAKE 候选时就立即进入快速轮询；确认 long hold 后清空
半截 metadata/snapshot/parser，但不修改或续租当前 Agent state。

Host 在 warm confidence 超过 1.5 秒后，不再把成功的 `IOHIDDeviceSetReport`
视作接收端仍然 warm。下一次 delta/event/heartbeat 前执行：

```text
WAKE 450ms（保持同一个 raw byte）
→ guard 50ms
→ 普通协议 symbols
```

每次周期 authoritative snapshot 都强制走 LONG WAKE，再进行 CRC snapshot 原子
提交。因此 recovery path 在固件已经退回 200ms polling 时仍能重新 bootstrap。

## BLE 十键 v3 候选与六态 V2 兼容路径

十键 v3 已接入能力协商、状态提交、续租和低延迟组合报告事件，尚未实机验证。
新增 logical/receipt/HELLO bit 2 与时序见 [BLE 十键运行链路](BLE_TEN_KEY_IMPLEMENTATION.zh-CN.md)。
以下 v2 描述适用于未声明 v3 的兼容固件；v3 会话不使用六键投影或 schema 1 渲染诊断。

Codex Micro 的公开语义有六种状态：unassigned、idle、thinking、complete、
requiresInput、error。旧 Agent Wire 的四态基础码无法区分 unassigned 和 idle，
也把 Complete/Error 表示成事件；这不适合作为 BLE 正常状态的唯一来源。

因此未协商 v3 的 NuphyBar BLE 同步使用 Agent Wire v2：普通单槽变化是
低延迟 delta，槽位重排、selected、启动/重连和终态校正是 CRC 保护的原子六态 snapshot。
它在同一 Keyboard LED 通道上保持 Complete/Error、区分 idle/unassigned，并让任务移动
时绿灯随槽位移动。当前 App 不对未宣告 v2 的旧固件回退 compact/legacy 生产协议。
diagnostics-off 固件仍支持 v2，只是不提供诊断采集；v2 configuration 只在配置变化时
发送，无数据 heartbeat 只续租，不会改变当前六态。

诊断采集建立 Agent Wire barrier 后会暂时暂停 v2 配置、快照和 heartbeat，避免两种
解码器同时读取同一个 LED 寄存器；END/release 后再发送 v2 HELLO 和当前 snapshot。
旧式 Agent Wire terminal event 也保持持久，直到显式
delta/snapshot、release 或状态租约到期。

## Agent Wire v2：低延迟持久六态路径

增强固件的 `HELLO` 在原有 8-byte payload 后可选增加第 9 byte：bit 0 表示
支持 Agent Wire v2，bit 1 表示支持诊断采集。生产 diagnostics-off 固件仍发送
v2 control HELLO（仅 bit 0），因此可以使用低延迟 v2，但不会接收诊断 request；
diagnostics-on 固件同时设置 bit 1 并提供完整监控链路。当前 App 的生产路径默认 V2；
HELLO 的 bit 0 用于确认固件身份和诊断证据，而不是选择旧协议 fallback。因而当前 App
必须与 enhanced V2 固件配套使用。

v2 占用旧协议明确未定义的 logical `112...127`，其中 `126` 是版本 marker，类型为：

| logical | v2 frame |
| --- | --- |
| `126,113` | HELLO |
| `126,114` + 3 个 7-bit payload + commit | SNAPSHOT |
| `126,115` + 1 个 7-bit payload + commit | DELTA |
| `126,116` + 2 个 7-bit payload + commit | CONFIGURATION |
| `126,117` | RELEASE |
| `126,118` | HEARTBEAT |

SNAPSHOT 将六个槽位各编码为 3 bit，并把 selected（无选择为 `7`）编码为 3 bit；
它在 CRC4 commit 校验成功后一次性替换全部槽位，所以 Complete/Error 是持久 state，
任务重排时旧槽清除、新槽点亮和 selected 变化不会出现半帧状态。普通恰好一个槽位的
变化使用 DELTA；unassigned 也是明确的 state，不会被误当成 idle。CONFIGURATION 的
三个 feature wire bit 依次表示 slot lights、status bar、task switching，另有 4 bit
亮度。BLE V2 使用 user-selected level，不能把 Codex Micro 瞬时 auto-dim 0% 当成
release 或掉状态；USB 在有可见任务时同样保留用户亮度，没有可见任务时才允许真实 0。
FULL 模式若两个相邻 payload logical 相同，host 插入保留的 `127` spacer；它
不计入 payload，固件只在 v2 frame 内忽略它。

### 时延与取舍

以下是 host 保持每个 logical 的理论发送窗口，不含首次设备打开和操作系统调度：

| 路径 | 普通单槽变化 | 原子 snapshot | 说明 |
| --- | ---: | ---: | --- |
| v2 FULL（warm） | 4 × 30ms ≈ 120ms | 6 × 30ms ≈ 180ms | raw probe 确认 7-bit 稳定后启用 |
| v2 SAFE（warm） | 4 × 5 × 60ms ≈ 1.2s | 6 × 5 × 60ms ≈ 1.8s | 默认更抗抖；重排/恢复才发 snapshot |

v2 recovery snapshot 会额外执行 450ms LONG WAKE + 50ms guard；普通 delta 不会每次
强制唤醒，只有 warm confidence 过期才 reacquire。heartbeat 只续租，不改变槽位；20 秒
没有任何有效 v2 state/heartbeat 才 fail-open。这样 SAFE 的最坏普通更新仍比每次完整
FULL 接近单次 HID level 的低延迟，同时保留持久 Complete 和原子重排语义。
诊断 proof 期间仍建立 legacy Agent Wire barrier；END/release 后重新发送 v2 HELLO 和
当前 snapshot，避免两个 decoder 同时占用同一 LED register。

容易回归的 host/firmware 联合约束见
[`ENHANCED_V2_REGRESSION_GUARDS.zh-CN.md`](ENHANCED_V2_REGRESSION_GUARDS.zh-CN.md)。

## 原子 snapshot

Agent Wire 的旧快照仍是 10 个 key × 2 bit，正好是 20 bit。Snapshot start 携带 CRC4，随后是四个 fragment：

```text
bit 6..5  fragment index 0...3
bit 4..0  five state bits
```

固件只写 `pending_snapshot`。四个 fragment 按序到齐且 CRC 正确后才一次性替换 active state；乱序、半包、CRC 错误或分片超时都保留原 active state。FULL 分片超时为 250ms；SAFE 每个 logical 需要五个 60ms symbol，且实机 `IOHIDDeviceSetReport` 还有调度开销，因此分片超时为 1000ms。协议不在日常 delta 中强塞 sequence；v2 仅在启动、重连、实际传输失败或 commit proof 超时后发送完整 snapshot 做恢复校正，健康 heartbeat 不周期性重发 configuration，且 recovery snapshot 才执行 LONG WAKE。

## 轮询与 TTL

- 普通轮询：200ms
- WAKE 或有效协议数据后：25ms
- wire fast polling TTL：6 秒；到期只退回 200ms，不释放灯效
- heartbeat：3 秒
- Host warm confidence：5 秒
- LONG WAKE：450ms；guard：50ms；固件 qualification：200ms
- Agent state TTL：20 秒；只有有效 delta/event/heartbeat/snapshot 才续租
- legacy FULL active snapshot：5 writes，write 间隔 30ms，理论发送窗口约 120ms；v2
  snapshot 为 6 logical writes，理论约 180ms（重复 payload 可能多一个 spacer）
- SAFE symbol：保持 60ms，覆盖两个以上 25ms 固件 poll，避免 BLE/nRF 调度抖动漏采

wire fast TTL 与 Agent state TTL 完全独立：短暂失步只降低 polling，保持最后一次
确认的灯效；连续 20 秒没有任何有效 Agent 状态包才 release 并恢复普通 RGB。

## Raw capability probe

先刷入 enhanced 固件并打开 QMK Console，然后执行：

```sh
swift run agent-wire-probe
```

工具依次发送：

```text
00 01 02 04 08 10 20 40 80 FF
```

固件输出带 STM32 时间戳的：

```text
agentdiag v=1 boot=12 capture=0 stage=rx raw=0x20 tick=12345
```

只有确认 `08...80` 均原样出现后才启用 FULL：

```sh
defaults write com.maige.NuphyBar agentWireCapability full8Bit
```

未获得实机 probe 结果时默认 SAFE。也可在调试启动时使用 `NUPHYBAR_AGENT_WIRE_MODE=full8Bit`，重启 App 后生效。

P50/P95 必须以 host 状态变化时间和键盘 console decoder/光学观测时间配对计算；没有连接并刷入该固件的键盘时，不用理论时序冒充实测。功耗影响同样需分别测量 200ms idle、25ms active 五秒以及持续更新三种场景。

## Framed diagnostics

每次 BLE session 建立后，固件通过 usage `0x9D...0xA4` 发送带 CRC8 的 control
`HELLO`；它在 production/off 与 diagnostics/on 都存在，周期电量 ACK 不触发，且不能
限制为每次 MCU boot 仅一次，因为 host 可独立重启。HELLO bit 0 是 v2 能力，bit 1
是诊断采集能力。配置与 authoritative snapshot commit 后，两个构建都会发送同一 framed
格式的最小 receipt；production receipt 只含 sequence/kind/digest，不暴露 reject
计数、状态或任务内容。App 只有在 bit 1 存在且完整校验 schema、firmware build、boot
ID 与 capability 后才会启用诊断请求；off 固件不会编译 diagnostic request handler，
因此不会处理试探性 logical `87`。

Host 请求固定为 `87,args,nonce`，其中 `args` 高三位为 begin/capture/state/
counters/end，低四位为槽位或分页。半包按 FULL 250ms、SAFE 1000ms 清除，诊断请求只续 wire
窗口，不续 Agent state TTL。begin 最长持续 60 秒；未 begin 时 capture 与 State/
Render Proof 会被拒绝。60 秒自动退出后只允许只读 COUNTERS 完成 after-snapshot，其他
非 BEGIN/END 请求继续拒绝。

kind `5`（retain expired event）与 kind `6`（renderer wrong color）仅用于闭合的工程注错，
要求活动诊断会话与合法槽位，不接受任意 payload；END 和 60 秒会话超时必须清除它们。
BLE host 发送每个诊断 logical 时保持 60ms，覆盖至少两个 25ms firmware polls。

FULL logical `87` 映射后的 raw byte 与 LONG WAKE 相同。若请求需要先 reacquire，host
必须在 LONG WAKE 后插入 logical `83` 或 `84` heartbeat spacer 形成电平跳变，再发送
`87,args,nonce`。macOS shared keyboard endpoint 的 9-byte release report 含 leading
report ID `1`；framed decoder 判断空 release 时必须忽略这个 framing byte。

回传帧同步头为 `7,0,7,0`，每个 byte 拆成三个 3-bit symbol；每个 usage 后都有
release report。State Proof 使用 14-byte canonical state 与 CRC16-CCITT digest；当
HELLO 宣布 v2 时，追加 4-byte 扩展（v2 state digest、authoritative/synced、selected、
active/brightness），证明实际 v2 committed state，而不是已清空的 legacy state。
槽位 capture 在同一 firmware tick 冻结 State 与 Render Proof，再依次发送。五个
Counters page 使用同一个 nonce 和同一份冻结快照，最后一页记录 v2 hello、config/
snapshot/delta commit、expiration/release 与 last-update tick，防止分页发送期间的
状态变化污染 before/after 差分。已开始的 framed response 保持原子边界；可选 legacy aggregate
不得取消它。普通按键扫描和 Agent Wire RX 继续独立运行；snapshot ACK/HELLO 在当前
framed response 完成后排队，不能用半帧抢占。Agent Key 可以抢占低优先级诊断，并恢复未完成的控制帧意图；显式 diagnostic END 是无损 session
barrier，可立即丢弃被取代的旧诊断帧且不增加 `droppedDiagnosticFrames`。抢占完成后
固件必须回送 `HELLO` 并原样回显 END nonce；host 只有收到同 nonce HELLO 才能认为
barrier 已成立，超时可以有界重发 END。其他真实拥塞或无法排队的诊断帧才计入该 counter。

完整字段、隐私边界、支持包格式和归因规则见
[`OBSERVABILITY_AND_DIAGNOSTICS.zh-CN.md`](OBSERVABILITY_AND_DIAGNOSTICS.zh-CN.md)。

工程机可在 App 之外执行一次 HELLO-gated 抓取（输出目录必须不存在）：

```sh
swift run agent-wire-probe \
  --diagnostic-export /tmp/NuphyBar-Diagnostic-Probe \
  --slot 4
```

P4 实机故障矩阵使用受限注入入口；它只会构造保留的 Agent Wire 消息，不接受任意
HID byte，也不会生成普通按键报告：

```bash
swift run agent-wire-probe --inject-agent-wire-fault snapshot-crc \
  --agent-wire-mode full
swift run agent-wire-probe --inject-agent-wire-fault snapshot-order \
  --agent-wire-mode full
swift run agent-wire-probe --inject-agent-wire-fault safe-phase \
  --agent-wire-mode safe
swift run agent-wire-probe --inject-agent-wire-fault metadata-missing \
  --agent-wire-mode full
```

fault injection 强制显式给出与当前 firmware HELLO 一致的 mode，缺失或非法 mode 时
必须在连接 HID 前失败。命令应在 App 已开始的同一 60 秒诊断会话中执行，由 encode/send trace、前后
counters 和 State Proof 共同确定首个断点。不得只看到下游灯效异常就跳过上游证据。

默认 expected state 是 SAFE/FULL 配置对应的六槽全 off 状态。也可通过
`--expected-state` 传入严格的 14-byte canonical hex。工具会先发送该 expected
metadata/snapshot，依次等待 HELLO、State Proof、Render Proof 和同 nonce counter
pages，最后写出 machine-readable JSON/JSONL；它不会向不支持 HELLO 的旧固件发送
logical 87。

USB Raw HID 使用对应入口：

```sh
swift run agent-wire-probe \
  --usb-diagnostic-export /tmp/NuphyBar-USB-Diagnostic-Probe \
  --slot 4
```

两种入口都拒绝覆盖已有目录。USB expected state 的 capability 固定为 `auto`，不得
沿用 Bluetooth 的 SAFE/FULL 配置，否则 canonical digest 会产生假不一致。

若 BLE 抓取超时，可在不拔线的情况下把键盘切回 USB，然后读取上一段 BLE 会话摘要：

```sh
swift run agent-wire-probe --usb-counter-inspect
```

USB capability byte 16 的位图为：bit 0 `raw seen`、bit 1 `wake qualified`、bit 2
`packet accepted`、bit 3 `snapshot committed`、bit 4 `rejected`、bit 5 `SAFE`、bit 6
`FULL`。它随 keyboard EEPROM boot record 跨模式切换保留，只在位图增加时写入；不保存
raw byte、普通按键、任务或用户内容。它仅用于判断故障落在 nRF 转发、WAKE qualification、
decoder/commit 还是 host 回传方向，不能替代同 nonce proof 与 counters 的最终验收。
