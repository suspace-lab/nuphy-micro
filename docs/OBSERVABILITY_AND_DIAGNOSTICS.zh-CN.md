# NuphyBar 可观测性与故障定位方案

本文定义 NuphyBar 从 Agent 状态源到键盘最终灯效的端到端诊断体系。目标是让“无任务槽位闪烁紫灯”这类问题不再依赖猜测，而能通过一次诊断抓取准确回答：

1. App 收到了什么；
2. App 映射、计划并发送了什么；
3. 固件实际接收并提交了什么；
4. 固件为什么为该槽选择当前效果与 RGB；
5. 问题属于状态源、App 策略、传输、decoder、renderer、原厂 RGB 还是最终输出链路。

本方案是 [`DEVELOPMENT_STANDARD.zh-CN.md`](DEVELOPMENT_STANDARD.zh-CN.md) 的专项规范。实现时不得记录任务标题、提示词、回复正文或普通按键。

## 1. 当前诊断为什么不够

现有证据彼此不关联：

- Codex Micro 日志能看到 snapshot，但不能证明 App 最终映射成了什么 wire state；
- `IOHIDDeviceSetReport` 成功只能证明 macOS 接受了写请求，不能证明 nRF 转发或 STM32 解码成功；
- firmware ACK + battery proof 能证明兼容固件有响应，不能证明某个槽的状态正确；
- 当前 `0x9D...0xA4` diagnostic usage 只有八种聚合分类，不能表达逐槽状态、event overlay、selected、parser 结果或最终 RGB；
- QMK Console 的 raw byte 日志能证明输入，但不能与 App 的某次发送一一对应；
- 肉眼看到颜色时，无法判断它来自 Agent renderer、selected 呼吸、瞬时 event，还是已经交还给原厂 RGB。

因此后续不能再以“多打一条日志”为目标，而要形成可关联、可比较、可自动归因的证据链。

## 2. 诊断成功标准

一次诊断会话必须生成下表，并且每一列都有机器可读证据：

| 层级 | 必须回答的问题 | 关键证据 |
| --- | --- | --- |
| S0 Source | 原始槽位状态是什么 | source generation、六槽状态、selected |
| S1 Normalize | App 规范化后是什么 | visible slots、active count、features |
| S2 Plan | App 决定发什么 | metadata/delta/event/snapshot/release、原因 |
| S3 TX | 实际编码和发送了什么 | capability、logical codes、raw bytes、发送结果 |
| F0 RX | 固件观察到了什么 | raw change、decoder capability、parser result |
| F1 Commit | 固件原子提交了什么 | commit sequence、状态摘要、metadata、events |
| F2 Render | 该槽为何显示此灯 | owner、layer、effect、semantic state、RGB |
| O0 Output | 用户实际看到了什么 | 用户标注的槽位、颜色、时间或短视频 |

自动归因的最低目标是定位到上述某一层，而不是只给出“可能是蓝牙问题”。

```mermaid
flowchart LR
    S0["S0 Source"] --> S1["S1 Normalize"] --> S2["S2 Plan"] --> S3["S3 TX"]
    S3 --> F0["F0 Firmware RX"] --> F1["F1 Commit"] --> F2["F2 Render"] --> O0["O0 Visible output"]
    S1 -. expected digest .-> C["Automatic comparison"]
    F1 -. actual digest .-> C
    F2 -. render proof .-> C
```

## 3. 统一关联标识

### 3.1 三类 ID

所有诊断记录必须包含：

- `appSessionId`：App 每次启动随机生成的 64-bit ID；
- `txSequence`：该 App session 内单调递增的 32-bit 发送计划序号；
- `captureId`：用户开始一次诊断时生成的 32-bit 随机 ID。

诊断 request/response 另记录 `wireNonce`（0...127）。它不是全局 ID，只用于证明
某个 HELLO/Proof/Counters 确实响应了对应的 END/BEGIN/CAPTURE 请求；支持包不得只保存
完整 frame 而丢掉该关联值。

固件维护：

- `firmwareBuildId`：由进入固件的源码与 patch 内容确定的稳定 32-bit 指纹；不同
  binary 不得仅因同一天构建而复用同一个 ID；
- `firmwareBootId`：每次启动生成或递增的 16-bit ID；
- `commitSequence`：每次 metadata、snapshot、delta、event 或 release 成功提交后递增；
- `renderSequence`：每次目标槽的 render decision 改变时递增。

主机与固件时钟不要求同步。跨设备对齐依靠 `captureId + stateDigest + commitSequence`，时间戳只用于判断先后和延迟。

### 3.2 统一时间

- App 同时记录 wall clock 和 `systemUptime`；排序与耗时只使用单调时钟。
- 固件使用 `timer_read32()`，导出时保留原始 32-bit tick。
- deadline 和 tick 差值按无符号回绕规则解释。
- 报告不得用主机时间推断固件是否收到包。

## 4. 可比较的状态证明

### 4.1 Canonical Agent State

App 和固件共同定义同一份诊断状态模型：

```text
states[10]        // off / working / waiting / attention，2 bit × 10
activeKeyCount    // 0...10；0 表示 metadata 未提交或已 release
features          // slot lights / status bar / task switching
selectedKey       // 0...9 或 none
eventActiveMask   // 10 bit
eventTypes[10]    // complete / error / cancelled / notification
synced
wireCapability    // auto / full8Bit / safe5Bit
```

App 计算“期望状态”，固件从已提交 state 计算“实际状态”。两端使用完全相同的序列化顺序，并计算 `CRC16-CCITT` 作为 `stateDigest`。主协议里的 snapshot CRC4 仍只负责 20-bit snapshot 原子性；诊断 CRC16 用于端到端对账，不能混用。

Canonical bytes v1 固定为 14 bytes：

```text
byte 0       schema = 1
byte 1...3   states[10]，每槽 2 bit，little-endian 打包；最高 4 bit 为 0
byte 4       activeKeyCount
byte 5       features，未定义 bit 必须为 0
byte 6       selectedKey，none = 0xFF
byte 7...8   eventActiveMask，little-endian；最高 6 bit 为 0
byte 9...11  eventTypes[10]，每槽 2 bit，little-endian 打包；最高 4 bit 为 0
byte 12      synced，0 或 1
byte 13      wireCapability，0=auto、1=full8Bit、2=safe5Bit
```

CRC 参数固定为 polynomial `0x1021`、initial value `0xFFFF`、不反射、无 final XOR；摘要展示为四位大写十六进制。`commitSequence`、tick、counter 和 event deadline 不进入 digest，避免同一语义因时间不同得到不同摘要。State Proof 另带每个 active event 的 `remainingMs`，App 以允许的链路延迟窗口判断 event 过期差异。

如果两端 digest 相同，说明 source 之后到 firmware commit 之间的最终语义一致；如果不同，再比较字段级证明确定差异。

### 4.2 Render Proof

固件必须能对指定槽返回一次原子 render proof：

```text
slot
owner             // factory / agent
layer             // none / base / event / selected-overlay
semanticState     // off / working / waiting / attention
eventActive
eventType
selected
effect             // steady / breathe / double-pulse / wave / factory / release-fade
rgbBeforeScale
brightnessScale
rgbAfterScale
renderSequence
lastPWMFlushTick
```

这里的 `owner` 是定位紫灯问题的关键：

- `factory`：Agent 已经交还该键，紫灯来自 VIA/原厂效果；
- `agent + event + cancelled`：固件正在播放 cancelled 紫色事件；
- `agent + base + off`：应是低亮灰；若实际看到紫色，问题位于 renderer 之后的 framebuffer/PWM/其他 writer；
- `agent + selected-overlay`：selected 只改变亮度，不应改变色相；若色相变紫，renderer 或颜色混合实现错误。

如果硬件驱动无法回读 PWM buffer，固件至少要保留最近一次写给该 LED 的 `rgbAfterScale` 和 `lastPWMFlushTick`。调试构建应进一步提供 framebuffer mirror，证明 NuphyBar 写入后是否又被其他 renderer 覆盖。

## 5. 三种诊断模式

### 5.1 常驻低成本模式

正式版本默认启用，不增加持续无线流量。

App 保存内存 ring buffer，建议最多 2,048 条或最近 10 分钟，记录：

- 连接、重建、capability 和 ACK proof；
- source snapshot 的 generation 与隐私安全状态摘要；
- normalize 结果；
- 每个 transmission plan 的 `txSequence`、原因、logical codes 和 raw byte 数量；
- HID 调用结果和耗时；
- 固件返回的 commit receipt、state proof 或 parser error；
- UI 显示的 keyboard status。

固件常驻保存 counters 和最后值：

```text
observedRawChanges
acceptedPackets
rejectedPacketsByReason[]
committedMetadata
committedSnapshots
committedDeltas
committedEvents
releaseCount
wireSlowTransitions
wakeCount
stateExpirations
lastLogical
lastRejectReason
lastCommitTick
```

`rejectedPackets` 必须按原因拆分，至少区分：unknown logical、metadata range、metadata order、snapshot order、snapshot CRC、snapshot timeout、safe phase/sync、duplicate 和 expired state。单一总数不能指导修复。

### 5.2 60 秒诊断会话

App 设置页增加“开始诊断”操作，默认持续 60 秒：

1. 生成 `captureId`，完成承载 preflight；此时不得开始保存 raw bytes；
2. 记录 S0/S1/S2 当前全量状态；
3. 发送一次 preflight `DIAG_BEGIN`，取得 State Proof 与完整的四页 before-counters；这些结构化事件属于本次 `captureId`，但不得保存 raw bytes；
4. before-counters 完整后再次发送同 capture nonce 的 `DIAG_BEGIN`，同时重新武装固件 60 秒超时；发送成功后才激活 raw capture 并锚定 App 的 60 秒窗口；
5. 固件进入诊断模式，但不改变灯效、不续租 Agent state；
6. 诊断期间每次状态提交返回 compact commit receipt；
7. 用户点击出现异常的槽位，App 发送 `DIAG_CAPTURE(slot, nonce)`；
8. 固件在同一个 tick 捕获 F0/F1/F2，返回 State Proof、Render Proof 和 Counters；
9. App 自动比较 expected/actual，生成归因结论；
10. 60 秒后固件自动退出诊断模式并清除 engineering fault；此后只接受只读 COUNTERS，
   让 App 获取冻结的 after-counters，仍拒绝 State/Render/fault 请求。App 保留结果供导出。导出的 timeline 包含 BEGIN
   前 30 秒和 capture 后 60 秒，但必须在下一 capture 开始处截断，并排除其他
   `captureId` 的事件；任一 BEGIN 失败时取消 raw capture，但保留去敏前导事件。

App 必须按 single-flight 编排诊断：preflight、活动 capture 或 after-counters 任一阶段
尚未结束时，“开始诊断”保持禁用，模型入口也必须拒绝重复调用，不能只依赖按钮状态。

Native Shim 每次接受 Desktop 状态后，另存一份去敏回放点到
`~/Library/Application Support/AgentLight/codex-micro-replay.json`。它只包含 6 个规范化槽位状态、
选中槽、generation、schema 与采集时间，不包含任务标题、提示词、路径或 Desktop 内部标识。
Agent 页的“回放录制消息”会保持顺序、压缩并限制消息间隔，在不重启 Desktop 的情况下重新驱动
App → wire → firmware → render 诊断链路。回放证据必须标记为 mock，不能替代首次真实 Native
Shim 兼容性验收。

诊断模式必须有超时，App 崩溃后不能让固件永久增加 input report 流量。
commit receipt 采用 latest-wins 合并：同一时刻只保留最新 commit，完整 State/Render Proof 优先于 receipt，但普通键盘输入、release 和 Agent state traffic 永远优先于全部诊断流量。

### 5.3 工程深度模式

仅开发固件启用 QMK Console 和 raw trace，用于 parser 或最终 framebuffer 问题。日志统一使用：

```text
agentdiag v=1 boot=12 capture=37 stage=rx raw=0xAD tick=12345
agentdiag v=1 boot=12 capture=37 stage=commit seq=81 digest=0x4A31 kind=snapshot
agentdiag v=1 boot=12 capture=37 stage=render slot=4 owner=agent layer=base rgb=48,48,48
```

所有行必须包含 schema version、boot ID、capture ID 和 stage。禁止输出无法关联的自由文本作为唯一证据。

## 6. Bluetooth 诊断回传协议

### 6.1 物理符号

复用 descriptor 内已有的 diagnostic usage `0x9D...0xA4`：

```text
symbol 0...7  <=>  usage 0x9D + symbol
```

每个 usage 后发送空报告形成 release gap，因此相同 symbol 连续出现也能被主机可靠观察。普通 ANSI 键不得产生这些 usage。

### 6.2 帧格式

诊断帧使用固定同步头：

```text
7, 0, 7, 0
```

其后的每个 byte 编成三个 3-bit symbol：

```text
s0 = (byte >> 6) & 0x03
s1 = (byte >> 3) & 0x07
s2 = byte & 0x07
```

字节帧：

```text
version:u8
frameType:u8
payloadLength:u8
nonce:u8
payload[payloadLength]
crc8:u8             // version...payload
```

要求：

- 最大 payload 32 bytes；超长状态拆成多个带 chunk index 的帧；
- decoder 对长度、CRC、超时、未知版本和中途普通报告 fail closed；
- macOS shared keyboard endpoint 的 9-byte report 以 byte 0 携带 report ID；判断
  release 或普通键中断时必须先排除该 framing byte，不能把 `[1,0,...]` release
  误判为按键；
- frame 只承载诊断数据，不得模拟普通键盘字符；
- 诊断回传队列必须有上限，状态更新优先于诊断；队列满时丢弃旧诊断并增加 counter；
- 正式模式不主动发送完整帧，只保留现有低成本 ACK；完整证明只在诊断会话中返回。
- 同时最多发送一帧；已经开始发送的 framed response 必须保持原子边界，可选 legacy
  aggregate 不得为抢占它而制造“旧帧尾 + 新帧头”；完整 proof 每秒最多一组，commit
  receipt 可以合并但不能无限排队；
- `DIAG_END` 是唯一允许抢占当前诊断帧的无损 session barrier；固件完成抢占后必须以
  `HELLO` 回显 END nonce。App 必须等到同 nonce HELLO 后才发送新会话 snapshot/BEGIN，
  丢失时只做有界重试，不能靠固定 sleep 假定 barrier 成功；
- App decoder 必须接受诊断帧与电量、ACK、Agent Key report 交错，不能把其他 usage 当成帧 payload。

建议 frame types：

| type | 内容 |
| --- | --- |
| `HELLO` | schema、firmware build ID、boot ID、capability |
| `COMMIT_RECEIPT` | nonce、commit sequence、kind、state digest、last parser result |
| `STATE_PROOF` | canonical state 的字段级快照 |
| `RENDER_PROOF` | 指定槽的 owner/layer/effect/RGB |
| `COUNTERS` | 分类 counters 与最后失败原因 |
| `TRACE_CHUNK` | 工程模式的小型 ring-buffer 片段 |

### 6.3 Host 到固件的请求

在未占用的 logical control 范围中定义诊断控制序列，建议从 `87` 开始：

```text
87, args, nonce      DIAG_REQUEST
args high 3 bit      request kind
args low 4 bit       slot 或选项
nonce                0...127
```

parser 看到 `87` 后只把紧随的两个 logical code 当参数，完整收到后才执行。半包超时必须清除 pending request，不改变 Agent state。所有诊断请求只续 wire fast polling，不续 Agent state TTL。

生产请求 kind 为 0...4；engineering-only kind 5 在指定槽保留一个已过期 event，kind 6
在最终 renderer mirror 与实际输出中注入错误紫色。二者都要求已开始的诊断会话，只接受
0...9 槽位，并在 END 或 60 秒超时后清除。host 对每个 BLE 诊断 logical 保持 60ms，确保
跨过至少两个 25ms firmware poll；30ms 在实机上会偶发漏掉最后一个 nonce symbol。

FULL 映射下 logical `87` 的 raw byte 与屏蔽 Caps bit 后的 LONG WAKE 相同。若请求前刚
执行 LONG WAKE，host 必须先发送一个无害 heartbeat spacer 形成 raw 电平跳变，再发送
`87,args,nonce`；否则 nRF 状态寄存器保持不变，固件会把 `87` 继续视为 WAKE。

`requestResync=82` 保持原语义，禁止偷用为诊断请求，避免工具行为改变生产恢复路径。

### 6.4 兼容性门槛

- 新固件在每次 Agent snapshot 的 active ACK + battery proof 后主动发送合法 `HELLO`
  诊断帧；这一步只声明能力，不改变状态。HELLO 不能限制为 MCU 每次 boot 仅一次，
  因为 App 可在键盘不重启时退出并重新连接；周期电量 ACK 不重复触发 HELLO。
- App 只有在完整校验 `HELLO`、确认 `schema >= 1` 后，才允许发送 logical `87` 诊断请求。
- 旧固件不会发送 `HELLO`，App 必须把诊断功能显示为“不支持”，绝不能向旧 parser 试探性发送 `87,args,nonce`；否则旧固件可能把参数误解为 delta/event。
- 旧版单个 `0x9D...0xA4` aggregate diagnostic usage 继续支持。App 只有在已收到合法同步头、长度和 CRC 后才进入 framed decoder，帧结束或超时后恢复 legacy single-code 解码。
- 诊断 schema 独立于 Agent Wire 主协议版本；新增诊断字段通过新 frame type 或 schema 升级演进，不得改变旧 frame 的字段含义。

### 6.5 USB Raw HID 诊断承载

USB 必须返回与 Bluetooth 相同的 canonical State Proof、Render Proof 和四页
Counters，但不需要把二进制再转成 usage symbols。VIA 32-byte report 使用自定义
value `0x50`：request 的 byte 3/4/5 分别为 kind、option、nonce，byte 31 为
CRC8；response 的 byte 3...30 直接承载 28-byte State Proof 或 counter page，
Render Proof 使用 byte 3...25。host 根据当前未完成请求恢复统一诊断 frame，capture
的 State Proof 返回后自动以相同 slot/nonce 请求已冻结的 Render Proof。

能力探测 `0x4F` 的 byte 8...15 携带 schema、firmware build ID、boot ID 和
marker `0x44`。没有合法 marker/metadata 的旧 USB 固件只能继续使用 Lighting v2，
App 不得向其发送 `0x50`。USB 和 Bluetooth 最终进入同一套 App decoder、对账、
归因与支持包模型，不能维护两套含义不同的 proof。

## 7. App 诊断记录模型

App 内部统一使用结构化事件，而不是到处拼接日志字符串：

```json
{
  "schema": 4,
  "appSessionId": "8f2c...",
  "captureId": 38124,
  "txSequence": 912,
  "wireNonce": 19,
  "monotonicMs": 4820182,
  "stage": "plan",
  "kind": "recoverySnapshot",
  "reason": "terminalClear",
  "sourceGeneration": 144,
  "expectedDigest": "4A31",
  "states": ["off", "working", "off", "off", "off", "off", "off", "off", "off", "off"],
  "activeKeyCount": 6,
  "selectedKey": null
}
```

schema 4 在不改变既有字段含义的前提下，为 O0 增加闭合字段
`observedFactoryEffect`。它把“实物保持原厂灯效”与 `rgb=[0,0,0]` 区分开：后者只表示
Agent renderer 没有写颜色，不能伪装成对动态原厂 RGB 的颜色测量。超过 raw 60 秒窗口才
完成的人眼观察仍携带原 `captureId`，但不得因此重新开放 raw-byte 采集。

要求：

- enum 输出稳定 machine name，不使用本地化字符串；
- raw bytes 只在诊断会话记录，常驻模式只记 logical code 和 byte count；
- 所有错误使用稳定 error code，并另带面向用户的说明；
- 状态数组可记录，但任务 ID、标题、内容必须省略或不可逆散列；
- OSLog 继续用于现场查询，ring buffer 是生成支持包的权威来源。

## 8. 一键诊断界面

设置页增加“诊断”区域：

- 当前 App build/commit、firmware build ID、boot ID、SAFE/FULL；
- 最近 source generation、tx sequence、firmware commit sequence；
- expected digest 与 firmware digest 是否一致；
- `开始 60 秒诊断`、`立即抓取`、`导出诊断包`；
- 十个槽的对账表。

逐槽表至少显示：

| 槽 | Source | App wire | Firmware | Event | Selected | Owner | Effect/RGB | 结论 |
| --- | --- | --- | --- | --- | --- | --- | --- | --- |
| 1 | unassigned | off | off | none | no | agent | base / 48,48,48 | 一致 |

用户看到异常时只需点击对应槽，不需要理解 QMK Console 或从系统日志拼时间线。

## 9. 自动归因规则

诊断器按第一处不一致归因：

| 条件 | 归因 |
| --- | --- |
| S0 已经是错误状态 | 状态源/Native Shim |
| S0 正确，S1 错误 | App normalize/range/selected 逻辑 |
| S1 正确，S2 计划错误 | App delivery policy/coalescing |
| S2 正确，S3 编码与计划不符 | AgentWireEncoder |
| HID 写失败 | macOS 权限、连接或设备会话 |
| TX 成功但 firmware commit sequence 不变 | nRF 转发、轮询窗口或 wire 丢失 |
| RX 有变化但 parser reject 增加 | capability/phase/order/CRC/timeout |
| Firmware digest 与 expected 不同 | transport/parser/丢包；根据字段差异细分 |
| Firmware state 正确，Render Proof 错误 | firmware renderer/ownership |
| Render Proof 正确，实际颜色错误 | framebuffer、PWM flush、其他 writer 或硬件 |
| Owner 为 factory | VIA/原厂 RGB，不属于 Agent state 渲染 |
| 证据缺失或 capture nonce 不匹配 | 结论为“不足”，不得猜测 |

### 9.1 “无任务槽位闪烁紫灯”的标准判断

紫色在当前 Agent renderer 中只应来自 `cancelled` event；selected 只调亮度，不改变色相。诊断结果按以下顺序判定：

1. S0 若不是 `unassigned/idle`：Native Shim 或状态源错误；
2. S0 正确但 App 发送了 event/cancelled：App 映射或事件策略错误；
3. App 没发送 event，但固件 `eventActive=true/type=cancelled`：decoder 串包、旧 event 未清理或状态提交错误；
4. 固件 event 为空但 owner 为 `factory`：这是原厂/VIA 紫色效果，需调整接管范围或原厂灯效；
5. 固件 owner 为 `agent`、layer 为 `base/off`、计算 RGB 为灰，但实物为紫：renderer 后的 framebuffer/PWM/其他 writer 覆盖；
6. 以上证据无法在同一 capture 中取得：只报告“证据不足”，重新抓取，不做猜测性修复。

## 10. 诊断支持包

导出目录建议：

```text
NuphyBar-Diagnostics-<date>-<captureId>/
  manifest.json
  fault-injection.json
  verdict.json
  timeline.jsonl
  source-state.json
  expected-state.json
  firmware-state.json
  render-proof.json
  counters-before.json
  counters-after.json
  system-log.txt
  README.txt
```

`manifest.json` schema 2 包含 App/固件 build、macOS、键盘产品名、连接方式、capability、
schema version 和闭合的 fault 名称；`fault-injection.json` 只保存去敏后的语义 pipeline
证据或 firmware fault 选项，不保存任意 HID byte。默认不包含用户名、完整路径、任务内容、
普通按键或完整 HID input reports。导出前 UI 必须展示隐私说明。

`verdict.json` 记录：第一处不一致、置信度、缺失证据和建议下一步。对“端到端一致”或依赖
跨层比较的归因，只有 source、expected、firmware、render proof 属于同一 capture 时才能给出
“高置信度”。某层已有本 capture 的直接闭合失败证据时（例如 HID syscall 明确失败，或
before/after 分类 reject counter 只增加一个原因），允许高置信度定位该层；不得要求一个因
该失败本就无法产生的下游 proof，也不得用旧 capture 的下游 proof 补齐。

## 11. 测试与故障注入

### 11.1 主机测试

- canonical state 序列化与 CRC16 golden vectors；
- 结构化 trace 的稳定 schema 和隐私字段白名单；
- diagnostic usage 帧的重复 symbol、截断、坏 CRC、未知版本和超时；
- expected/actual 字段 diff；
- 自动归因规则逐项测试；
- 支持包不包含任务标题、正文、用户名和普通键盘报告。

### 11.2 固件测试

- 每种 commit 更新正确 sequence、digest 和分类 counter；
- 每一种 reject reason 都可独立观察；
- DIAG_REQUEST 半包、超时、重复和非法 slot 不改变 Agent state；
- 诊断模式超时自动关闭，不续租 state TTL；
- State Proof 与 App golden vector 完全一致；
- 每种 state/event/selected/owner 产生正确 Render Proof；
- 诊断队列拥塞不会阻塞普通输入、heartbeat 或 release。
- engineering fault 在 END 与 60 秒超时后必须清除，不能污染下一会话。

### 11.3 端到端故障注入

必须能够有意注入并正确归因：

1. Native Shim 给空槽错误状态；
2. App normalize 错误；
3. 丢失一个 delta；
4. snapshot fragment 乱序或 CRC 错误；
5. metadata 丢失；
6. SAFE phase 破坏；
7. 固件保留过期 event；
8. renderer 返回错误颜色；
9. NuphyBar 交还 owner 后原厂 RGB 显示紫色；
10. HID 写失败、Mac 唤醒和 BLE 重连。

验收标准：每种注入都在一次 60 秒诊断会话内定位到正确层级，不把下游现象误归因给上游；证据被故意删除时必须报告“证据不足”。

## 12. 实施阶段

### P0：统一 App trace，不改 wire

- 建立结构化 `DiagnosticEvent` 和 10 分钟 ring buffer；
- 为 source、normalize、plan、encode、send、ACK 增加稳定 stage；
- CLI 导出时间线与 expected state；
- 统一 QMK Console 日志格式。

建议代码落点：

```text
Sources/AgentLightCore/AgentDiagnosticState.swift       canonical bytes、digest、diff
Sources/AgentLightApp/Diagnostics/DiagnosticTrace.swift ring buffer 与隐私过滤
Sources/AgentLightApp/Stores/AppModel.swift             S0...S3 埋点与 capture 编排
Sources/AgentWireProbe/                                 首个命令行导出入口
```

完成后可以区分 S0...S3，但 firmware commit 与 render 仍需 Console 辅助。

### P1：Canonical state 与 proof codec

- Swift/C 共享 golden vectors；
- 实现 CRC16 state digest；
- 实现 diagnostic usage framing 和 decoder；
- 只做纯函数/host firmware tests，不改变生产行为。

建议代码落点：

```text
Sources/AgentLightHID/AgentDiagnosticWireCodec.swift
Tests/AgentLightCoreTests/AgentDiagnosticStateTests.swift
Tests/AgentLightHIDTests/AgentDiagnosticWireCodecTests.swift
firmware/air60-v2-enhanced/src/agent_light_diagnostics.{c,h}
firmware/air60-v2-enhanced/tests/test_diagnostics.c
```

### P2：固件 State/Render Proof

- 增加分类 counters、commit sequence、render decision mirror；
- 实现 DIAG_REQUEST 和 60 秒自动退出；
- 返回 HELLO、STATE_PROOF、RENDER_PROOF、COUNTERS。

必须修改 `agent_light_transport` 的每个 commit/reject 出口，而不是只在
`nuphybar_enhanced.c` 外层猜测结果；render proof 则在最终 ownership 判断和
亮度缩放完成后捕获。

### P3：App 一键诊断与自动归因

- 增加诊断设置页、逐槽对账表和支持包；
- 实现规则引擎；
- 对“空槽紫灯”等已知问题制作 fixture。

建议新增 `DiagnosticsView`，但诊断模型和规则引擎不得依赖 SwiftUI，确保 CLI、
单元测试和未来支持工具能复用同一逻辑。

### P4：端到端故障注入与实机验收

- 在 FULL、SAFE、USB 分别执行注入矩阵；
- 验证诊断本身不影响输入、TTL、功耗和恢复；
- 完成后才允许把旧散乱 diagnostic code 降级为兼容字段。

## 13. 完成定义

本方案完成时，维护者面对任意异常槽位，应能在 App 中开始诊断、点击槽位、导出支持包，并在不查看任务内容的前提下得到以下形式的结论：

```text
定位：Firmware renderer 之前的状态一致，renderer 之后不一致
证据：
- Source slot 4 = unassigned
- App expected = off, event = none, digest = 0x4A31
- Firmware committed = off, event = none, digest = 0x4A31
- Render owner = agent, layer = base, expected RGB = 48,48,48
- 用户观测 = flashing purple
下一步：检查 framebuffer/PWM flush 或后续 RGB writer；无需修改 Native Shim 或 wire encoder
```

如果系统不能给出这类有证据的结论，就仍然不算具备完备的问题定位能力。

当前逐项实现和验收状态见
[`OBSERVABILITY_IMPLEMENTATION_STATUS.zh-CN.md`](OBSERVABILITY_IMPLEMENTATION_STATUS.zh-CN.md)。
