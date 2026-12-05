# Air60 V2 Agent Light 实机开发与排障记录

> 历史记录：NuphyBar 2026-08 的实验与实机证据。文中“当前”、常量、路径和 UI 均指记录当时，
> 不代表 NuphyMicro 当前工作树，也不能作为十键 v3 已实机验证的依据。
> 当前入口见 [文档索引](../README.md)，验证范围见 [验证记录](../VERIFICATION.zh-CN.md)。

本文记录 NuPhy Air60 V2 ANSI 的 Agent Light / Agent Wire 从低延迟传输、灯效接管到数字键长按切换的实机开发经验。目标不是复述协议格式，而是保留本轮真正踩过的坑、有效的诊断方法和以后改动时必须守住的行为。

协议本身见 [`AGENT_WIRE_PROTOCOL.zh-CN.md`](../AGENT_WIRE_PROTOCOL.zh-CN.md)，构建和刷写说明见 [`../firmware/air60-v2-enhanced/README.md`](../../firmware/air60-v2-enhanced/README.md)。
所有新改动的强制开发、验证与 review 门槛见
[`DEVELOPMENT_STANDARD.zh-CN.md`](../DEVELOPMENT_STANDARD.zh-CN.md)；本文保留历史证据和故障模式，不替代该规范。
端到端状态证明、逐槽 render proof 和自动归因方案见
[`OBSERVABILITY_AND_DIAGNOSTICS.zh-CN.md`](../OBSERVABILITY_AND_DIAGNOSTICS.zh-CN.md)。

## 1. 当前经过实机验证的行为

- 只支持 **NuPhy Air60 V2 ANSI**；其他型号不能共用此二进制。
- 固件保留数字行 `1...0` 共 10 个键的协议能力；当前 App 允许用户配置接管前缀 `1...6`。
- 接管范围内的数字键：
  - 短按正常输入数字；
  - 按下后前 500ms 不发送普通键值；
  - 持续 500ms 后发送对应 Agent Key，并且本次按键不再输入数字；
  - selected 状态由 App 回写 metadata，固件在原状态色上播放 3000ms 呼吸；
    新键从满亮开始独立周期，旧键在 400ms 内从当前呼吸亮度平滑恢复到满亮；
  - 如果 App、连接或状态租约失效，必须 fail-open，恢复普通数字键行为。
- 接管范围外的数字键始终保持普通行为。
- 空闲的已接管键不能熄黑；它仍有基础灯色。selected 是独立标志，不是另一种任务状态。
- 未分配槽位与 idle 必须区分：USB/BLE 六态快照中的 unassigned 清为黑色且不接管按键，idle 保留低亮基础色并仍属于接管范围。
- 右侧五格状态栏和数字键灯效都由固件本地动画驱动；App 只发送语义状态，不连续传动画帧。
- 本轮最终实机通过的固件产物 SHA-256 为：

  ```text
  c46d7980f22b200accce0395044935b34a4b672e9f4d1b6a165abc1777edad22
  ```

  这是 2026-08-29 的构建产物标识。源码再次变化后必须重新记录哈希，不能把它当作永久版本号。

## 2. 数据链路的实际分层

调试时必须把链路拆开，不能用“灯亮了”或“按键有日志”推断整条链路正常：

```text
Codex / ChatGPT 状态
  → App 聚合成 snapshot / selected
  → USB snapshot/heartbeat；BLE 生产路径只用 v2 delta/六态 snapshot/heartbeat
    （旧 Agent Wire 仅保留在固件兼容/诊断边界，diagnostics-on 才开放 capture）
  → macOS HID Keyboard Output Report 1
  → nRF 保存并转发完整 rf_led_raw
  → STM32 Lighting/Agent Wire decoder
  → 已提交 transport state
  ├─ 本地 RGB 渲染
  └─ 数字键长按状态机
       → BLE inert usage 0x87...0x8C
       → macOS HID input monitor
       → App selectSlot
       → 新 selected metadata 回写固件
```

至少有五个彼此独立的成功条件：

1. Host 写入成功。
2. STM32 实际观察到 wire byte。
3. decoder 完整提交 metadata/snapshot。
4. 数字键状态机持续到长按阈值。
5. Agent Key usage 被 macOS 收到并被 App 解码。

任何一层都可能在其他层看似正常时失败。

## 3. 本轮踩过的坑

### 3.1 用低速完整帧发送所有变化，延迟不可接受

早期蓝牙路径把每次状态变化都编码成完整的 clocked frame。配置帧本身需要数秒，频繁状态变化还会排队，造成视觉延迟和新旧状态错配。

最终做法：

- 低频配置使用 Agent Wire v2 configuration；
- BLE 普通单槽状态走低延迟 Agent Wire v2 delta；
- BLE 重排、selected、启动/重连、终态清除和周期校正都使用 v2 原子六态 snapshot；
- 当前 App 不为旧固件提供 compact/legacy 生产 fallback；
- 旧 Agent Wire semantic code 只保留在固件兼容/诊断边界；diagnostics-on 额外开放诊断，production
  只保留 v2 capability/commit control plane；
- 动画完全留在固件。

经验：低带宽链路上传“状态语义”，不要上传“动画帧”。

### 3.2 把定时任务反复 cancel/restart，会让 heartbeat 永远发不出去

App 早期每收到一次 Codex generation 更新，都会取消并重启 heartbeat task。状态更新间隔小于 heartbeat 的 sleep 时长时，任务一直在睡眠完成前被取消。

结果是：

- App 看起来持续活跃；
- delta 也可能偶尔成功；
- 但固件租约最终过期；
- 数字键和灯效随即 fail-open。

正确模式是单实例长生命周期任务：

```swift
guard enhancedHeartbeatTask == nil else { return }
```

状态更新不应重置 heartbeat 的时钟。只有 disable、断开或 transport 切换才取消任务。

### 3.3 2 秒 ACK 超时会把兼容固件误报为不兼容

实机日志曾出现：完整 snapshot 已发送，但 App 在 2 秒后先显示 incompatible；约 30 秒后的 recovery snapshot 才收到固件 ACK 和电量证明。

这不是协议版本不兼容，而是 BLE 配置、metadata、snapshot 和 input telemetry 共用慢链路，首次回执可能晚到。

修复原则：

- 握手窗口必须覆盖至少一次恢复尝试；
- syncing 时约 9 秒提前重发完整状态；
- 不要在第一次短超时后立刻永久标红；
- 收到 active ACK 后仍等待电量数字序列，完成后才标记 active。

### 3.4 单个 ACK usage 可能是普通报告中的偶然字节

直接在原始 HID report 中搜索一个字节可能产生碰撞。只凭 `0x97`/revision ACK 字节就确认兼容，会把普通输入报告误识别为固件回执。

当前固件在 active ACK 后发送四个独立数字 usage：电量百位、十位、个位和充电标志。App 只有在 ACK 后完整解出该序列才完成握手。

经验：原始 report 扫描需要多步 proof 或明确 report 结构；不要用单字节存在性承担安全关键判定。

### 3.5 BLE HID descriptor 的 Usage Maximum 是硬边界

最初选择的 Agent Key usage 超过 stock BLE keyboard descriptor 的 `Usage Maximum 0xA4`，macOS 会在 App 看到之前直接丢弃。

最终 Agent Key 使用 `0x87...0x8C`，ACK、诊断和电量 usage 也全部保持在 descriptor 范围内，并选择 Air60 ANSI 布局不会正常产生的 inert usages。

经验：固件“调用 send_keyboard_report 成功”不代表主机能看到。先审 descriptor，再分配 usage。

### 3.6 只在 `process_record_user` 拦截已经太晚

NuPhy 厂商逻辑和 QMK action/tapping 可能先处理普通键。为了保证受控数字键在长按判断期间不产生 key-down，必须在 `pre_process_record_user` 阶段拦截。

同时，NuPhy 不同固件分支的运行时 matrix metadata 曾有差异，因此数字行识别使用双保险：

- 首选明确的 matrix row/column；
- 同时识别 `KC_1...KC_9` 和 `KC_0`。

诊断 usage `0x9C` 用来证明按键确实进入了预处理路径。但它只能证明“入口命中”，不能证明“按键已被成功接管”。

### 3.7 用 RGB 渲染副作用作为按键接管依据，会产生错误 fail-open

曾经用 `rendered_controlled_slot_count` 记录最近一次 RGB render 实际接管的键数，然后让按键状态机读取这个缓存。

问题是渲染调度和输入调度并不是同一个事务。即使 Agent state 已同步、灯效也能显示，按键到来时这个缓存仍可能是 0 或过期值。

接管判断必须直接读取权威状态，并与 `agent_light_key_color()` 的 guard 保持一致：

```c
agent_light_transport.state.synced &&
(agent_light_transport.state.features & AGENT_LIGHT_FEATURE_SLOT_LIGHTS) &&
slot < agent_light_transport.state.active_key_count
```

经验：不要把渲染结果、UI 状态或缓存当作权限/输入行为的 source of truth。

### 3.8 最终根因：新旧协议状态混用，housekeeping 立即撤销长按

这是本轮最隐蔽、也是最终导致连续输入 `111111...` 的问题。

按下受控数字键时，预处理已经正确进入 `SLOT_HOLD_PENDING`。但 BLE housekeeping 中仍保留旧版 lighting protocol 的清理条件：

```c
if (old_trigger != nuphybar_state.trigger_position ||
    nuphybar_state.mode != NUPHYBAR_ACTIVE)
    fail_open_slot_hold();
```

Agent Wire 工作时，旧版 `nuphybar_state` 本来就可以保持 inactive。所以下一轮 housekeeping 会在几毫秒内执行 `fail_open_slot_hold()`，注册普通数字 key-down。用户继续按住后，macOS 自然开始键盘连发。

这解释了当时所有看似矛盾的证据：

- heartbeat 正常；
- Revision 5 ACK 和电量 proof 正常；
- 数字键预处理探针正常；
- 但没有 Agent Key；
- 文本框里出现连续数字。

最终修复是彻底停止用旧协议状态清理 Agent Wire 的按键状态，只根据当前被按住的 slot 是否仍被 Agent Wire 权威状态接管来 fail-open：

```c
if (slot_hold_mode == SLOT_HOLD_PENDING &&
    !slot_is_controlled(held_slot))
    fail_open_slot_hold();
```

经验：迁移协议时，不能只替换发送和渲染路径。所有 timeout、cleanup、disconnect、lease 和 fail-open 分支都必须按 ownership 逐一审计。旧状态机的“安全清理”在新状态机中可能反而成为持续回归源。

### 3.9 Metadata 必须先于 snapshot，且冷启动默认不接管任何键

固件初始化和 release 后将 `active_key_count=0`、features 清零。完整 metadata 是接管范围和功能开关的唯一 authority。

如果默认写成 6，那么 metadata 丢失但 snapshot 成功时，会意外接管 `1...6`。因此 snapshot 可以缓存状态，但没有 metadata 时不能接管灯或输入。

经验：涉及输入接管时要 fail closed；涉及 App 崩溃、断连或租约过期时要 fail open。两者方向不同，必须明确区分：

- 未经完整配置，不开始接管；
- 已开始接管但控制端失联，恢复普通键盘。

### 3.10 状态更新不能只依赖 delta

旧版 Agent Wire 丢失 `working → off` delta 会让固件保留旧蓝色工作状态，终态 event
播完后又回到旧状态。因此终态清除使用 authoritative recovery snapshot；普通活跃
状态变化继续走低延迟 delta。协商成功的 BLE v2 只在恰好一个槽位变化时发送 delta，
selected 或多个槽位变化统一发送完整六态 snapshot，不依赖 event 覆盖终态。

另外需要周期 snapshot 修复任意单次丢包，但周期不能代替 heartbeat，两者职责不同：

- heartbeat：续租；
- snapshot：校正状态；
- LONG WAKE：从慢轮询重新拉起接收窗口。

BLE 正常灯效不再把 Complete/Error 拆成固定时长的 Agent Wire event。支持 v2 时，
普通单槽变化是四 logical 的 delta；任务重排、selected 变化和周期恢复是一次原子六态
snapshot。当前 App 不为未宣告 v2 的固件降级；周期恢复使用新 sequence，重连后也不会
被重复帧过滤。旧 Agent Wire 仍接受 terminal event，但增强固件将其视为
持久兼容状态，直到显式清除或租约失效。

v2 的版本 marker/type 使用旧协议未定义的 logical `112...127`；control/诊断 HELLO
的可选第 9 byte bit 0 提供固件身份和诊断证据。诊断关闭固件仍走 v2，但不开放
capture/state/render/counter 监控请求。
FULL 模式的相邻重复 payload 用保留 `127` spacer，SAFE 模式依靠 phase。理论 warm 时延
为：FULL delta 约 120ms、snapshot 约 180ms；默认 SAFE delta 约 1.2s、snapshot 约
1.8s。普通 delta 不执行 LONG WAKE，只有 recovery
或 warm confidence 过期才重新拉起 25ms polling。

BLE Agent Wire v2 configuration 使用 userProtocolLevel，不能让 Codex Micro 瞬时
auto-dim 0% 把受控键伪装成掉状态。USB 在存在可见任务时也保持用户亮度，没有可见任务
时才允许真实 0。这两个 transport 的入口刻意不同，修改时必须执行亮度/接管实机矩阵。

本章涉及的脆弱约束已经集中到
[`ENHANCED_V2_REGRESSION_GUARDS.zh-CN.md`](../ENHANCED_V2_REGRESSION_GUARDS.zh-CN.md)，
后续重构必须逐项验证。

### 3.11 优化传输时不能丢掉右侧 New File Bar 的语义

低延迟重构一度让数字键状态更新变快，却让右侧 New File Bar 不再随任务状态变化。这类回归通常不是 LED 驱动失效，而是新 wire path 只携带 slot state，遗漏了 status-bar feature 或 aggregate/event 语义。

必须把两类输出当成独立 consumer：

- 数字键读取各 slot 的状态、事件和 selected；
- 右侧五格读取所有受控 slot 的聚合状态。

工作中、等待、错误、完成的优先级和动画不能由 App 高频逐帧模拟，而应由固件从已提交状态本地计算。关闭 Slot Lights 时也不能顺便关闭 Status Bar，反之亦然。

经验：替换 transport 时要列出所有下游消费者逐个核对，不能因为主要灯效恢复就认为功能等价。

### 3.12 “协议支持 10 键”和“产品当前开放 1–6”是两层能力

固件和 Agent Wire 的 snapshot 使用 10 个数字行 slot，这是最大能力；当前 App 的设置范围是 1–6，这是产品约束。两者不能共用一个错误的 `slotCount` 假设。

- wire snapshot 始终编码 10 个 2-bit 状态；
- App 把未开放位置补成 off；
- metadata 的 `activeKeyCount` 决定实际接管前缀；
- selected 必须小于 `activeKeyCount`；
- 接管范围外的数字键输入和原厂灯效不能改变。

以后把 App 上限开放到 10 时，只应改变产品设置范围，不需要重写协议。

### 3.13 新 marker 必须避开旧编码的完整值域

Lighting Protocol v2 新增 `activeKeyCount` 时，最初使用 `0xC0...0xC5` 和
`0xD0...0xD5` 表示亮度开启/关闭与接管范围。这个分配看似空闲，实际与旧版
“合法触发键位置设置 bit 7 表示零亮度”的编码相撞。例如旧包 `0xC0` 表示
触发位置 64 且亮度为 0，新 decoder 却会把它误读成新格式的接管范围。

最终 marker 改到旧编码不可能生成的范围：

```text
0x70...0x75  activeKeyCount 1...6，亮度非零
0xF0...0xF5  activeKeyCount 1...6，亮度为零
```

旧触发位置最大为 107，因此普通形式不可能产生 `0x70...0x75`；零亮度形式只会
在合法位置上设置 bit 7，也不可能产生 `0xF0...0xF5`。Swift 和 C 两端都保留
`0xC0` 旧包回归测试。

经验：分配协议值时不能只搜索“当前源码有没有使用这个常量”，必须推导旧编码器
能够生成的整个值域，并为容易碰撞的旧包建立兼容测试。

## 4. 正确的数字键长按状态机

状态机应只有以下四种状态：

| 状态 | 含义 | 允许的输出 |
| --- | --- | --- |
| `IDLE` | 没有受控数字键按住 | 普通未接管键照常 |
| `PENDING` | 受控键已按下，等待 500ms | 不发送任何数字 key-down |
| `SELECTED` | 已达到阈值并发送 Agent Key | 松开时不补发数字 |
| `PASSTHROUGH` | 中途失去接管或按下另一个键 | 注册原数字键，松开时 unregister |

关键转移：

```text
IDLE --受控键按下--> PENDING
PENDING --500ms 且仍受控--> SELECTED + Agent Key
PENDING --原键提前松开--> IDLE + tap 数字
PENDING --接管失效--> PASSTHROUGH + register 数字
PENDING --另一键按下--> PASSTHROUGH + register 原数字
SELECTED --原键松开--> IDLE
PASSTHROUGH --原键松开--> IDLE + unregister 数字
```

必须验证“长按期间没有任何普通 key-down”。只检查最终是否 selected 不够，因为错误实现可能同时完成 selected 和数字连发。

## 5. 日志判读手册

读取最近日志：

```sh
/usr/bin/log show --last 5m --info --style compact \
  --predicate 'subsystem == "com.maige.NuphyBar"'
```

### 5.1 正常启动和握手

期望顺序：

```text
NuPhy Bluetooth keyboard HID session is ready
Queueing Bluetooth enhanced snapshot
Sent atomic Agent wire snapshot
Bluetooth enhanced ACK candidate: active=true, firmwareRevision=...
Bluetooth enhanced active ACK observed; awaiting battery proof
Bluetooth enhanced battery proof decoded
Bluetooth enhanced handshake verified by battery telemetry
Sent Agent wire heartbeat
```

### 5.2 数字键路径

```text
Firmware numeric-key pre-process path observed
Bluetooth Agent Key decoded: slot=N
```

判断方法：

| 观察 | 说明 |
| --- | --- |
| 没有 pre-process probe | 物理键映射、固件版本或 input monitor 有问题 |
| 有 probe，但没有 Agent Key，且产生数字连发 | `PENDING` 没建立或被立即 fail-open |
| 有 probe，没有数字，也没有 Agent Key | housekeeping/timer 没服务，或 usage 回传失败 |
| 固件发送 Agent Key，但 App 没解码 | HID descriptor、usage 范围或 report monitor 有问题 |
| App 解码 Agent Key，但 selected 不变 | slot generation/range guard 或 Codex `selectSlot` 失败 |
| selected 改变但灯不呼吸 | metadata 回写或固件 selected 渲染有问题 |

### 5.3 日志必须结合用户可见输出

用户输入的一串 `1111112222...` 是非常有价值的证据：它证明系统曾发送真实 key-down，并由 macOS repeat，而不是简单的 release 时补发一次 tap。

不要因为看到 pre-process probe 就宣布按键拦截成功。探针是在接管判断之前发送的。

## 6. 回归测试清单

### 6.1 自动测试和构建

```sh
swift test
./firmware/air60-v2-enhanced/test.sh
./firmware/air60-v2-enhanced/build.sh
shasum -a 256 \
  firmware/air60-v2-enhanced/build/NuphyBar-Air60-V2-enhanced.bin
```

App 测试至少覆盖：

- Agent Wire FULL/SAFE 编解码；
- metadata 的 active prefix、features 和 selected；
- 20-bit snapshot、fragment 顺序和 CRC；
- 重复 logical code 的 spacer；
- 状态更新 coalescing；
- terminal clear 使用 authoritative snapshot；
- ACK + battery proof；
- 普通 keyboard usage 不被识别为 Agent Key。

固件纯函数测试至少覆盖：

- metadata 缺失时 active key count 为 0；
- metadata 范围 1...10；
- snapshot 原子提交，乱序/CRC/超时不覆盖旧状态；
- delta/event/heartbeat 的续租规则；
- wire fast TTL 与 Agent state TTL 相互独立；
- LONG WAKE 从 200ms 轮询恢复；
- release/TTL 后清空接管范围和 feature；
- idle 基础色、selected 呼吸和右侧聚合状态。

### 6.2 实机矩阵

每次修改输入、租约、metadata 或 housekeeping 后，至少执行：

1. APP 关闭：`1...0` 全部正常输入，无接管残留。
2. APP 开启，接管数设为 1：
   - 短按 `1` 只输入一次；
   - 长按 `1` 超过 500ms，不产生数字并切换 selected；
   - 长按 `2` 仍普通连发。
3. 接管数设为 6：逐个测试 `1...6` 的短按和长按，`7...0` 保持普通。
4. 长按尚未到 500ms 时退出 APP：当前数字键应安全转为普通输入，不得卡住。
5. 长按过程中断开蓝牙：重连后不得残留按下状态。
6. 按住受控键期间再按另一键：原键进入 passthrough，不能吞掉组合输入。
7. 连续运行至少 1 分钟：确认 heartbeat 没被高频状态更新饿死。
8. 观察工作、等待、错误、完成、idle、selected 和右侧状态栏。
9. 测试 Caps Lock，确认协议从不覆盖真实 Caps bit。
10. 重启 App 和键盘，确认能自动恢复并且不会短暂误报 incompatible。

## 7. 修改代码时的审查规则

本节是本轮排障形成的专项搜索提示；完整合入门槛以
[`DEVELOPMENT_STANDARD.zh-CN.md`](../DEVELOPMENT_STANDARD.zh-CN.md) 为准。

涉及新协议或输入接管的改动，代码审查必须搜索以下全部位置，而不是只看主路径：

```sh
rg -n "fail_open|release|timeout|TTL|disconnect|heartbeat|housekeeping|\
active_key_count|features|selected|trigger|nuphybar_state|agent_light_transport" \
  Sources firmware/air60-v2-enhanced
```

逐项回答：

- 谁是当前功能的 source of truth？
- legacy state 是否还能影响新路径？
- metadata 丢失时会不会意外接管？
- App 崩溃后多久恢复普通键盘？
- 高频状态更新会不会重启或饿死定时任务？
- 重复值是否能穿过“只在变化时转发”的硬件寄存器？
- report usage 是否在 descriptor 范围内？
- ACK 是否有足够 proof 排除普通输入碰撞？
- 长按成功时是否保证从未发送普通 key-down？
- 用户拿到的二进制是否有新时间戳和 SHA-256 可核对？

## 8. 不要再采用的调试方式

- 不要仅凭理论时序宣称延迟已经解决；必须看 host 日志和实机灯/输入。
- 不要把发送 API 成功等同于固件收到。
- 不要把 ACK 成功等同于数字键状态机成功。
- 不要把 RGB 正常等同于输入接管正常。
- 不要只加大 timeout 掩盖 heartbeat starvation。
- 不要为了动画提高持续无线更新频率。
- 不要在新旧协议并存时保留未经 ownership 审计的 cleanup 分支。
- 不要反复给用户同名固件却不提供时间戳或 SHA-256。
- 不要在没有实机证据时同时修改 App、固件、usage 和时序；一次只验证一个链路假设，并保留诊断标记。

## 9. 后续型号移植

Air75 V2 暂缓。未来移植时只能复用协议和方法，不能复用 Air60 V2 二进制、matrix 坐标、LED index 或厂商状态假设。开始前必须重新确认：

- 官方 QMK 基线 commit；
- matrix row/column 与数字行位置；
- LED 拓扑和最终 framebuffer writer；
- RF raw byte 的保存与轮询位置；
- BLE descriptor 的 usage 范围；
- `link_mode`、disconnect、sleep、housekeeping 和 factory cleanup 的调用顺序。

本轮最重要的结论是：协议迁移的风险主要不在编码本身，而在旧状态机留下的隐式 ownership。传输、渲染、输入、租约和清理必须共享同一份权威状态，才能避免“看起来都正常，但下一轮 housekeeping 又把功能撤销”的回归。

## 10. 2026-08-29 可观测性实现状态

[`OBSERVABILITY_AND_DIAGNOSTICS.zh-CN.md`](../OBSERVABILITY_AND_DIAGNOSTICS.zh-CN.md)
的 P0–P3 软件路径已经实现并通过自动验证：Swift canonical state/CRC、结构化
ring buffer、framed decoder、同 tick State/Render Proof、分类 counters、60 秒会话、
十槽对账、用户可见输出标注、自动归因和隐私安全支持包均已接通。五个 counter
page 使用同一 nonce 的固件冻结快照；v2 扩展页记录 hello/commit/expiration/release
与 last-update；普通输入抢占后 App 会对缺失分页做有界重试。

本次自动验证结果：

- Swift Testing：135 tests passed；
- firmware host tests：enhanced protocol 与 diagnostic codec 均 passed；
- pinned QMK 完整构建：passed，binary size `75436` bytes；
- 输出 SHA-256：`c9c5960ce9e3cb286589f70fc00026a17b46d1c42e43373955feb31a88e3f17d`。

这些结果不等于实机验收。P4 的 SAFE/FULL 蓝牙、USB、Mac 唤醒、BLE 重连、
真实光学输出、输入无干扰和功耗矩阵仍需在准确型号的 Air60 V2 ANSI 上执行；
刷写必须继续遵守独立人工确认节点，未执行前不得写成“实机通过”。
