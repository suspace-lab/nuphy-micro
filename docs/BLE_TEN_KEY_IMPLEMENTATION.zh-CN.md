# BLE 十键实施进度

## 当前：事件编解码基础，未启用运行链路

USB 十键已见 [Lighting v3](LIGHTING_PROTOCOL_V3.zh-CN.md)。本轮增加 Swift/C 共用的
framed Agent Key 编解码与主机接受策略；固件尚不发送该帧，App 显式忽略该类型。
不增加 HELLO 能力声明，不改变生产 BLE v2 六键行为，也不表示 BLE 十键已可用。

## 编码分配与事件语义

现有 raw usage 分配：`0x87...0x8C` 为六键事件，`0x8D...0x96` 为电量 digits，
`0x97...0x9B` 为 ACK，`0x9C` 为 key-path probe，`0x9D...0xA4` 为帧符号。
禁止用 `0x87 + keyIndex` 表示第 7～10 键；descriptor 无需扩展。

复用 schema 1 控制帧，同步符号 `7,0,7,0`；既有 type 1...6 含义不变，新增
type 7 `agentKeyV3`。nonce 固定 0，payload 固定 9 bytes，多字节小端：

| payload offset | 内容 |
| --- | --- |
| 0 | key，0...9（键帽 1...9、0） |
| 1...4 | 已提交 snapshot generation，UInt32 |
| 5...6 | 全键共享 eventSequence，UInt16；每次真实长按事件递增，重发不递增 |
| 7...8 | firmwareBootID，UInt16 |

外帧 CRC8 覆盖 schema/type/length/nonce/payload，poly `0x07`、initial 0。
每字节使用既有三个 3-bit symbol，共 46 symbols；每个 usage 后有 release gap。
不得与其他 framed response 交织 payload。按当前控制符号的 40ms hold + 15ms gap
估算，仅完整帧回传就约需 2.5 秒（还不含 500ms 长按和排队），不适合直接作为正式
交互延迟。此版本是完整关联字段的参考 codec，接线前必须评估紧凑事件承载/更快符号时序，
不能为提速删除映射关联与去重约束；时序仍须实机验证。

Swift/C 共享完整 byte golden vector（不含同步符号）：

```text
01 07 09 00 09 78 56 34 12 FE FF CD AB 5F
```

输入接受必须同时满足：已协商 BLE v3、task switching 开启、存在当前已证明且仍有效的
snapshot、boot 和 generation 匹配、该键 managed 且非 unassigned。seq 相对上一已接受
事件的无符号距离须为 `1...32767`；重复、旧值和恰好半圈拒绝。拒绝不得推进水位。
该过滤器仅防意外重放，不是密码学认证。调用方必须在断连或经验证的重启后重建过滤器，
snapshot 换代不重建；租约失效或等待新 snapshot proof 时传入 nil。

事件不提交灯效、不续租、不改变 generation。CRC 错误、半包、普通键中断、超时沿用
已有 framed decoder 的 fail-closed 行为。BLE v2 继续使用原六键 usage 与 400ms 去重。

## 后续接线顺序

1. 定义紧凑十键下行 snapshot/heartbeat/release，含稀疏 mask、generation、CRC 与
   canonical digest；计算 SAFE 最坏发送时长，据此确定分片超时与租约，不能直接套用 USB 时序。
2. 实现固件原子提交、输入/渲染 ownership、有效期与断连释放；维持旧 v2 路径独立。
3. 接入生产及诊断构建的 snapshot receipt、能力协商和事件高优先队列。低优先帧若被中断，
   须恢复其发送意图并明确重新同步边界；事件记录有界，禁止无界排队。
4. App 仅在能力确认后使用十键，并以 receipt 证明当前映射；接入本轮过滤器、恢复和 UI 状态。
5. 两端自动测试、完整固件构建后，再经独立授权刷写并验证 SAFE/FULL、Caps Lock、
   长按延迟、换位、重连、TTL、电量与诊断抢占矩阵。

本阶段没有刷写或实机验证。

## 2026-09-04 构建验证

- `swift test`：267 项通过（其中十键往返测试包含 10 组参数）。
- `swift build -c release`：通过。
- `firmware/air60-v2-enhanced/test.sh`：协议 v2/v3、诊断与控制面 on/off 通过。
- QMK diagnostics off/on 完整构建通过，固定上游构建后工作区干净。
- `git diff --check`：通过。未打包替换正在运行的 App，未刷写键盘。

产物位于忽略的 `firmware/air60-v2-enhanced/build/`，仅用于构建验证：

| 文件 | 字节数 | source build ID | SHA-256 |
| --- | --- | --- | --- |
| `NuphyMicro-Air60-V2-enhanced-ble-event-codec.bin` | 74464 | `13bc34fa` | `04e7395941b1f27207c1455d4c2b5bfd484411442bca3ebe2849b4bab6020888` |
| `NuphyMicro-Air60-V2-enhanced-ble-event-codec-diagnostics.bin` | 84416 | `5a0bed4e` | `52899a33adcbb9f937f5428b9d1e00694cee16cfec8b47cb5131d4553e8101e4` |
