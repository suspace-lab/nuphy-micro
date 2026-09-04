# Lighting Protocol v3：USB 十键候选实现

状态：experimental，已接入 App 与 Air60 V2 ANSI enhanced 固件；仅构建/自动测试验证，尚未刷机或实机验证。Bluetooth 生产链路仍为 Agent Wire v2 六槽，本文件不声明 BLE 十键支持。

## 语义与所有权

Codex Micro 仍是六槽上游，不是物理键盘模型。App 将各来源任务分配到十个物理键，键索引 `0...9` 对应键帽 `1...9, 0`。USB v3 直接传输这个物理快照。

- `managedMask` 的低十位分别表示这十个键的配置归属，可稀疏分布，不再要求前缀。
- managed + unassigned 表示已分配给 Agent、但暂时无任务；启用键灯时显示黑色，输入完全普通。
- unmanaged 键保留原厂输入/RGB；其 state 不参与 aggregate，也不能成为 selected。
- 只有 managed、state 非 unassigned 且 taskSwitching 开启时才接管长按。
- 500 ms 前松开产生一次普通 tap；超过阈值发 Agent Key，不发送普通 key-down。长按期间新快照到达会回到普通输入，避免选择已换到此键上的另一个任务。
- slotLights、statusBar、taskSwitching 是独立特性；当前 App 随 slotLights 同时开启 taskSwitching。
- aggregate 优先级：error > requiresInput > thinking > complete > idle > unassigned。

USB v2 与 v3 的最后一份**被接受**的包决定 USB 所有权，另一版本的 active 状态被释放。旧 heartbeat 不能从另一版本夺回所有权。USB/BLE 切换时清除两份 USB 状态。新协议不修改 Caps Lock 或 NRF descriptor。

## 兼容能力协商

继续使用 32 字节 VIA Raw HID，custom channel `0x00`，capability value `0x4F`，lighting value `0x4E`。

能力回复的老前缀保持不变：report `[3...6] = 'N', 'B', 2, 16`。diagnostics metadata 仍位于 `[8...16]`。新增可选扩展：

| Report 字节 | 值 | 含义 |
| --- | --- | --- |
| 17 | `0x33` | v3 扩展标记 |
| 18 | `3` | USB lighting 版本 |
| 19 | `20` | packet 字节数 |
| 20 | `10` | 物理键数 |

四个扩展字段必须全部匹配，新 App 才使用 v3，否则保留 v2 六键。旧 App 忽略扩展，仍可向新固件发送 v2。连接事件携带协商结果，避免 connection/input 两条异步流的顺序影响协议选择。断开或重新 probe 后能力失效。

## 20 字节 packet

packet 位于 Raw HID report `[3...22]`；所有多字节整数均 little-endian。

| Packet 字节 | 内容 |
| --- | --- |
| 0 | magic `0xA5` |
| 1 | version `3` |
| 2 | kind：snapshot=1、heartbeat=2、disable=3、ack=4 |
| 3 | 低四位：enabled/slotLights/statusBar/taskSwitching；高四位：brightness 0...15 |
| 4...7 | UInt32 generation |
| 8 | selected：0...9 或 `0xFF` |
| 9 | aggregate |
| 10...13 | 十个 3-bit state；bit 30...31 必须为 0 |
| 14...15 | managedMask；bit 10...15 必须为 0 |
| 16 | lease 秒数，1...255，App 默认 5 |
| 17 | keyCount，固定 10 |
| 18 | reserved，固定 0 |
| 19 | 对字节 0...18 的 CRC-8，poly `0x07`，initial 0 |

state 编码：unassigned=0、idle=1、thinking=2、complete=3、requiresInput=4、error=5。6/7 非法。snapshot 必须 enabled，aggregate 必须与 managed 状态一致；selected 必须指向 managed 且非 unassigned 的键。

heartbeat/disable/ack 的 flags、states、mask、aggregate 必须为 0，selected 必须为 `0xFF`。brightness 字段在控制包中不使用（Swift 默认 15，固件 ACK 为 0）。keyCount、reserved、lease 与 CRC 仍须合法。

Swift/C 共用 golden vector：generation=7、managed 键 0/2/9、key0=thinking、key9=requiresInput、selected=9、brightness=11、全部 features。

```text
A5 03 01 BF 07 00 00 00 09 04 02 00 00 20 05 02 05 0A 00 16
```

## ACK、输入事件与恢复

v3 ACK 仍放在 report `[3...22]`，kind=4，回显已接受的 generation；电量附加字段位于 `[23]=percent, [24]=charging, [25]=0x42`。v2 电量字段保持 `[19...21]`，不能混用。

USB Agent Key report：`[0]=0xB6, [1]=3, [2]=1, [3]=keyIndex, [4...7]=generation, [31]=CRC8(report[0...30])`。App 对 v2 限制六键、v3 限制十键，且只路由当前 generation 的任务。

- generation 使用 wrap-safe UInt32 序列比较。旧/重复 snapshot、disable 被忽略；heartbeat 必须匹配当前 active generation。
- v3 错误 CRC、非法状态、mask、selected、reserved 或控制 payload 不提交、不续租；上一份完整快照保留到其原有 TTL。Raw HID 的完整 32 字节长度由入口校验。
- disable、链路切换、lease 到期恢复普通键盘。到期后的 heartbeat 不复活旧状态，必须发更高 generation 的完整 snapshot。
- App 单实例 heartbeat 每 2 秒运行；只有匹配 version + generation 的 ACK 才证明同步。尚未收到 snapshot ACK 或上次 proof 已过 5 秒，下一轮发送完整 snapshot；正常时只续租。
- 第 7–10 键变化、managed mask 变化、任务 ID 换位（即使颜色相同）都会触发新快照，不依赖旧六槽投影是否变化。无任务的 managed row 也可同步。

## 当前边界与后续

BLE 分阶段代码与接线边界见 [BLE 十键实施进度](BLE_TEN_KEY_IMPLEMENTATION.zh-CN.md)。

1. BLE 六键原始事件 usage 是 `0x87...0x8C`，电量 digits 是 `0x8D...0x96`。禁止将十键直接编码成 `base + index`。BLE v3 需要新的版本化 snapshot/receipt 和 framed Agent Key，再进行 FULL/SAFE/重连矩阵验证。
2. 现有诊断 schema v1 不能表达 v3 sparse mask；App 在 USB v3 会话关闭该 capture 入口，固件 legacy mirror 不能视为十键完整证明。后续需定义同一 canonical payload/digest 的 state/render proof。
3. 本实现不执行刷写。上线前需按开发规范验证 1/0 键、稀疏 mask、所有状态、短按/长按、换位、退出、断连、TTL、睡眠恢复及持续运行，并记录 App commit、固件 SHA-256 和官方恢复路径。

## 2026-09-04 验证记录

- `swift test`：263 项通过，包括版本/generation ACK、TTL 恢复、Swift/C golden packet 与 BLE 电量 usage 排除。
- `firmware/air60-v2-enhanced/test.sh`：协议 v2/v3、diagnostic、control on/off 全部通过。
- `script/build_app.sh`：Release App 和 hook bridge 构建、签名校验通过。
- QMK 固定基线 `f1856912d603800eaca227ae2e1c5c8548fdf261`；两份完整固件均构建成功，上游工作区构建后已清理。
- 实机状态：**未刷写，未实机验证**。产物仅保存在被忽略的本地 build 目录，不提交二进制。

| 本地产物（`firmware/air60-v2-enhanced/build/`） | 字节数 | source build ID | SHA-256 |
| --- | --- | --- | --- |
| `NuphyMicro-Air60-V2-enhanced-v3.bin` | 74460 | `8731c469` | `1333a39e2acb0f597ce855c4ed9518972eef27a539fa8d50c271d84552607265` |
| `NuphyMicro-Air60-V2-enhanced-v3-diagnostics.bin` | 84416 | `f13216f2` | `7d2610094f868b721547cd47139f90710bb9f0c23e7929516957c0ca12b5cca8` |
