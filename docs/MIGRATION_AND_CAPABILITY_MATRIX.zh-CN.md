# NuphyBar → NuphyMicro 迁移与能力对照

更新时间：2026-08-30

## 迁移边界

`../nuphybar` 是只读母体。本次迁移从它的当前 dirty 工作树复制，而不是
只从 `HEAD` checkout，因此包含了当时尚未提交的 Agent Wire v2、BLE ACK/
重连、enhanced 固件、诊断和测试 fixture。源仓库没有被清理、提交或修改。

迁移规则是“优先复制，其次修改，确有必要才重写”:

- 协议、状态机、HID、固件和诊断代码尽量原样保留，避免破坏已经验证的
  时序和字节布局；
- 运行入口、资源路径、bundle、日志和最小 UI 改为 NuphyMicro；
- 旧的多 Agent Hook 代码作为兼容测试材料保留，但不再由新 App 实例化；
- Huginn 只先建立状态源接口，不让未验证的 sidecar 阻塞 Codex Micro。

## 能力对照

| 能力 | 母体实现 | NuphyMicro 实现 | 状态 |
|---|---|---|---|
| 产品/Bundle | NuphyBar / 旧 bundle | `Nuphy Micro` / `com.qiaosu.NuphyMicro` | 已迁移 |
| Codex Micro Native Shim | `CodexMicroNativeShimController` | 同一控制器；socket、env、日志改为 NuphyMicro 命名 | 已迁移 |
| 原生六槽状态 | `CodexMicroState`、`CodexMicroSource` | 原样保留并接入最小 Codex-only UI/AppModel | 已迁移 |
| 六态灯光 | `CodexMicroSlotState`、Lighting v2 | 原样保留：idle/thinking/complete/requiresInput/error/unassigned | 已迁移 |
| selected 槽 | Micro community/native decoder | 原样保留，快照和 BLE/USB v2 均带 selected | 已迁移 |
| 物理键任务选择 | Air60 enhanced Agent Key + shim `sendAgentKey` | AppModel 只接受当前 generation/transport 的合法 slot，并调用 Micro shim | 已迁移 |
| USB enhanced | `LightingPacketV2` + `EnhancedNuPhyHIDTransport` | 原样迁移；所有 Raw HID 写入增加共享 transmission lease | 已迁移 |
| Bluetooth enhanced | Agent Wire v2 + compact compatibility codec | 原样迁移；V2 production、ACK、commit proof、battery telemetry 保留 | 已迁移 |
| ACK/心跳 | AppModel + enhanced firmware | 原样迁移并保留 USB/BLE 独立 cadence 和恢复策略 | 已迁移 |
| 重连/睡眠恢复 | `NuPhyHIDTransport`/AppModel | 原样迁移；ready 后回放最新权威快照 | 已迁移 |
| disable/退出释放 | AppModel + firmware lease | `applicationWillTerminate` 调用 disable/release，firmware lease 仍 fail-open | 已迁移 |
| fail-open | malformed/timeout/disconnect paths | 原样迁移；输入和灯光超时后回到 NuPhy 普通逻辑 | 已迁移 |
| 传输互斥 | `AgentLightTransmissionLock` | 保留旧路径名以兼容旧 App；USB enhanced 也纳入锁 | 已迁移 |
| replay fixture | Codex Micro fixture store | 改存到 `~/Library/Application Support/NuphyMicro` | 已迁移 |
| 固件协议/测试 | dirty enhanced keymap/src/tests | 原样复制到 `firmware/air60-v2-enhanced` | 已迁移 |
| 统一会话模型 | 计划中的新边界 | `UnifiedAgentSession`、`AgentStateSource` | 已建立 |
| 固定/共享/混合分配 | 计划中的新边界 | `SlotAllocationEngine`，含 sticky、优先级、溢出统计 | 已建立并测试 |
| 十键 UI | 计划外观预留 | UI 预览可展示 1–0，但运行时 active key/wire/firmware 仍最多 6 | 预留，不是协议能力 |
| Huginn sidecar | 计划目标 | `HuginnStateSource` 内存骨架；没有 Python、uv、网络或 helper | 延后 |
| Claude/其他 Agent | 旧 App 自建 Hook/installer | 不启动、不安装、不轮询；旧代码仅兼容保留 | 延后/禁用 |
| 旧 Agent state file | `AgentStateFile` + Darwin notification | 新运行路径不读、不写、不观察 | 已切断运行依赖 |
| 诊断 UI | 旧 App 的大型诊断界面 | 诊断协议/fixture/代码保留；首版 UI 不阻塞 Codex 操作 | 后置 |

## 关键文件

### Codex Micro 输入

- `Sources/AgentLightApp/Services/CodexMicroNativeShimController.swift`：
  ChatGPT relaunch、Unix socket server、Native Shim 生命周期、Agent Key。
- `Sources/AgentLightApp/Services/CodexMicroShimDeviceServer.swift`：固定
  64-byte device report、状态和亮度请求。
- `Sources/AgentLightApp/Services/CodexMicroSource.swift`：原生报告解码、
  generation 单调性、完整六槽快照。
- `Sources/AgentLightCore/CodexMicroState.swift` 与
  `CodexMicroCommunityProtocol.swift`：六态和社区消息边界。

### HID 输出与恢复

- `Sources/AgentLightApp/Stores/AppModel.swift`：Codex snapshot → USB/BLE
  传输、selected/Agent Key、ACK、heartbeat、reconnect、disable/release。
- `Sources/AgentLightCore/LightingProtocolV2.swift`：USB 16-byte 原子包。
- `Sources/AgentLightHID/AgentWireV2Protocol.swift`：BLE 六槽 v2 编码。
- `Sources/AgentLightHID/NuPhyHIDTransport.swift`：BLE 输出、输入过滤、
  ACK/电量/Agent Key、重连 backoff。
- `Sources/AgentLightHID/EnhancedNuPhyHIDTransport.swift`：USB Raw HID
  设备识别、ACK 和诊断端点。
- `Sources/AgentLightCore/AgentLightTransmissionLock.swift`：跨进程物理
  报告互斥；路径故意与旧 NuphyBar 共享。

### 新边界

- `Sources/AgentLightCore/UnifiedAgentModels.swift`：统一状态、Codex 投影、
  版本化分配规则、sticky allocator。
- `Sources/AgentLightCore/AgentStateSource.swift`：只产生规范化 session
  snapshot 的 AsyncStream 接口；Huginn 暂以 `BufferedAgentStateSource` 占位。
- `Sources/AgentLightCore/NuphyMicroPaths.swift`：新产品的 replay/log 路径。

## 尚未宣称的能力

本轮没有把计划中尚未验证的 Huginn API、standalone Python runtime、SSE
重连、token 轮换、第三方 sidecar 签名或 Hook ownership 迁移伪装成已完成。
这些能力会在兼容性 spike 后另行接入，并且不能改变 Codex Micro 的首选
来源和六槽 wire。

