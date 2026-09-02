# NuphyBar Codex Micro 接入与 Hook 替换计划

> [!IMPORTANT]
> 本文是 2026-08-27 形成的历史实施计划，用于保留决策过程，其中的阶段任务、
> 自定义触发键、5 秒租约和蓝牙紧凑帧不再代表当前实现。现行开发门槛见
> [`DEVELOPMENT_STANDARD.zh-CN.md`](DEVELOPMENT_STANDARD.zh-CN.md)，当前 wire 行为见
> [`AGENT_WIRE_PROTOCOL.zh-CN.md`](AGENT_WIRE_PROTOCOL.zh-CN.md)，最终实机结论见
> [`AIR60_V2_AGENT_LIGHT_ENGINEERING_NOTES.zh-CN.md`](AIR60_V2_AGENT_LIGHT_ENGINEERING_NOTES.zh-CN.md)。

> 状态：历史计划已实施并经过后续迭代；保留作设计背景，不作为验收清单
> 核心目标：保持 NuphyBar 现有能力，把 Codex 状态来源从 Hook 替换为 Codex Micro，并提供六槽逐键灯与确定性的增强状态条
> 目标硬件：NuPhy Air60 V2 ANSI；stable-v7 保留为兼容固件，增强能力使用独立的新协议和固件
> 交互边界：只允许六槽任务切换；不实现审批、拒绝、语音、技能或常用命令快捷键
> 最高优先级：用户可随时关闭全部增强能力，使键盘恢复普通输入、原厂 RGB 和原厂侧灯行为

> 最终实施说明：状态接入采用 `maxxspotter/codex-micro-app` 验证的进程内 `node-hid` Native Shim，不创建系统级虚拟 HID。NuphyBar 只移植固定上游提交的 MIT shim 层，socket bridge、状态所有权和生命周期均由 Swift 实现。独立 enhanced 固件在 USB 使用 VIA Raw HID；蓝牙最终改为标准 Keyboard LED Output Report ID 1 上的 Agent Wire 语义协议。NuPhy 公开源码没有 NRF Raw HID 桥，因此 2.4G 暂不宣称支持。

## 最终实现与原计划的主要差异

- 产品交互由“自定义触发键 + `1–6`”改为“受控数字键短按正常输入、长按 500ms 选择任务”；
- App 可配置接管前缀 `1...6`，wire/固件保留 `1...0` 共 10 键能力；
- Bluetooth 高频状态不再走旧 clocked compact snapshot，而使用 metadata、delta、event、heartbeat 和 CRC snapshot；
- LONG WAKE 在固件退回 200ms 轮询后重新建立 25ms 接收窗口；
- wire fast polling TTL 为 2 秒，Agent state TTL 为 20 秒，heartbeat 周期为 3 秒；
- metadata 完整提交前不接管任何键，状态失联后 fail-open；
- active ACK 使用 Revision 5 usage `0x9B`，并结合电量数字序列完成握手证明。

以下章节按历史计划原样保留。修改当前代码时不得从其中复制过时常量或交互规则。

## 1. 目标澄清

这次工作不是“把 Air60 V2 复制成一把完整的 Codex Micro”，也不是给键盘增加一组通用 ChatGPT 命令键。产品范围只有：可靠取得六槽原生状态、显示逐槽灯光、允许切换这六个任务，以及用右侧五灯提供全局状态提醒。

需要保持不变的是：

- NuphyBar 对 Claude Code、Antigravity、OpenCode、Grok Build、Hermes、OpenClaw 等 Agent 的现有接入；
- 多 Agent 会话聚合和过期规则；
- `AgentStateFile`、Darwin Notification 和 App 内状态刷新机制；
- 现有两字节 LED Output Report 和 stable-v7 继续作为兼容路径；
- Caps Lock、普通 RGB、VIA、蓝牙输入、睡眠、唤醒和重连行为；
- 当前“状态变化时只发送一次，动画由键盘本地生成”的低流量设计；
- 用户关闭增强能力后，键盘必须恢复为没有任务灯、没有任务切换、没有状态条覆盖的普通键盘。

只替换这一段：

```text
旧：Codex Hook → HookEventMapper → AgentEvent(.codex)
新：ChatGPT Desktop / Codex Micro 状态 → CodexMicroSource → AgentEvent(.codex)
```

替换完成后，Codex 不再依赖 `~/.codex/hooks.json`，但 NuphyBar 的其余数据流和产品能力仍然存在。六槽增强模式需要一条新的下行协议；没有安装增强固件或主动关闭功能时，继续使用兼容路径或完全不控制键盘。

## 2. 为什么要替换 Codex Hook

当前 Hook 能观察提示提交、工具调用、权限请求和停止等生命周期事件，但它看到的是事件，不是 ChatGPT Desktop 最终展示给用户的任务状态。

尤其是 `PermissionRequest`：自动审批与真正等待人工输入可能具有相似的 Hook 外观。NuphyBar 只能通过延迟和后续工具事件进行修正，因此黄色等待灯可能短暂误报。

Codex Micro 使用 ChatGPT Desktop 维护的原生状态：

| Micro 状态 | 含义 | 映射到 NuphyBar |
|---|---|---|
| `Idle` | 任务空闲 | `.idle` |
| `Thinking` | ChatGPT 正在工作 | `.working` |
| `Complete` | 任务完成且有未读更新 | `.complete` |
| `Requires input` | 确实需要批准或回复 | `.waiting` |
| `Error` | 任务出错 | `.error` |
| `No assigned chat` | 槽位未分配 | 不产生活跃会话 |

迁移的首要价值是让 NuphyBar 的 Codex 状态以 ChatGPT Desktop 为事实来源，消除 Hook 推断歧义；在这个可靠状态源之上，增强模式才进一步提供六槽逐键灯、任务切换和更明确的状态条。

官方功能说明：<https://learn.chatgpt.com/docs/features/codex-micro>

## 3. 关键事实与当前未知项

OpenAI 官方文档确认：

- Codex Micro 与 ChatGPT Desktop 配合工作；
- 六个 Agent Key 可以跟随任务并显示上述六种状态；
- ChatGPT Desktop 检测到受支持设备后提供 `Settings > Codex Micro`；
- 官方支持 Codex Micro 和 Creator Micro 2。

官方文档目前没有公开：

- 供第三方 macOS App 订阅任务状态的 SDK 或 API；
- 设备发现条件、HID 描述符、Report ID 或设备身份要求；
- 状态消息的正式协议、版本兼容承诺和错误处理规范；
- 第三方键盘或虚拟 HID 设备的兼容与分发政策。

因此，Report `0x06`、64-byte 报告、JSON-RPC 方法名等内容只能视为社区研究线索，不能写成已经由 OpenAI 保证的接口。正式实施必须先完成可复现的只读协议验证，再决定接入点。

## 4. 目标架构

迁移后的主数据流应为：

```text
ChatGPT Desktop
    │
    │ Codex Micro 原生状态（接入方式待验证）
    ▼
CodexMicroSource
    │ 原始六槽状态
    ▼
CodexMicroState（六槽快照）
    ├── 规范化为 AgentEvent，与其他 Agent 继续聚合
    └── 生成 Lighting Protocol v2 六槽快照
    ▼
NuphyBar App
    ├── 兼容模式：现有 2-byte LED Output Report
    └── 增强模式：带版本、世代与校验的六槽报告
    ▼
Air60 V2
    ├── stable-v7：现有右侧五灯
    └── enhanced：数字键 1–6 + 增强右侧五灯
```

这条架构有以下硬约束：

1. `CodexMicroSource` 只负责取得原始状态，不直接写 RGB。
2. `CodexMicroState` 以完整快照维护六槽，聚合状态仍通过现有 `AgentEvent` 数据流。
3. 六槽逐键灯只通过版本化的 Lighting Protocol v2 下发；旧设备继续走 v1。
4. 移除 Codex Hook 不能影响其他 Provider 的 Hook、插件和状态记录。
5. 总开关关闭或连接失效时，固件必须 fail-open 到普通键盘模式。

## 5. 接入策略与可行性门槛

### 5.1 Micro 状态源

首选方案是在 NuphyBar macOS App 内实现隔离的 `CodexMicroSource`：

- 与 ChatGPT Desktop 的 Micro 通道建立只读兼容连接；
- 接收一个或多个任务槽的状态更新；
- 为每个槽生成稳定的 Codex 会话 ID；
- 把状态规范化为现有 `AgentEvent`；
- 默认不发送任何命令事件；只有用户启用“任务切换”后，才允许发送 Agent Key 1–6。

状态源仍应优先放在 App 内。兼容模式可以完整保留 stable-v7 和现有蓝牙灯光链路；六槽增强模式则由同一状态源生成 Lighting Protocol v2，并要求独立的 enhanced 固件。

但它必须先证明以下条件：

- macOS 用户态进程能够以受控方式接收 ChatGPT Desktop 发给 Micro 的状态；
- 不需要冒用、复制或公开分发第三方 USB/Bluetooth 身份；
- 不会抢占真实键盘、破坏 Input Monitoring 或与其他键盘工具冲突；
- ChatGPT Desktop 重启、Mac 睡眠和连接恢复后可以自动重新同步完整状态；
- 协议变化时能安全降级，不影响 NuphyBar 的其他 Agent。

任一条件无法满足时，不应把实验实现伪装成稳定支持。

### 5.2 Lighting Protocol v2 与增强固件

六槽状态不能通过现有 Num/Scroll 两位编码表达，因此增强模式必须增加版本化数据包，至少包含：

```text
version
generation
enabled
slot[6]          // 每槽 3 bit 状态
selectedSlot     // 0...5 或 none
aggregateState
featureFlags     // slot lights / status bar / task switching
checksum
```

第一阶段优先验证 USB Raw HID 或 Vendor HID；蓝牙必须单独证明 NuPhy 无线模块能可靠转发。若蓝牙只能复用标准 LED Report，则分帧方案必须有序号、校验、完整快照、超时和重复包处理，不能把中间分片显示成灯光。

增强固件只增加以下功能：

- 数字键 `1–6` 显示六槽状态，但按键仍输出普通数字；
- 可选的 `自定义触发键 + 1–6` 任务切换；
- 右侧五灯按预定义状态机显示全局状态；
- 接到 disable、断连或超时后恢复原厂 RGB 与侧灯。

不实现 Micro 的语音、旋钮、摇杆、审批、拒绝、技能或通用 Command Key。

## 6. 灯光与功能状态机

状态机必须先于动画代码确定。固件不能根据最近一次收到的颜色临时猜测下一步，而要以完整快照、连接租约和功能开关为唯一输入。

### 6.1 全局运行状态

| 状态 | 进入条件 | 键盘行为 | 退出条件 |
|---|---|---|---|
| `ordinary` | 总开关关闭、未握手、协议不兼容、断连、租约过期、App 退出 | 所有键保持原始 keycode；不接管 `1–6` RGB；不覆盖右侧灯 | 收到启用后的合法完整快照 |
| `syncing` | 用户启用功能或连接恢复，但尚无完整快照 | 行为与 `ordinary` 完全相同，不显示旧状态 | 合法完整快照 → `active`；超时 → `ordinary` |
| `active` | 已验证版本、校验和与完整快照，且租约有效 | 按功能位启用槽位灯、状态条和任务切换 | disable、断连、睡眠、协议错误或租约过期 → `ordinary` |

硬性规则：

- 只有 `active` 可以覆盖灯光或解释 `自定义触发键 + 1–6`；
- 不允许显示上次连接遗留的六槽状态；
- 每个快照带单调递增 `generation`，旧包和重复包不改变状态；
- 快照必须一次性替换六槽，不能逐槽更新造成混合世代；
- 心跳只能续租，不能修改灯光；建议租约 5 秒，丢失后立即回到 `ordinary`；
- 睡眠前清除运行态，唤醒后必须重新握手并取得完整快照；
- `ordinary` 不是“熄灭所有灯”，而是完全交还给原厂 RGB、侧灯、电量与 Caps Lock 逻辑。

### 6.2 六槽状态

每个槽只有以下状态：

| 槽状态 | 数字键 `1–6` | 含义 |
|---|---|---|
| `unassigned` | 不覆盖，显示原厂 RGB | 没有分配任务 |
| `idle` | 低亮白色 | 已分配但空闲 |
| `thinking` | 蓝色 | 正在工作 |
| `complete` | 绿色 | 完成且有未读更新 |
| `requiresInput` | 琥珀色 | 确实需要批准或回复 |
| `error` | 红色 | 任务失败 |

`selected` 是独立标志，不是第七种状态。选中槽在原状态色上做缓慢脉冲；如果槽为 `unassigned`，不为了 selected 强行点亮。数字键的物理输入始终保持 `1–6`，只有用户主动启用“任务切换”时，`自定义触发键 + 1–6` 才发送 Agent Key 事件。

任务切换触发键由用户在 NuphyBar 设置中选择，不在固件中写死为 `Fn`。配置规则：

- 默认不设置触发键，因此任务切换默认关闭；
- 触发键保存为明确的物理键位置或固件可稳定识别的 keycode，不依赖当前输入法字符；
- 触发键不能选择数字键 `1–6`；设置页优先推荐修饰键、锁定键或用户不常单独长按的键，对普通字符键显示延迟/连发风险提示；
- 只有触发键按住期间按下 `1–6` 才解释为 Agent Key 1–6；
- 组合成立时抑制触发键和数字键的普通输出，避免同时切换任务并输入数字；
- 固件在触发键按下后先进入 `triggerPending`，不立即上报；若下一键是 `1–6` 则只发送 Agent Key，若是其他键则先补发触发键按下再转发后续按键，单独释放则补发一次原始点击；
- 单独按 `1–6` 和触发键与非数字键组合时保持原始顺序与行为；
- 用户更换 VIA 键位、切换层或选择冲突按键后，App 必须提示重新确认映射；
- 关闭任务切换子开关、总开关或退出 `active` 后，触发键不再被固件特殊解释。

### 6.3 右侧五灯解析优先级

右侧状态条汇总 Codex 六槽和其他 NuphyBar Agent，优先级固定为：

```text
Error > Requires input > Thinking > Complete > Idle / Unassigned
```

同一快照只能选择一个持续效果：

| 聚合状态 | 右侧五灯效果 | 抢占规则 |
|---|---|---|
| `error` | 红色五格双脉冲 | 立即抢占全部其他效果 |
| `requiresInput` | 琥珀色五格双脉冲 | 仅被 error 抢占 |
| `thinking` | 蓝色连续波浪 | 被 error/requiresInput 抢占 |
| `complete` | 绿色五格呼吸 | 被前三者抢占；状态消失即停止 |
| `idle/unassigned` | 不覆盖 | 恢复原厂侧灯和电量逻辑 |

附加的瞬时效果必须遵守：

- 选中槽变化可显示一次不超过 300ms 的白色扫光；
- error 或 requiresInput 存在时禁止白色扫光，避免遮住关键提醒；
- 瞬时效果结束后重新根据当前完整快照解析，不恢复缓存的旧动画；
- 不通过闪烁次数编码槽位或任务数量，精确信息由数字键 `1–6` 承担；
- 不使用录音、语音处理、技能执行或审批相关的灯光状态。

### 6.4 普通键盘恢复状态机

App 提供总开关 `启用 NuphyBar 键盘增强`，并提供三个子开关：

- `六槽数字键灯`；
- `右侧增强状态条`；
- `自定义触发键 + 1–6 切换任务`。

关闭总开关时必须按以下顺序执行：

```text
App 停止产生新快照
→ 发送带新 generation 的 disable
→ 固件原子清除六槽、选中槽、triggerPending、瞬时动画和租约
→ 固件进入 ordinary 并回复确认
→ App 停止 enhanced v2 传输；若 Native Shim 仍作为 stable-v7 的状态源，可继续保持只读连接
```

即使 disable 丢失，租约过期也必须自动恢复。App 未运行、崩溃、被强制退出或没有权限时，键盘不能继续处于增强模式。关闭后：

- `1–6`、自定义触发键及其所有组合恢复固件/VIA 原始行为；
- 所有逐键 RGB 恢复当前原厂 RGB 模式，而不是统一熄灭；
- 右侧灯恢复原厂动画、电量和连接提示；
- 不再发送或接收 Agent Key 事件；
- 不再显示任何缓存的 Agent 状态。

## 7. App 改造范围

### 7.1 新增隔离的状态源

建议新增：

```text
Sources/AgentLightCore/CodexMicroState.swift
Sources/AgentLightCore/LightingProtocolV2.swift
Sources/AgentLightApp/Services/CodexMicroSource.swift
Sources/AgentLightApp/Services/CodexIntegrationController.swift
Tests/AgentLightCoreTests/CodexMicroStateTests.swift
Tests/AgentLightCoreTests/LightingProtocolV2Tests.swift
Tests/AgentLightAppTests/CodexMicroSourceTests.swift
```

职责建议：

- `CodexMicroState`：逐槽模型、状态映射、快照替换、断连清理；
- `LightingProtocolV2`：功能位、六槽快照、generation、校验和与 disable；
- `CodexMicroSource`：连接、握手、收包、重组、解码和重连；
- `CodexIntegrationController`：在 Micro 与旧 Hook 之间选择，不允许两个来源同时写入 Codex 状态；
- 现有 `AgentState`：保持通用聚合器，不感知 Micro 协议。

### 7.2 修改 Codex 集成设置

Codex 设置项应从“安装 Hook”改为展示接入状态：

- `Micro 已连接`；
- `Micro 可用但未连接`；
- `当前 ChatGPT Desktop 不支持或协议不兼容`；
- 可选的“临时使用旧 Hook”迁移开关。

键盘设置必须在首屏提供：

- 总开关 `启用 NuphyBar 键盘增强`；
- 子开关 `六槽数字键灯`；
- 子开关 `右侧增强状态条`；
- 子开关 `自定义触发键 + 1–6 切换任务`；
- `任务切换触发键` 选择器及冲突提示；
- 当前模式：`普通键盘 / 正在同步 / 增强模式 / 协议不兼容`；
- `恢复普通键盘` 操作，执行 disable、等待固件确认并停止 Micro 状态源。

总开关优先于所有子开关。升级后的默认值必须保守：兼容固件行为不变；增强固件首次发现时由用户显式启用六槽与任务切换。

在 Micro 稳定前，不要直接删除旧 Hook 代码。应先提供显式回退，再分版本弃用。

### 7.3 保持其他 Provider 不变

`IntegrationInstaller` 中只有 `.codex` 分支需要迁移。Claude Code、OpenCode、Grok Build、Hermes、OpenClaw 和 Antigravity 的安装、卸载、冲突保护及就绪状态不能被重构牵连。

## 8. 分阶段实施计划

### 阶段 0：冻结现有行为基线

记录并测试：

- stable-v7 的固件校验值和恢复步骤；
- App 到键盘的 2-byte 报告；
- 右侧五灯四种现有效果；
- 多 Agent 聚合优先级和过期规则；
- 蓝牙断开重连、睡眠唤醒和状态补发；
- 当前所有 Provider 的安装与卸载行为。

退出条件：能用自动化测试和真机检查证明后续改动没有改变现有功能。

### 阶段 1：Micro 只读可行性实验

> 进度：已完成。证据结论为“可通过显式启用的进程内 Native Shim 接入”；不是公开 API，也不是系统级虚拟 HID。

建立独立实验工具，不修改正式 App 和固件：

- 记录设备枚举、描述符和状态更新的可复现实验；
- 验证 Idle、Thinking、Complete、Requires input、Error、Unassigned；
- 验证多任务、重启、断连、睡眠和重连；
- 区分官方已确认行为与社区推断字段；
- 确认是否能在不发送控制动作的情况下只接收状态；
- 评估身份、许可、商标和公开分发风险。

退出条件：得到“App 内可接入 / 只能硬件接入 / 当前不可产品化”之一的证据结论。没有证据时不进入正式实现。

### 阶段 2：实现 `CodexMicroSource`

> 进度：已完成主机接收路径、原子六槽映射、断连清理和协议失配降级。

在阶段 1 证明 App 内接入可行后：

- 实现有长度上限的分帧与解码；
- 把完整槽位快照规范化成 `AgentEvent(.codex)`；
- 增加连接世代、去重、超时和重同步；
- 未知消息安全忽略并记录诊断；
- 确保协议异常不会阻塞主线程或键盘发送；
- 禁止任何授权或控制类上行消息。

退出条件：模拟协议与录制回放测试全部通过，且不需要改动 `AgentState` 的通用语义。

### 阶段 3：Lighting Protocol v2 与状态机主机测试

> 进度：已完成。16-byte v2 包已封装进 32-byte VIA Raw HID，主机实现能力探测、ACK、心跳、disable 与 Agent Key 输入。

- 固化 v2 数据包、feature flags、generation、校验和、心跳与 disable；
- 对全局 `ordinary/syncing/active` 状态机做穷举转换测试；
- 对六槽状态、selected 标志和右侧状态条解析器做纯函数测试；
- 验证乱序、重复、截断、坏校验、断连、租约过期和睡眠恢复；
- 证明关闭总开关后不再产生灯光覆盖或 Agent Key 事件。

退出条件：在不连接键盘的主机测试中，任何异常输入最终都收敛到 `ordinary`。

### 阶段 4：增强固件与六槽灯

> 进度：开发完成，等待用户最终真机验收。固件基于 NuPhy QMK 提交 `f1856912d603800eaca227ae2e1c5c8548fdf261` 构建，USB DFU 二进制已成功产出；无线保持 fail-open 兼容模式。

- 新建独立 enhanced 固件，不覆盖 stable-v7 构建和发布物；
- 确认 v2.1.5 的数字键 `1–6` LED 索引和 RGB 刷新顺序；
- 在合法完整快照下覆盖六槽灯和右侧五灯；
- 实现可独立关闭、可配置触发键的 `自定义触发键 + 1–6` 任务切换；
- 实现 disable 确认、5 秒租约和普通键盘恢复；
- USB 使用 Raw HID；蓝牙仅在检测到帧活动后的短窗口把 NRF 状态同步从 200 ms 临时提高到 30 ms，帧结束后自动恢复；2.4G 暂不支持。

退出条件：总开关关闭、App 强退、拔线、睡眠和坏包时都恢复普通数字输入、触发键原始行为、原厂 RGB 与原厂侧灯。

### 阶段 5：双路径迁移

> 进度：已实现 Native Shim 活跃时旧 Codex Hook 让出状态所有权；UI 可显式启动/停止，默认关闭。stable-v7 走 v1 聚合状态；enhanced USB 通过能力协商走完整 v2，enhanced 蓝牙走带序号、CRC-8 和固件 ACK 的紧凑 v2 帧。

- 默认优先 Micro；
- Micro 活跃时禁用 Codex Hook 写入，避免同一任务双重计数；
- Micro 不可用时允许用户显式启用旧 Hook；
- stable-v7 继续使用 v1 聚合灯，enhanced 固件协商成功后使用 v2；
- UI 清楚显示当前 Codex 状态来源和键盘运行模式；
- 从 Hook 切到 Micro 或从 Micro 回退时，原子清理旧来源状态。

退出条件：来源和协议切换不会产生假完成、假等待、永久工作状态或残留逐键灯。

### 阶段 6：移除默认 Hook 依赖

在多个 ChatGPT Desktop 版本和足够长时间实测稳定后：

- 新安装不再修改 `~/.codex/hooks.json`；
- 已安装用户升级时只移除 NuphyBar 自己拥有的 Codex Hook；
- 不触碰用户的其他 Hook；
- 旧 Hook 作为受支持的显式回退保留一个迁移周期；
- 最终是否删除 Hook 代码根据兼容性和回退需求另行决定。

退出条件：未安装 Codex Hook 时，Codex 六槽、任务切换和右侧状态条均稳定；关闭增强能力后仍能作为普通键盘使用。

## 9. 测试矩阵

### 9.1 NuphyBar 回归

- 所有非 Codex Provider 仍能独立安装、卸载和上报状态；
- 多 Provider 聚合优先级不变；
- 完成/错误过期时间不变；
- App 启动、状态文件损坏、通知失败和五秒兜底检查；
- HID 权限、设备接入移除、发送失败重试和唤醒补发；
- Air60 V2 蓝牙输入、Caps Lock、RGB、侧灯和长时间打字稳定性。

### 9.2 Micro 状态源

- 六种官方状态的规范化映射；
- 六槽同时更新、槽位重新分配和完整快照替换；
- 自动审批不产生 `Requires input` 误报；
- 真正等待批准或回复时持续保持 `.waiting`；
- ChatGPT Desktop 重启、退出、升级和崩溃；
- Mac 睡眠唤醒、网络变化和设备断连重连；
- 超长消息、损坏编码、未知方法、重复包、乱序包和截断包；
- Micro 与 Hook 来源切换时的会话清理和状态补发。

### 9.3 增强固件状态机

- `ordinary → syncing → active` 只在合法完整快照后发生；
- 总开关和三个子开关的全部组合；
- 六槽每种状态、selected 脉冲和 unassigned 原厂 RGB 回退；
- error、requiresInput、thinking、complete 的固定抢占顺序；
- 关键提醒期间不播放选择扫光；
- generation 回退、重复包、坏校验和不完整快照；
- disable 送达与丢失两种情况下都恢复普通键盘；
- App 正常退出、强退、崩溃、权限撤销和进程被杀；
- 连接断开、5 秒租约到期、Mac 睡眠与唤醒；
- 关闭后 `1–6`、自定义触发键及其组合、VIA、RGB、侧灯、电量与 Caps Lock 全部恢复原行为。

### 9.4 安全与性能

- 固定消息长度和槽位数量上限；
- 协议解析不在主线程执行；
- 坏包不能导致 App 崩溃或键盘状态卡死；
- 不记录任务内容、提示词或回复正文；
- 永远不发送 Approve、Decline、Send、语音、技能或通用 Command Key；
- 只有“任务切换”子开关开启且状态机为 active 时，才允许发送 Agent Key 1–6；
- Micro 不可用时，其他 Agent 和键盘功能继续正常工作。

## 10. 明确不做的事情

- 不为了此次迁移重写 Air60 V2 完整固件；
- 不默认替换 stable-v7；
- 不改变数字键 `1–6` 的普通 keycode；增强模式只覆盖其 RGB；
- 不实现 Push-to-talk、Voice Chat、麦克风或任何语音灯效；
- 不实现技能、常用命令、Fast/Plan、推理强度、导航、旋钮或摇杆快捷键；
- 不实现、代理或自动执行 Approve、Decline、Send 等授权或提交操作；
- 不从日志、SQLite、辅助功能或屏幕内容反向推断任务状态；
- 不把社区逆向结果表述为 OpenAI 官方协议；
- 不在没有独立评审时发布冒用第三方设备身份的构建；
- 不自动进入 DFU，也不自动刷写任何固件。

## 11. 主要风险

| 风险 | 影响 | 缓解 |
|---|---|---|
| 没有公开的第三方状态 API | App 内接入可能不可行 | 阶段 1 先做证据实验，失败时停止或单独评审硬件桥 |
| Desktop 私有协议变化 | 更新后 Codex 状态失效 | 协议版本隔离、完整重握手、录制回放、明确降级 |
| 设备身份与分发边界 | 无法公开发布兼容实现 | 不冒充官方设备，发布前做许可、商标和身份审查 |
| Micro 与 Hook 同时写入 | 重复会话和错误灯光 | 单一来源控制器，切换时原子清理并应用完整快照 |
| Micro 与其他 Agent 状态竞争 | 一个来源覆盖另一个来源 | 全部规范化为现有 `AgentEvent`，只使用现有聚合器 |
| 状态源断连后残留 | 永久工作灯或等待灯 | 连接世代、超时、断连清理和重连全量同步 |
| disable 或 App 退出未恢复 | 键盘无法回到普通模式 | 固件本地租约、原子清理、disable 确认和强退测试 |
| 数字键灯覆盖原厂 RGB | 关闭后仍残留颜色 | 只在 active 覆盖；ordinary 每帧完全交还官方 RGB 路径 |
| Agent Key 误触 | 意外切换或创建任务 | 独立子开关、明确的自定义触发键、冲突检查、ordinary 时不拦截 |

## 12. 首个可执行里程碑

第一轮不改 stable-v7，也不删除 Codex Hook。只交付一个“Micro 只读接入可行性包”：

1. 官方已确认能力与未公开接口清单；
2. 隔离实验工具和可复现步骤；
3. 六种状态与多槽更新的原始记录；
4. App 内接收状态的可行性结论；
5. 身份、分发和兼容风险结论；
6. 若可行，输出最小 `CodexMicroSource`、Lighting Protocol v2 接口和测试夹具；
7. 若不可行，说明阻塞点，再单独决定是否启动硬件兼容桥研究。

首个里程碑的成功标准不是“ChatGPT 出现 Codex Micro 设置页”，而是证明 NuphyBar 可以在不依赖 Codex Hook、不发送授权动作的前提下，可靠取得六槽原生状态，并证明任意连接故障或功能关闭都会回到普通键盘模式。
