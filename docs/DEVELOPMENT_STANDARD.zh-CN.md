# NuphyMicro 开发规范

本文是 NuphyMicro App、Agent 接入、HID 传输和键盘固件改动的统一开发规范。
协议细节见 [`AGENT_WIRE_PROTOCOL.zh-CN.md`](AGENT_WIRE_PROTOCOL.zh-CN.md)，实机问题与诊断方法见
[`AIR60_V2_AGENT_LIGHT_ENGINEERING_NOTES.zh-CN.md`](archive/AIR60_V2_AGENT_LIGHT_ENGINEERING_NOTES.zh-CN.md)。
可观测性、诊断回传和自动归因必须遵守
[`OBSERVABILITY_AND_DIAGNOSTICS.zh-CN.md`](OBSERVABILITY_AND_DIAGNOSTICS.zh-CN.md)。

本文中的“必须”“禁止”是合入门槛，“应”表示除非变更说明给出充分理由，否则必须遵守。

## 1. 适用范围与完成定义

适用于以下改动：

- `Sources/` 中的状态聚合、Agent 接入、App、HID 和协议实现；
- `Tests/` 中的 Swift 测试；
- `firmware/air60-v2/` 的官方二进制最小补丁路线；
- `firmware/air60-v2-enhanced/` 的 QMK 源码构建路线；
- 协议、构建、刷写、发布和实机验证文档。

一项改动只有同时满足以下条件才算完成：

1. 行为边界清楚，source of truth 唯一；
2. 自动测试覆盖正常路径、失败路径和恢复路径；
3. 受影响的 App 或固件能够完整构建；
4. 文档与实际代码、时序、usage、哈希一致；
5. 涉及硬件行为时完成对应实机矩阵，或明确标记“仅构建验证、尚未实机验证”；
6. 没有把生成物、用户配置、设备转储或敏感日志误提交进仓库。

## 2. 架构边界

### 2.1 单一权威状态

- Agent 生命周期文件是普通 Agent 聚合状态的持久权威；macOS 通知只负责唤醒。
- Codex Micro snapshot 是该来源的六槽/selected 权威；每个 Provider 的来源选择由聚合器决定，物理十键布局独立映射，不能凭 UI 反推设备状态。
- Codex Micro 重建映射时的 live 六槽全空窗口不是 release；在已有 assigned snapshot 时必须保留上一份状态。部分 `unassigned` 与 source 的 `nil` 断开仍是权威清除边界。
- USB enhanced 路径仅以协商后已接受的 Lighting Protocol v3 snapshot 为权威；v3 的物理十键与 sparse managed mask 定义见 [`LIGHTING_PROTOCOL_V3.zh-CN.md`](LIGHTING_PROTOCOL_V3.zh-CN.md)。
- Bluetooth enhanced 仅运行 V3；协商后的 v3 以完整物理十键 packet（含 managedMask、generation、features）的原子提交为权威，见 [BLE v3](BLE_TEN_KEY_IMPLEMENTATION.zh-CN.md) 和 [响应性修订](BLE_RESPONSIVE_V3.zh-CN.md)。bit 3 profile 区分绑定 generation 与状态 revision，增量提交后仍以完整 canonical packet 为权威。
- 输入接管必须直接读取已提交的协议状态，禁止读取 RGB 渲染缓存、UI 展示值或 legacy 状态的副作用。

任何新增缓存必须说明：写入者、失效条件、重连后的初值以及与权威状态不一致时的处理方式。

### 2.2 职责分离

| 层 | 负责 | 禁止承担 |
| --- | --- | --- |
| Agent integration | 把外部生命周期事件映射成粗粒度状态 | 直接控制键盘或写动画帧 |
| AgentLightCore | 状态模型、聚合、协议纯逻辑 | 依赖 App UI 或具体 HID 句柄 |
| AgentLightHID | 设备发现、报告编码、发送和连接恢复 | 决定产品业务状态 |
| AgentLightApp | 编排状态源、配置、传输选择与展示 | 把视图状态作为固件 authority |
| Firmware transport | 解码、原子提交、租约与 fail-open | 读取 Agent 内容 |
| Firmware renderer/input | 根据已提交状态渲染和处理受控按键 | 修改协议状态以迎合渲染结果 |

### 2.3 状态优先级

全局展示优先级固定为：

```text
error / requires-input > working > complete > idle / unassigned
```

一个会话完成不能盖住另一个仍在工作或等待的会话。改变优先级属于产品语义变更，必须同时更新 Core 测试、固件聚合测试和用户文档。

## 3. 协议演进规范

### 3.1 先定义语义，再分配 wire 编码

新增状态或控制命令前必须先写清：

- 语义、合法范围和默认值；
- 是否续租 Agent state、是否只续 wire fast polling；
- 丢包、重复、乱序、半包和超时后的行为；
- 与 Caps Lock、legacy protocol 和普通键盘 usage 的关系；
- FULL、SAFE、USB 三条路径是否都需要支持。

不得因为某个 byte 尚未使用就直接占用。编码分配前必须枚举旧编码可生成的完整值域，确认新 marker 不与旧格式相撞。V2/legacy 已退役，应覆盖旧包不能提交、续租或改变 V3 所有权的回归测试。

### 3.2 原子性与恢复

- 多字段配置必须先写 pending state，完整校验后一次性提交。
- snapshot CRC、fragment 顺序或超时失败时，必须保留上一份 active state。
- metadata 不完整时不得开始输入接管；初始化和 release 后 `active_key_count` 必须为 0。
- App 崩溃、断连或 state TTL 到期后必须 fail-open，恢复普通输入和原厂灯效。
- 已协商能力下日常变化优先 delta；初始化、绑定变化与丢包恢复必须发送相应版本的完整快照/校正。终态清除也必须可靠收敛，不能只依赖一次未确认增量。
- heartbeat 只负责续租，不能代替 snapshot；LONG WAKE 只负责恢复接收窗口，不能续租 Agent state。
- 启动、重连、恢复失败仅发现 V3；未协商前零接管，不发送 V2 配置/快照/heartbeat。

### 3.3 BLE/HID 约束

- Caps Lock bit 1 永远属于真实键盘状态，任何协议编码都必须合并而不是覆盖它。
- 未完成 raw capability probe 时 App 必须默认 SAFE 模式。
- 新 input usage 必须在设备 HID descriptor 的 Usage Maximum 内，并确认目标 ANSI 布局不会正常产生该 usage。
- 单个原始 usage 不能独自作为兼容性证明；ACK 必须结合后续结构化 proof。
- 禁止持续传输动画帧；无线链路只传语义状态，动画由固件本地生成。
- 任何轮询加速必须有独立、有限 TTL，并自动回到原厂级低频轮询。

### 3.4 重复值与时间

- 如果下游寄存器只在 raw byte 变化时转发，重复 logical code 必须插入无副作用 spacer 或使用相位编码。
- 所有 deadline 比较必须能正确处理无符号计时器回绕。
- 定时 supervisor 使用单实例长生命周期任务；状态更新不得反复 cancel/restart heartbeat。
- 超时值必须覆盖至少一次预期恢复路径，不能用过短 UI 超时把慢链路误报成不兼容。

## 4. App 与 Swift 代码规范

- 协议编码、状态映射、恢复策略应尽量实现为纯值类型，并放在 Core/HID 层接受单元测试。
- UI 只调用明确的模型方法更新配置；持久化键名、默认值和合法范围必须集中定义。
- 所有存储值在读取时必须 clamp/validate，不能信任旧版本 UserDefaults。
- 连接身份变化必须清理旧 transport 证明与缓存；同设备 responsive v3 软恢复按协议保留有效绑定，不能一律清空。
- 异步发送失败后必须保留可恢复状态；一次临时 HID 错误不得永久停止 supervisor。
- 日志只能记录诊断所需的型号、generation、slot、状态码和协议结果；不得记录提示词、回复、普通按键或敏感配置。
- 新增用户可见字符串必须同时覆盖简体中文和英文，并通过语言覆盖测试。

## 5. 固件代码规范

- QMK/NuPhy 派生源文件保留 `GPL-2.0-or-later` 标识；App 和普通项目文档按 MIT。
- 型号、布局、matrix 坐标、LED index、descriptor 和厂商状态结构都视为型号专属数据，禁止跨型号猜测复用。
- 输入接管应在 `pre_process_record_user` 阶段完成；长按阈值前不得发送普通 key-down。
- 普通键或修饰键按住时不得注入 BLE ACK、电量、诊断或 Agent 合成 key-down；普通键按下前撤销当前合成 usage，松开后从完整帧重发保留的 HELLO/receipt。6KRO 与 NKRO 均须遵守，不能只保留普通 usage 就认为系统连发不受干扰。
- Agent Key 属于交互输入，必须抢占 BLE telemetry/receipt/diagnostic 队列；被中断的控制帧意图必须恢复，不能用降低延迟换取协议证明丢失。
- 只接受 V3 的 boot/generation/sequence 事件，软恢复保留序号水位；旧单 usage 不能作为输入授权。
- 输入状态机至少包含 IDLE、PENDING、SELECTED、PASSTHROUGH，并覆盖断连、租约失效、第二键按下和提前松开。
- 新协议接管期间，legacy 状态不得触发新状态机的 cleanup；每个 timeout/release/fail-open 分支必须按 ownership 审计。
- RGB renderer 只消费状态，不能成为输入接管的 authority。
- 所有数组索引、slot、selected、fragment 和 active count 必须在写状态前校验。
- 诊断日志和 probe 可用于开发固件；发布前必须评估 `CONSOLE_ENABLE` 对尺寸、功耗和行为的影响。

## 6. 变更分级与最低验证

| 变更级别 | 典型范围 | 最低要求 |
| --- | --- | --- |
| A：文档/纯 UI | 文案、无行为布局 | 文档检查链接、命令、差异与中英文一致性；UI 改动再运行相关检查 |
| B：Core/App 状态 | 聚合、配置、任务策略 | `swift test`、`swift build -c release` |
| C：HID/协议 | report、usage、时序、恢复 | B + 编解码/失败恢复测试 + `git diff --check` |
| D：固件行为 | 解码、RGB、输入、lease | C + 固件纯函数测试 + 完整固件构建 |
| E：刷写/发布 | 二进制或支持声明 | D + 实机矩阵 + 哈希 + 恢复路径验证 |

一个提交跨越多个级别时，按最高级别执行。没有实机时可以完成 D，但不得把状态写成“已实机验证”或“正式支持”。

Air60 enhanced V2 的已知脆弱边界和完整实机矩阵见
[`ENHANCED_V2_REGRESSION_GUARDS.zh-CN.md`](ENHANCED_V2_REGRESSION_GUARDS.zh-CN.md)。触及对应代码时，该清单属于最低验收条件，不是可选说明。

### 6.1 可观测性是功能的一部分

- 新增协议状态、event、parser reject、ownership 或 render layer 时，必须同时定义结构化诊断字段。
- App 与固件必须能用相同 canonical state 和 digest 对账，禁止只依赖自然语言日志。
- 涉及灯效归属时，固件必须能说明 owner、layer、effect 和最终计算 RGB。
- 诊断请求不得续租 Agent state，不得改变灯效，不得模拟普通按键，并且必须自动超时。
- 自动归因只能依据同一 capture 的完整证据；证据缺失时必须输出“不足”，禁止给出猜测性结论。

## 7. 标准验证命令

### 7.1 App

```bash
swift test
swift build -c release
```

涉及打包时再运行：

```bash
./script/build_app.sh "$PWD/dist/NuphyMicro.app"
```

分发 DMG 时再运行 `./script/package_release.sh`；它调用 `build_app.sh`，不等同于正式签名或公证。

### 7.2 Air60 V2 stable 二进制补丁路线

```bash
./firmware/air60-v2/test.sh
./firmware/air60-v2/build.sh /path/to/official-v2.1.5.bin
```

必须核对官方基线、输出哈希、补丁区域和 Hook 尺寸；候选构建不得冒充已发布、已实机验证的 stable 版本。

### 7.3 Air60 V2 enhanced QMK 路线

```bash
./firmware/air60-v2-enhanced/test.sh
./firmware/air60-v2-enhanced/build.sh
NUPHYBAR_DIAGNOSTICS=no ./firmware/air60-v2-enhanced/build.sh \
  firmware/upstream/qmk_firmware /tmp/NuphyMicro-Air60-V2-enhanced-no-diagnostics.bin
shasum -a 256 \
  firmware/air60-v2-enhanced/build/NuphyMicro-Air60-V2-enhanced.bin
```

涉及脚本时还应运行：

```bash
bash -n script/*.sh firmware/air60-v2/*.sh firmware/air60-v2-enhanced/*.sh
```

## 8. 实机验证规范

实机验证必须记录：日期、App commit、固件 SHA-256、准确型号/布局、USB/BLE、wire capability、复现步骤和观测结果。

最低矩阵：

1. App 关闭时所有普通按键、Caps Lock、原厂 RGB 正常；
2. working、waiting、error、complete、idle 和 selected 均符合设计；
3. 接管数最小值和最大值下，范围内短按/长按正确，范围外完全普通；
4. 长按期间没有普通 key-down；提前松开只产生一次 tap；
5. 按住时断连、退出 App、租约过期或按下第二键均能 fail-open，且不会卡键；
6. 睡眠唤醒、App 重启、键盘重启和 BLE 重连后能恢复；
7. 连续运行至少一分钟，heartbeat 不被状态更新饿死；
8. SAFE/FULL 声明必须有 raw probe 证据；没有证据时只验证 SAFE；
9. USB 与 BLE 各自修改时分别验证，不能用一条链路替代另一条；
10. 刷写失败时能够使用已准备的官方固件恢复。

理论时序、发送 API 成功、ACK、灯亮和 probe 各自只能证明链路的一部分，不能替代端到端实机结果。

## 9. 文档与产物规范

- README 只描述用户当前能得到的行为，并明确区分 Release、candidate、experimental 和 unsupported。
- 协议常量、usage、TTL、轮询间隔、长按时间、产品范围变化时，必须搜索并同步全部文档。
- 当前候选哈希与测试结果集中在 `VERIFICATION.zh-CN.md`；源码改变后重建并更新当前记录，历史实测哈希保持原值。
- 构建产物文件名必须包含准确型号和轨道，不允许不同型号共享模糊名称。
- 不提交官方恢复固件、用户 VIA 备份、full-flash dump、私有 Agent 配置、系统日志或临时探针输出。
- 新增文件后必须确认被测试 target、构建脚本或文档入口实际引用，避免“仓库里存在但从未编译”。

## 10. 提交与发布要求

- 一个提交应表达一个可验证的行为目标；协议两端和对应测试应放在同一提交，避免中间提交互不兼容。
- commit message 使用 `feat:`、`fix:`、`refactor:`、`test:`、`docs:`、`build:` 等明确前缀。
- 提交说明或 review 摘要至少包含：行为变化、风险、验证命令、实机状态和产物哈希（如有）。
- 刷写永远是独立人工确认节点。即使构建与设备检测都成功，也不得把“修改/构建固件”自动扩展为“刷入固件”。
- 宣布新型号受支持前，必须有型号专属源码/补丁、产物名、恢复基线、自动测试和完整实机记录。
