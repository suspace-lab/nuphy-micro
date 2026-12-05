# BLE 十键运行链路（候选）

本文记录原始 bit 2 profile。2026-09-05 新增 bit 3 响应性修订，当前实现的增量、绑定证明、
快速事件与只读诊断以 [响应性修订](BLE_RESPONSIVE_V3.zh-CN.md) 为准；下文旧构建记录保留用于追溯。

## 状态与兼容性

已接通 App → BLE 分帧 → 固件原子状态 → 提交回执 → 十键事件路由。USB v3 见
[Lighting Protocol v3](LIGHTING_PROTOCOL_V3.zh-CN.md)。本版本是构建/自动测试验证的候选，
尚未刷写或实机验证，不能将以下协议时序当作实测延迟。

- App 仅用 V3 HELLO `[126,112]` 启动；固件对完整请求排队能力回复，无任务和重连也能发现。
  HELLO 不提交状态、不续状态租约；发现阶段零接管，不先发送六键快照。
- schema 1 HELLO 的第九个 payload byte：bit 0 保留且为 0、bit 1=诊断、bit 2=BLE v3、bit 3=responsive v3。
  diagnostics-on/off 都声明 bit 2。没有第九字节、没有 bit 2 或未知 schema，不发送 v3。
- HID 层独立保存本会话 capability；每个 v3 原始输出符号都校验会话 token。
  即使 App 异步观察到旧 HELLO，也不能把旧帧尾部发往重连后的未协商设备。
  boot/build 改变或能力撤销同样换代 token；重复的同身份 HELLO 不打断发送，撤销后重新
  声明能力也不会复活旧 token。
- v3 断连/恢复后重新握手；无 V3 能力时不可用，不回退 V2/compact/legacy。
- 接收到合法 v3 快照后才改变物理输入/渲染归属；半包期间保留旧状态。
  冷启动及运行中均拒绝旧 V2 HELLO/snapshot/config/heartbeat/release。V3 HELLO 保留有效状态，
  允许下一份完整绑定替换，支持 App 重启；旧协议不能接管。

## 下行：状态、心跳、释放

logical 0...111 的旧状态编码与旧 V2 type 113...118 均不再解码为状态。
112 是 V3 只读 HELLO，126 是 marker，127 是 FULL 重复电平 spacer。
新增 type 119/121/122 仅在 marker 后解释；不能靠“旧 parser 拒绝 header”保证后续
payload 无副作用，所以必须先验证 HELLO，禁止试探性发送。

| 帧 | logical 序列 |
| --- | --- |
| HELLO | 126,112（无 payload，不接管、不续状态租约） |
| snapshot | 126,119 + 27 个 6-bit fragment + 120 |
| heartbeat | 126,121 + 7 个 6-bit fragment + 120 |
| disable | 126,122 + 7 个 6-bit fragment + 120 |

fragment 为 little-endian 位序，值 0...63，末片只有低 4 bit 可用。FULL 相邻同值插入
127，固件忽略 spacer、不消耗 fragment。SAFE 沿用全局 phase 的 5 个物理 symbol 编码。
Caps Lock bit 1 始终合并真实锁灯状态，不作为协议数据。

snapshot 承载完整 20-byte LightingPacketV3，固定 lease=20 秒；managedMask、十个六态、
selected、brightness、features、generation、aggregate 与 CRC8 均原样校验。不另设可分离
metadata，因此稀疏接管与任务状态一起原子提交。

heartbeat/disable 的 compact payload 是 generation UInt32 LE + CRC8；CRC 覆盖
[type,generation 四字节]，poly 0x07、initial 0。固件重建合法控制包后使用同一 v3 状态机。
heartbeat 必须匹配 active generation；到期不能复活，恢复必须使用更新 generation 的 snapshot。
disable 同样使用更新 generation。UInt32 序列比较和 deadline 均允许回绕。

每片间隔超时 1 秒；半包、非法 padding、CRC、状态、selected、顺序/终止错误不提交、不续租。
新 marker 可重新开始帧。20 秒 state lease 与 6 秒 wire fast-poll lease 分离。

### 提交证明

沿用常驻 COMMIT_RECEIPT（诊断开关不影响），kind=9 表示 v3 state proof：
digest 为最近接受的完整 20-byte snapshot 的 CRC16-CCITT（poly 0x1021、initial 0xFFFF）。
每次接受 snapshot 或有效 heartbeat 增加 commitSequence，并以当前 snapshot digest 回传。
控制包不替换 snapshot digest。事件不续租也不改变状态。

App 只接受匹配 kind、digest 和严格更新的 UInt32 commitSequence；不把 SetReport 成功、
电量 ACK 或旧六态投影当成十键 proof。发送新快照立即失效旧 proof；收到证明才显示已同步。
超过 20 秒无有效链路证明，先在下一帧边界重新发完整快照；再次超时则重新进行 V3 HELLO
协商，重新取得 boot/build 和十键能力，避免键盘静默重启后永久沿用旧事件 boot ID。
普通状态更新不重置健康计时，连续更新也会在发送队列边界检查恢复，不能饿死恢复流程。
心跳写入失败立即失效当前 proof，并安排快照恢复；有效回执清零恢复级数。
正常每轮 3 秒 supervisor 后发送 compact heartbeat。
传输任务和 supervisor 独立，状态变化不重启 supervisor；排队更新合并到最新值。
发送失败只在没有更新的 pending 状态时放回失败帧，不覆盖发送期间到达的新映射。

慢速回传可能在下一快照发送期间才完成。App 至多保留最近八次发送的 digest 与发送时间；
20 秒内旧快照的严格更新回执仅证明链路仍有进展，不标记新 generation 已同步、不允许新映射
事件路由。过期、未知 digest 和重复序号不延长健康窗口。这与当前 snapshot 的路由 proof 分开。

固件在 v3 expiry/release/握手/断连时清掉旧回执意图，不允许过期状态的排队回执继续充当证明。
事件抢占的 HELLO/receipt 则保留意图，从完整同步头重发。

共享 snapshot golden vector（20 秒 lease）：

```text
A5 03 01 BF 07 00 00 00 09 04 02 00 00 20 05 02 14 0A 00 DF
CRC16 = B6E0
```

## 上行：低延迟十键事件

旧 raw usage 保持不变：0x87...0x8C 六键、0x8D...0x96 电量、
0x97...0x9B ACK、0x9C probe、0x9D...0xA4 保留帧符号。
新事件只用最后八个 usage，不扩展 descriptor，不发送普通字符。

将这八个 usage 看作 8-bit mask。按整数升序枚举 popcount 为 2...6 的 mask：
rank 0...127 表示七位数据，rank 128 表示 START，其余非法。
同一报告中的 usage 无序、互不重复、最多六个；排列顺序不影响解码。
这与旧单个符号报告明确区分，且相邻报告间有 release gap。

payload 固定 10 bytes：

| offset | 内容 |
| --- | --- |
| 0 | 物理 key 0...9（键帽 1...9、0） |
| 1...4 | snapshot generation UInt32 LE |
| 5...6 | 全键共享 eventSequence UInt16 LE，每次真实长按递增 |
| 7...8 | firmwareBootID UInt16 LE |
| 9 | 前九字节 CRC8，poly 0x07、initial 0 |

START 后按 little-endian 位序发送 12 个七位数据 chord，最后仅低 3 bit 有效。
共 13 个报告，每个 hold=40ms、gap=15ms。收到重复的同一 held report 不重复收片，
release 后才允许下一片；250ms 片间超时、CRC、非法 padding、普通键中断均 fail closed。
缓冲区有界，不把失败片段传给旧 diagnostic decoder。收到完整事件后转换为既有 type 7
内部事件模型，再经过 boot/generation/managed/actionable/proof/序号校验。

共享事件 payload 与 mask golden：

```text
payload: 09 78 56 34 12 FE FF CD AB B8
masks:   8A 0E 78 61 29 2A 4A 89 89 55 5F 6A 0A
```

事件优先级高于 HELLO/receipt/诊断；只保留当前一个 chord 帧，不建立无界交互队列。
普通键按下会中断 chord，防止占用普通键的报告槽；已有普通键按住时不接管新数字键。
断连、模式切换、映射 generation 变化、release/TTL 同样取消剩余 chord。
App 对同一连接维护 UInt16 序号水位，要求距离 1...32767，拒绝重复、旧值及半圈；
映射换代不清水位，断连/经验证的重启才清。此机制防意外重放，不提供密码学认证。

### 时序预算（非实测）

| 路径 | 发送时序预算 |
| --- | --- |
| 旧 46-symbol 诊断事件（非 main 普通长按） | 约 2.5 秒 |
| 新 13-chord 事件 | 最后数据报告约 660ms，释放完成约 700ms；main 普通长按仅发送一个 usage，不能以诊断帧比较提速 |
| v3 snapshot FULL | 30 logical 基础 900ms；含重复 spacer 最多约 1.8 秒 |
| v3 snapshot SAFE | 150 × 60ms = 9 秒 |
| v3 heartbeat/disable SAFE | 50 × 60ms = 3 秒 |

冷链路另加 450ms LONG WAKE + 50ms guard。长按阈值仍为 500ms，不包含在事件回传预算内。
原始 bit 2 profile 使用 latest-wins 全快照而非 delta；SAFE 状态更新较慢，但不再使用六槽投影，
也不以缩短未验证的射频间隔换取数字上的延迟。无线调度/报告组合转发必须实机验收。

## 验证边界

已覆盖：Swift/C golden、十键、稀疏 mask、FULL/SAFE/Caps、CRC/半包/超时、重复、
generation/sequence 回绕、租约过期不能被 heartbeat 复活、旧 v2 RELEASE 隔离、
旧 HELLO 重新接管、能力缺失与 HID token 失效、报告顺序变化及普通输入中断。

旧 schema 1 State/Render capture 不能表达 v3 sparse mask；kind=9 digest 仅为提交证明。
当前修订新增 BLE type 8 / USB kind 7 的只读十键证据，见响应性修订。

上线前需独立授权刷写 Air60 V2 ANSI，验证：SAFE/FULL、短按/长按、0 键、普通键并发、
事件抢占回执恢复、持续运行、换位、断连、Mac/键盘重启、睡眠和 TTL fail-open；
记录实际延迟及官方恢复镜像。当前没有执行刷写。

## 2026-09-04 验证记录

恢复补丁（App/HID，无固件 wire 或源码变更）：`swift test` 275 项通过，
`swift build -c release`、固件 C 回归和 `git diff --check` 通过。
新增覆盖连续状态更新下的超时升级、有效 proof 清零恢复级数、心跳失败、
迟到回执与当前路由 proof 隔离，以及 boot/build 换代、能力撤销后的 token 不复活。
下列固件构建记录仍对应前一阶段的原始二进制；本补丁不改变固件哈希。
仍未刷写或实机验证，v3 State/Render capture 与压缩/delta 下行不在本恢复补丁内。

- `swift test`：272 项通过，包含十键参数化回传、HID 会话 token、FULL/SAFE 与提交证明测试。
- `swift build -c release`：全部产品通过。
- `script/build_app.sh`：Release App、hook bridge 和签名校验通过，产物为 `dist/NuphyMicro.app`。
- `firmware/air60-v2-enhanced/test.sh`：原协议与新增 BLE v3 测试全部通过，新增 transport 测试在诊断 on/off 下各执行一次。
- QMK diagnostics off/on 完整构建通过，固定上游 `f1856912d603800eaca227ae2e1c5c8548fdf261`；构建后上游工作区干净。
- `git diff --check`、测试脚本语法检查通过。未启动替换正在运行的 App，未刷写或实机测量。

以下产物仅保存在忽略的 `firmware/air60-v2-enhanced/build/`：

| 文件 | 字节数 | source build ID | SHA-256 |
| --- | --- | --- | --- |
| `NuphyMicro-Air60-V2-enhanced-ble-v3.bin` | 76004 | `7e0b2699` | `dd46397eaa8a878db772bef0107503a4f3127d6228dfe770d1b8c457c1651e10` |
| `NuphyMicro-Air60-V2-enhanced-ble-v3-diagnostics.bin` | 86056 | `8bdc81ce` | `fd297e95a86da2f1a67f55bb0f454f24d1b256176f95c12d6e2771541399b8b5` |
