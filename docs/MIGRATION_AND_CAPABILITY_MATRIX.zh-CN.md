# NuphyMicro 架构与能力矩阵

工作树基线：2026-09-06。NuphyMicro 从 NuphyBar 迁移而来，保留其协议、HID、shim 与测试基础。
当前已经接入多状态源与十键模型，不再以最初的 Codex-only / Huginn 方案描述产品。

## 当前能力

| 能力 | 当前实现与边界 |
| --- | --- |
| App | macOS 14+，Swift 6.1，bundle `com.qiaosu.NuphyMicro` |
| 状态来源 | Codex Micro、Native Hooks、可选外部 CCAM / CodeIsland；不内嵌 Huginn、Python 或监控服务 |
| 来源优先级 | 每个 Agent 采用最高优先级可用来源的整组任务；低优先级缓存保留，断连/过期回退，恢复切回 |
| Hook 安装与任务消费 | 安装器支持七种 Agent；当前统一任务聚合与逐键分配支持 Codex、Claude Code，不能把安装器数量当作任务显示支持数 |
| 原生槽与物理键 | Codex Micro 六槽保持原生 selection 身份；PhysicalAgentKeySnapshot 表示十键，二者不共用容量常量 |
| 布局 | AgentKeyLayoutStore 保存逐键 Provider；新配置默认 Codex 6 / Claude 4，旧配置不自动扩大接管 |
| 分配 | SlotAllocationEngine 支持固定/共享/混合规则与 sticky；改规则后不保留非法旧键，满额任务显示溢出 |
| USB | 仅接受 20-byte Lighting v3 十键能力；缺失或不匹配则不可用 |
| BLE 基础 v3 | HELLO schema 1 bit 2：十键完整快照、20 秒租约、digest receipt、13-report 事件 |
| BLE responsive v3 | bit 2+3：绑定 generation 与状态 revision 分离、单键 delta、完整状态校正、六报告快速事件 |
| 协议边界 | 只运行 V3；启动/重连等待 V3 HELLO，旧 V2/compact/legacy 包不能接管、续租或释放 V3 |
| 任务操作 | Micro 按有效绑定选槽；非 Micro 来源可凭宿主/TTY 定位窗口，未知宿主仍只读，不能发送到任意 Codex 槽 |
| 恢复 | heartbeat 与状态证明分离；同设备 HID 软恢复保留有效映射；换设备、release、TTL 按协议失效 |
| 诊断 | legacy 六槽 State/Render/counters 保留；新能力支持 USB/BLE 十键只读 proof 与 JSON 导出；当前 UI 不提供完整旧诊断工作台 |
| UI | 键盘、来源、设置顶层导航；点键看详情，进入分配后可连续编辑，支持完成/撤销/Esc |

十键 USB/BLE 和 responsive 修订仍是构建验证候选，尚未实机验收。
当前只有 Air60 V2 ANSI 的型号专属 enhanced 实现；不宣称 2.4G 或其他型号支持。

## 代码入口

| 层 | 文件 / 目录 |
| --- | --- |
| Source 与优先级 | `Sources/AgentLightCore/MonitorRegistry.swift`、`AgentStateAggregator.swift` |
| Native Hooks | `Sources/AgentLightApp/Services/NativeHookMonitor.swift`、`Sources/NuphyHookBridge` |
| Micro bridge | `Sources/AgentLightApp/Services/CodexMicroNativeShimController.swift`、`CodexMicroShimDeviceServer.swift` |
| 布局与分配 | `Sources/AgentLightCore/UnifiedAgentModels.swift`、`PhysicalAgentKeySnapshot.swift` |
| USB / BLE 纯编码 | `Sources/AgentLightCore/LightingProtocolV3.swift`、`Sources/AgentLightHID/AgentWireV3Protocol.swift` |
| 快速事件 | `Sources/AgentLightHID/BluetoothFastAgentKeyCodec.swift` |
| 交付与绑定证明 | `Sources/AgentLightApp/Services/BluetoothV3DeliveryState.swift`、`Stores/AppModel.swift` |
| 固件 | `firmware/air60-v2-enhanced/src`、`keymap/nuphybar_enhanced.c` |

## 保留的迁移边界

- `Sources/AgentLight*` 模块名不等同于旧产品名称，避免无目的改名破坏构建。
- `~/Library/Application Support/AgentLight/transmission.lock` 故意与旧 NuphyBar 共用，防止跨进程报告交错。
- replay/shim 日志位于 `~/Library/Application Support/NuphyMicro`；当前运行链路不依赖旧 `AgentLight/state.json`。
- Native Shim 是随上游内部实现变化的兼容层，不是稳定公开 API。只在用户启动时重启 Desktop。
- stable 二进制补丁与 enhanced QMK 是独立轨道，不可互换镜像或支持声明。

来源细节见 [Monitoring Sources](MONITORING_SOURCES.zh-CN.md)，协议与验证入口见 [文档索引](README.md)。
