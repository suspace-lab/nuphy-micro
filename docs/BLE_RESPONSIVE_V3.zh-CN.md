# BLE v3 响应性修订（2026-09-05 候选）

本修订将绑定生命周期、状态同步、按键回传和诊断查询分别定义。HELLO capability bit 2
仍表示原始十键 v3，新增 bit 3 表示本修订；只有 schema 1 且同时声明 bit 2/3 才启用。
不支持 V3 的设备保持普通键盘；基础 V3 仍使用完整快照和 13-report 事件。
候选已通过构建和自动测试，尚未刷写或实机验证。

## 握手恢复修正

2026-09-06：删除启动默认 V2、能力到达后升级 V3、恢复失败回退 V2 的运行路径。
新固件使用 V3 HELLO `[126,112]`。App 首次使用该入口，未收到能力回复时交替查询
旧候选固件的只读 HELLO `[126,113]`，以兼容已具备 V3 能力的连发保护固件；该查询不发送
V2 状态、不启用六键接管。两种入口的回复都必须明确包含 V3 capability，否则设备仍不可用。
等待能力期间不发六键状态；HELLO 不续状态租约。新固件继续拒绝旧 V2 状态与控制，不能修改 V3 权威。

## 绑定与状态

- BLE responsive 模式下，snapshot.generation 是绑定版本：task ID→物理键、managed mask、
  任务切换权限变化才递增。状态、selected、灯光开关和亮度使用独立 UInt16 revision。
- revision 使用半圈比较；距离 1…32767 才是新值。119 完整快照建立绑定，revision=0。
- 状态提交证明与绑定路由证明分别保存。同一绑定的旧状态回执可证明绑定和链路，不能将新状态标为同步。
  正常状态更新不撤销仍有效的按键授权，也不取消同一绑定上的长按。
- 增量必须匹配当前 active 状态的 canonical digest；错误、旧值、半包均不提交、不续租。
  完整校正不依赖增量基准，可以恢复缓存中同一绑定的过期状态；显式 release 清除缓存，校正不能复活它。
- 当前状态持续 20 秒未获证明时发送完整校正，即使旧状态 heartbeat 仍正常，也不会无限掩盖丢失的增量。
  持续链路静默仍会升级到重新协商。
- 同设备 HID 恢复保留绑定、delivery 与事件序号水位。HELLO 仅允许后续完整绑定替换，
  不立即清除固件当前有效状态；boot/build 或能力变化废弃 App 的旧会话。旧 V2 配置/快照不能接管。
- 改绑、取消接管、断连和 TTL 仍立即 fail-open。无 V3 能力时保留软件中的逐键绑定，
  设备零接管，不发送任何六键状态。

## 下行扩展

沿用 `[126, header, 六位低位优先分片…, 120]`，FULL 保留重复电平 spacer 127。
多字节整数使用 little-endian，CRC8 覆盖 header 和 CRC 前的 payload。

| header | 含 CRC 的 payload | logical 数 |
| --- | --- | --- |
| 119 | 原始 20-byte canonical binding snapshot | 30 |
| 123 | baseDigest16、revision16、key低4/state高4、CRC8 | 11 |
| 124 | bindingGeneration32、revision16、十键 packedState32、selected8、features/brightness8、CRC8 | 21 |
| 125 | nonce8、key8、CRC8 | 7 |

123 用于单键状态变化；多键、selected 或灯光设置变化使用 124。124 保留缓存中的 managedMask，
不允许改变 taskSwitching；绑定变化必须走新 generation 的 119。121 heartbeat、122 disable 保持原格式。
125 的 key=63 是快速事件 opt-in，key=0…9 是只读诊断查询；查询不计作状态提交、不续租。

## 按键回传

保留完整 10-byte key/generation32/sequence16/boot16/CRC8 负载。快速事件使用 START 加五个数据报告，
从既有保留 usages 0x87…0xA4 中选六个，组合秩每报告承载 19 bit，最后一片仅四个有效 bit。
START 是 `[0x9D,0x9E,0xA1,0xA3,0xA4]`。解码只在协商后启用；顺序、CRC、padding、
超时、重复 held report 和普通输入中断都在解码器校验，不把数据报告误认为旧按键或电量。

报告 hold=40ms、gap=15ms，独立传输最后数据报告需 275ms。物理按下后 225ms 开始预发前缀，
最后含 CRC 的报告必须等长按达到 500ms 才发送。短按、映射失效或普通输入中断取消前缀，
不能形成有效事件。正常调度下回传可与长按等待重叠；启动较晚或无线调度延迟仍会增加耗时。

main 的普通长按是阈值到达后直接发一个 usage；旧文档所列 46-symbol 是诊断事件，
不能用它作为普通交互延迟的基线，也不能据此声称 13-chord 提升 72%。

## 只读 State/Render 证据

新 BLE type 8 和 USB request kind 7 返回 28 bytes：canonical packet20、revision16、active8、
key8、RGB3、owner8。USB capability byte 21 声明该可选诊断能力；BLE 使用 HELLO 诊断能力。
App 支持 60 秒捕获会话，查询不暂停正常下发；以 nonce 与 boot/build 核对响应，导出 expected/actual
packet、完整响应帧、时间和版本。工厂 RGB 未被观测时记录 unknown，不把它当黑色。
旧 schema 的六槽 mirror 仍不能作为十键完整证据。关闭诊断构建保留状态同步和快速事件，不提供诊断采样。

## 编码预算与验证

下表来自同一十键样例：generation=7、mask=0x205、selected=9、亮度11、单键 thinking→complete。
包含帧内重复 spacer；是编码等待预算，不是硬件测得的端到端延迟。

| 状态下行 | FULL8Bit | SAFE5Bit |
| --- | --- | --- |
| 单键增量 | 14 writes × 30ms = 420ms | 55 × 60ms = 3.3s |
| 完整状态校正 | 27 × 30ms = 810ms | 105 × 60ms = 6.3s |
| 建立完整绑定 | 36 × 30ms = 1080ms | 150 × 60ms = 9s |

FULL 单键增量基础 330ms，实际由数据重复 spacer 决定；它仍长于 main 六键 delta 的基础 120ms，
因为保留了基准校验、独立 revision 和 CRC。冷链路另有 450ms wake + 50ms guard，
排队和无线调度另计。键盘收到完整有效帧即可更新，回执传输不计入亮灯等待。

测试结果、两种 QMK 配置的候选 build ID 与 SHA-256 统一见 [验证记录](VERIFICATION.zh-CN.md)。

仍需实机验证 FULL/SAFE、USB/BLE、1/0 键、普通输入并发、短按/长按、睡眠/重连和持续状态变化，
尤其是六键组合报告在 NRF 转发中的完整性与实际延迟。
