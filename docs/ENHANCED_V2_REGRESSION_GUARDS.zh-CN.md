# Enhanced V2 回归保护清单

> 2026-09-06：V2/compact/legacy 运行路径已退役。本文六键握手、回退与接管描述只保留为历史证据，
> 当前 App/固件只运行 V3；能力缺失时零接管。普通键隔离、Caps Lock、原子提交与 fail-open 约束仍适用。
> 当前协议见 [BLE V3](BLE_TEN_KEY_IMPLEMENTATION.zh-CN.md) 与 [USB V3](LIGHTING_PROTOCOL_V3.zh-CN.md)。


这些规则针对六键 v2 兼容链路；v3 使用独立 generation/sequence 及绑定证明，不照搬 v2 的去重和恢复条件。
十键新增约束见 [responsive 修订](BLE_RESPONSIVE_V3.zh-CN.md)。

这份文档记录 Air60 V2 enhanced 链路中已经在实机上造成过故障、但很容易在重构时被当作“可以简化”的约束。修改相关代码前必须同时检查 App、HID 编码、固件队列和这里列出的测试。

## 1. 协议与权威

- App 的蓝牙链路以 Agent Wire V2 握手/兼容；仅在合法 HELLO bit 2 后启用十键 v3 候选。没有该能力仍使用六键 v2，不回退 compact 或 legacy。v3 的新增边界见 [BLE 十键实施进度](BLE_TEN_KEY_IMPLEMENTATION.zh-CN.md)。
- diagnostics-off 固件仍必须编译最小控制面：V2 HELLO、configuration receipt、snapshot receipt。关闭诊断只移除 capture、State/Render Proof、counter pages 和 fault injection。
- `IOHIDDeviceSetReport` 成功只证明 macOS 接受写入，不代表固件已经提交。configuration 和 snapshot 必须由匹配的 `kind + CRC16 digest + strictly-newer UInt32 commitSequence` 证明。
- 普通 delta 不逐帧等待 ACK；失败后由带证明的权威 snapshot 恢复。这是当前 V2 的明确边界，不得伪装成完整 sequence/ACK 协议。

## 2. Codex Micro 全空窗口

Codex Micro 在重建“任务—数字键”映射时可能发布一次六槽全部 `unassigned` 的有效快照。旧蓝牙模型没有物理槽释放语义；V2 中 `unassigned` 会立即清灯并放弃该键的长按接管，因此直接转发会表现为整排掉状态。

App 必须遵守以下规则：

- 前一份 live snapshot 至少有一个 assigned 槽，新的 live snapshot 六槽全空：保留前一份快照。
- 部分槽变成 `unassigned`：立即接受，以便任务关闭或换位时清除旧位置。
- replay 快照不使用这项过滤；replay 结束必须能够恢复真实 live 状态。
- source 明确断开并回调 `nil`：立即 release，不能用全空保护阻止 fail-open。

对应实现为 `codexMicroShouldPreserveAssignedSnapshot`，测试为 `codexMicroEmptyRemappingWindowPolicy`。删除保护前必须提供一个不会把重映射窗口当成 release 的新权威信号。

## 3. Commit receipt 队列

BLE 回传带宽低，固件只保留 bounded current + queued receipt，并允许较新值覆盖尚未发送的旧值。App 也必须按语义合并 pending proof：

- 同类 configuration proof 只保留最新一个；snapshot proof 同理。
- snapshot digest 包含协议版本、active-key count、features、brightness、selected、synced 和六槽状态。接受匹配 snapshot receipt 后，它所依赖的旧 configuration proof 也已被证明，必须一并移除。
- 不执行上述合并会出现“快照已成功显示，数秒后旧 proof 超时”，继而错误触发 HELLO/config/snapshot recovery 和 450 ms LONG WAKE。
- RELEASE、TTL expiry、断连和传输失败必须清理旧 proof；普通 Agent Key、ACK、电量和 heartbeat 不得静默丢掉正在发送的 receipt。

对应测试包括 `v2SnapshotReceiptSubsumesConfiguration`、commit sequence wrap-safe 测试，以及固件 diagnostics/control 的 heartbeat、ACK、battery 干扰测试。

## 4. 长按聚焦

- 受控数字键在 500 ms 阈值前不得产生普通数字 key-down；提前松开只发送一次普通 tap。
- Agent Key 是交互输入，优先级高于 HELLO、receipt、ACK、电量和诊断页。固件可以中断低优先级帧，但必须把未完成的 HELLO/receipt 意图恢复到 pending 槽，随后继续发送。
- BLE 报告交错可能制造一次短暂 release 后再次出现同一 usage。App 对同槽 400 ms 内第二个 rising edge 去重，避免一次长按先 focus、随后又 toggle away。
- 400 ms 去重窗口必须小于 500 ms 固件长按阈值；输入 monitor 重建时必须清空 pressed set 和 debounce history。

对应实现为固件 `queue_ble_agent_key`、App `BluetoothAgentKeyDebouncer`，测试为 `Bluetooth Agent Key duplicate edges are suppressed within one long press` 和固件输入状态机测试。

## 5. 亮度与接管范围

- 蓝牙 V2 使用用户持久亮度，不能直接采用 Codex 短暂 auto-dim 的 0%，否则六个受控键会看似掉状态。
- USB 在存在可见任务时对 0% 做可见性保护；没有活动任务时允许真实 0%。这两个 transport 的入口刻意不同，不能为了“统一逻辑”直接合并。
- `unassigned` 表示物理槽不受控，恢复原厂输入和灯效；`idle` 表示槽仍受控但当前空闲。两者不可合并。
- 任务 complete/error 是持久状态，直到状态变更、任务换位、明确 release、断连或 TTL expiry；不能恢复为一秒钟事件灯效。

## 6. Heartbeat、恢复和轮询

- heartbeat supervisor 是可重启的单实例长生命周期任务。状态更新不能反复 cancel 它，否则会饿死 heartbeat 并导致固件 TTL fail-open。
- v2 heartbeat 为 3 秒，固件 fast-poll TTL 为 6 秒，host warm confidence 为 5 秒。成功 V2 流量续 warm，健康 heartbeat 不应每轮触发 450 ms LONG WAKE。
- 只有 proof timeout、真实传输失败、重连或唤醒后的失效状态才重播 HELLO/config/snapshot。健康周期不能主动重复 recovery。
- HID recovering 是可恢复中间态，不等于用户禁用或 source 断开；supervisor 必须存活并等待 ready 回放。

## 7. 最低回归验证

相关改动至少执行：

```bash
swift test
./firmware/air60-v2-enhanced/test.sh
git diff --check
```

涉及固件队列、输入或 build-time diagnostics 时，必须同时构建 diagnostics-off/on 两份固件。实机检查至少覆盖：启动接管、持续 60 秒不掉状态、complete 后换位、部分槽清除、全空重映射窗口、连续两次长按聚焦、诊断帧/电量/heartbeat 干扰下的长按延迟、App 退出和 TTL fail-open。

## 8. BLE 普通键长按连发

BLE ACK、电量和协议回执借用键盘 usage 0x87..0xA4。即使报告仍含有普通键，
额外的合成 key-down 也可能干扰主机的连发；不能把“未调用 clear_keyboard”视为保护。

- 普通按键按下前释放当前合成 usage/chord，保留被打断的 HELLO/receipt 意图。
- 普通键或修饰键按住时暂停所有额外合成 key-down；6KRO/NKRO 都必须检查。
- 多键同时按住时，释放其中一个键不能恢复回传。
- 松开后从完整帧重发 HELLO/receipt，不能续发已超过主机解析超时的半帧；ACK/电量和普通提示按有界 pending 槽合并。
- 协议接收、TTL 与 fail-open 继续运行；真实断连/release 仍清理旧队列。

`test.sh` 中的 `test_ble_input.py` 提取生产 keymap 的完整队列及 pre-process 函数，
在模拟 QMK report/时钟上分别编译 diagnostics on/off；覆盖方向键、退格、Delete 连续
60 秒期间的 ACK/电量干扰、回执重发、多键、NKRO、chord 抢占、队列取消和计时器回绕。
完整 QMK 构建负责校验真实 QMK 头文件及整份翻译单元。

实机仍需：BLE 下上述键各长按至少 60 秒（包括 Shift+方向键），期间发生任务状态更新、
heartbeat 和电量回传；松开后确认任务接管/回执恢复，再验证 App 退出、TTL 与重连。
此项目前为自动测试/构建候选，尚未确认消除用户键盘上的故障。
