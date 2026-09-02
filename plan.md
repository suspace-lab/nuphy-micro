# NuphyBar 状态源重构与统一数字键灯光计划

## 1. 结论

该方向合理，并且比继续在 NuphyBar 内维护多套 Agent Hook 更容易演进：

- Codex Desktop 使用现有 Codex Micro Native Shim，保留原生六槽状态、选中槽和任务切换能力；
- Claude Code 等其他 Agent 由 App 内置的 Huginn sidecar 负责监控和归一化，NuphyBar 不再实现或维护各 Agent 的监控协议；
- Huginn 与其 Python 运行时、运行依赖一起打进 `.app`，用户不需要另装 Huginn、Python 或 uv；
- 新 App 只负责消费状态、把会话分配到六个物理数字键、控制 enhanced 固件，以及展示连接和分配状态；
- 六个物理键是可配置的槽池，不等同于“永远六个 Codex 槽”。用户可以配置固定分区，也可以让多个来源共享全部六槽。

建议把新 App 定位为“键盘状态渲染器”，而不是新的 Agent 监控器。

## 2. 目标

### 2.1 产品目标

1. 从现有 NuphyBar 中独立出 Codex 增强模式，形成一个可单独安装、运行和打包的 macOS App。
2. 移除 App 自己维护的 Codex、Claude Code、OpenCode、Antigravity、Grok Build、Hermes、OpenClaw 等 Hook 监控和安装逻辑。
3. 保留 Codex Micro 的高保真状态和任务选择能力。
4. 内置并托管一个固定版本的 Huginn，通过它的本地 API 接入 Claude Code 等其他 Agent。
5. 把所有来源统一投影到数字键 `1...6`，支持固定分区、共享池和固定槽混合三种策略。
6. 保持 USB、Bluetooth、心跳、重连、ACK、超时释放和普通键盘 fail-open 行为。

### 2.2 非目标

- 不在 Swift App 中重新实现 Huginn 已有的 Claude/Codex transcript、进程、状态文件或 Hook 解析逻辑。
- Swift App 不自行生成或解析 Agent Hook。默认使用 Huginn 的 watcher/poller；若用户显式启用低延迟模式，只调用内置 Huginn 自己的幂等 Hook 安装/卸载入口，并由 Huginn 对配置所有权负责。
- 不通过 Huginn 控制、发送消息或中断 Agent；首版只读其 roster/status 接口。
- 不在首版支持超过六个键的分页或键盘层切换。
- 不改变 enhanced 固件现有的六槽 wire 容量，除非实现过程中发现协议缺陷。
- 不承诺通过网页中的 `claude.ai` 或 `chatgpt.com` 会话取得状态。

## 3. 目标架构

```text
ChatGPT Desktop
    │
    │ Codex Micro Native Shim
    ▼
CodexMicroStateSource ───────────────┐
                                     │
BundledHuginnSupervisor              │
    │ 启动/健康检查/退出/重启        │
    ▼                                │
bundled Huginn daemon               │
    │ authenticated snapshot + SSE   │
    ▼                                ▼
HuginnStateSource ───────────► UnifiedSessionStore
                                      │
                                      ▼
                               SlotAllocationEngine
                             fixed / shared / hybrid
                                      │
                                      ▼
                               SixKeyLightingSnapshot
                                  │             │
                                  ▼             ▼
                          USB Enhanced HID   Bluetooth HID
                                  │             │
                                  └──────┬──────┘
                                         ▼
                              Air60 V2 enhanced 固件
```

架构硬边界：

- `StateSource` 只产生规范化会话状态，不直接发送 HID；
- `BundledHuginnSupervisor` 只管理 sidecar 生命周期和健康状态，不解释 Agent 状态；
- `SlotAllocationEngine` 只决定“哪个会话占哪个物理键”，不感知 USB/Bluetooth；
- `KeyboardLightingCoordinator` 只接收最终六槽快照，不读取 Agent 或 Huginn 数据；
- UI 通过一个精简的 `AppModel` 组合以上组件，不再承担协议状态机细节。

## 4. 统一状态模型

### 4.1 领域状态

```swift
enum UnifiedAgentState: Sendable, Codable {
    case unassigned
    case idle
    case working
    case complete
    case requiresInput
    case error
}
```

UI 可以额外保存 `attentionReason = permission | input`，但现有六槽灯光协议都映射为 `requiresInput`，避免为同一种用户动作制造两套灯效。

### 4.2 状态映射

| 来源 | 原始状态 | 统一状态 | 灯光 |
|---|---|---|---|
| Codex Micro | unassigned | unassigned | 不接管/熄灭 |
| Codex Micro | idle | idle | 白色低亮 |
| Codex Micro | thinking | working | 蓝色 |
| Codex Micro | complete | complete | 绿色 |
| Codex Micro | requiresInput | requiresInput | 琥珀色 |
| Codex Micro | error | error | 红色 |
| Huginn | working | working | 蓝色 |
| Huginn | waiting_permission | requiresInput | 琥珀色 |
| Huginn | waiting_input | requiresInput | 琥珀色 |
| Huginn | done | complete | 绿色 |
| Huginn | error | error | 红色 |
| Huginn | idle | idle | 白色低亮 |
| Huginn | ended | unassigned | 释放槽位 |

Huginn 当前公开的状态集合与 Codex Micro 的灯光语义基本一致，因此不需要重新猜测“完成”和“等待输入”。参考：<https://github.com/tohuw/huginn#session-states>。

### 4.3 统一会话标识

每条状态记录至少包含：

```swift
struct UnifiedAgentSession: Identifiable, Sendable {
    let id: SourceSessionID
    let provider: AgentProviderID
    let projectPath: String?
    let title: String?
    let state: UnifiedAgentState
    let attentionReason: AttentionReason?
    let sourceSlot: Int?
    let supportsSelection: Bool
    let updatedAt: Date
}
```

- Codex Micro 的 `id` 由原生槽索引形成，例如 `codex-micro:0`；
- Huginn 的 `id` 使用 roster 中的稳定 session key/ID，并包含 provider namespace；
- 不使用标题、项目名或 PID 单独充当身份；
- `sourceSlot` 用于把物理键选择动作反向映射到 Codex Micro 原生槽。

## 5. 六个物理键的分配策略

### 5.1 固定分区模式

用户为每个来源或 Provider 指定连续或离散键位，例如：

```text
1 2 3       4 5 6
Codex       Claude Code
```

配置示例：

```json
{
  "mode": "partitioned",
  "partitions": [
    { "source": "codexMicro", "keys": [1, 2, 3] },
    { "provider": "claude", "keys": [4, 5, 6] }
  ]
}
```

规则：

- 每个分区只在自己的键位内分配；
- 某分区没有会话时，其键位释放，不借给其他分区；
- Codex 分区小于六槽时，默认采用 compact 映射，把非 `unassigned` 原生槽稳定压缩到分区中；
- UI 提供高级选项，允许把物理键固定映射到指定 Codex 原生槽。

### 5.2 共享池模式

Codex 与 Huginn 会话共同竞争六个物理键：

```text
1 2 3 4 5 6
共享动态槽池
```

默认优先级：

```text
requiresInput > error > working > complete > idle
```

同一优先级下：

1. 已占槽的会话优先保持原槽；
2. 用户固定的会话优先；
3. 最近有状态变化的会话优先；
4. 最后按稳定 session ID 排序，保证结果确定性。

共享池必须具备防抖：只有会话结束、变为不可见、用户修改配置，或者更高优先级会话需要进入时才换槽。普通状态刷新不得导致数字键频繁重排。

### 5.3 混合固定模式

允许固定若干键，其余键共享，例如：

```text
1 2         3 4 5 6
固定 Codex   共享池
```

固定规则可以针对：

- 来源：`codexMicro`；
- Provider：`claude`；
- 项目路径；
- 具体 session ID；
- Codex 原生槽索引。

### 5.4 溢出处理

- 超过可用键位的会话不显示，但保留在 `UnifiedSessionStore` 中；
- UI 显示“还有 N 个会话未分配”；
- 右侧状态条默认聚合全部会话，而不仅是已显示的六个槽，避免隐藏的权限请求不亮灯；
- 提供可选设置，让右侧状态条只聚合已分配槽；
- 首版不自动轮换或分页，避免键位含义不稳定。

## 6. Codex 与 Huginn 的职责和去重

Huginn 也能观察 Codex，但最终产品中 Codex Desktop 的首选来源仍是 Codex Micro：

```text
Codex Micro 正常并已同步
    → 使用 Micro 的六态、选中槽和任务切换
    → 忽略 Huginn roster 中相应的 Codex Desktop 记录

Codex Micro 未启用、断开或不兼容
    → 默认不显示 Huginn 的 Codex 记录
    → 可在后续版本提供“用 Huginn 降级显示 Codex”的显式开关
```

首版默认不做 Codex 自动降级，避免相同任务因两个来源的身份无法精确关联而重复占槽。

Claude Code、Kiro 等非 Codex Provider 只从 Huginn 读取。Huginn 的 desktop app activity tile 不进入数字键槽池，因为 `active` 可能只是滚动或窗口交互，不代表 Agent 正在生成。

## 7. Huginn 接入与内置方案

### 7.1 接入边界

Huginn 作为 `.app` 内的受签名 sidecar 分发；Swift App 只消费它的公开本地接口：

1. App 从 `Contents/Helpers` 启动固定版本的 Huginn standalone executable；
2. sidecar 使用 App 私有的 Application Support/State 目录和动态或专用 loopback 端口，不能与用户另装的 Huginn 共用 token、PID、descriptor 或配置；
3. App 通过私有 descriptor 发现端口、API 版本范围和 token 路径；
4. 从 descriptor 指向的 token 文件读取当前 token；
5. 通过认证的 roster/sessions snapshot 获取完整初始状态；
6. 订阅 Huginn SSE 获取低延迟变化；
7. SSE 断开后使用指数退避重连，并在重连后重新拉取完整 snapshot；
8. API token 因 sidecar 重启而轮换时，重新读取 token，而不是缓存到下次 App 启动；
9. Huginn 不可用时清除 Huginn 来源的活动槽，Codex Micro 继续独立工作。

实现前先完成 compatibility spike，固定：

- descriptor schema；
- `min_api/max_api` 协商规则；
- sessions snapshot 的公开字段；
- SSE 路由、事件名、断线和重放语义；
- token 与 descriptor 的权限/所有权校验；
- Huginn 版本升级时的兼容策略；
- Huginn 是否已经支持可覆盖的 state/config/descriptor 根目录和动态端口；若不支持，先向 Huginn 增加正式参数或环境变量，避免长期维护脆弱的私有 patch。

不得直接读取 Huginn 的 Python 内部状态、数据库或浏览器页面 DOM。Huginn 的 daemon 只应绑定 `127.0.0.1`，API 使用轮换 token，并通过 snapshot + SSE 做实时更新和重同步。参考：<https://github.com/tohuw/huginn#security>。

### 7.2 内置和打包策略

- 在构建配置中固定 Huginn release/tag 和源码校验值，不从 `main` 浮动构建；
- 优先把 Huginn 构建为不依赖系统 Python 的 standalone executable，例如使用 PyInstaller 或等价的可复现 Python standalone 方案；
- 最终 App 不调用 `uv run`，也不依赖用户的 PATH、Homebrew、Python virtualenv 或网络下载；
- bundle 建议布局：

```text
NewApp.app/Contents/
  MacOS/NewApp
  Helpers/huginn
  Resources/CodexMicroShim/
  Resources/ThirdPartyLicenses/Huginn-Apache-2.0.txt
  Resources/ThirdPartyLicenses/Python-and-runtime-dependencies/
```

- 先签名 `Helpers/huginn` 及其动态库，再签名外层 App；发布构建必须通过 `codesign --verify --deep --strict` 和 notarization 验证；
- Huginn 进程是 App 的受管子进程：App 启动时拉起，异常退出使用有上限的指数退避重启，App 正常退出时发送 SIGTERM 并等待有界时间；
- Huginn 不单独安装 LaunchAgent。登录启动由主 App 负责，避免两个独立 supervisor 争抢同一 daemon；
- 禁止 sidecar 监听非 loopback 地址；每次启动使用轮换 token；日志写入 App 自己的 Application Support/Logs 目录并设置大小和保留上限；
- 构建产物必须生成 SBOM/第三方许可清单。Huginn 本身为 Apache-2.0，Python 运行时和 FastAPI、uvicorn、watchfiles 等传递依赖也要逐项核对许可。

### 7.3 Hook 策略

- 默认模式不安装任何 Hook，使用 Huginn watcher/poller，接受约 1～5 秒状态延迟；
- 设置页可提供“低延迟监控（由 Huginn 管理 Hook）”显式开关；
- 开启时 Swift 只调用同一内置版本的 `huginn install-hooks`，不自行拼装或修改 JSON；
- 关闭或卸载时调用 `huginn uninstall-hooks`，只删除 Huginn 自己能证明归属的配置；
- 从旧 NuphyBar 升级时，旧 NuphyBar Hook 与 Huginn Hook 分开迁移，不能把二者视为同一 ownership；
- 拒绝静默安装 Hook，失败时继续使用 watcher/poller，不阻塞 Agent 会话。

### 7.4 App 不负责的事项

- 不自行修改 `~/.claude/settings.json` 或 `~/.codex/hooks.json`；
- 不读取 Huginn transcript evidence、Ask 内容或自动 blurb；
- 不请求 Huginn 的 steer authority，不调用 `send` 或 `interrupt`。

## 8. 阶段实施计划

### Phase 0：冻结边界与建立回归基线

目标：在拆分前明确哪些行为必须保留。

- 记录当前 Codex Micro → USB/BLE → enhanced 固件的真机基线；
- 保存 idle、working、complete、requiresInput、error、unassigned 和 selected 的重放 fixture；
- 记录 USB/BLE 重连、Mac 睡眠唤醒、App 退出、ChatGPT 重启行为；
- 把当前未提交的 enhanced 协议修改整理为明确基线；
- 确认新 App 名称、bundle identifier 和偏好设置是否从 NuphyBar 迁移。

验收：现有链路有可重复的自动测试或手工验收记录。

### Phase 1：建立独立 App 和核心接口

目标：创建新的 executable target，但暂时不删除旧 App。

建议新增：

```text
Sources/KeyboardAgentApp/
  App/
  Models/
    UnifiedAgentSession.swift
    UnifiedAgentState.swift
  Sources/
    AgentStateSource.swift
    HuginnStateSource.swift
  Sidecar/
    BundledHuginnSupervisor.swift
    HuginnInstallation.swift
  Allocation/
    SlotAllocationConfiguration.swift
    SlotAllocationEngine.swift
  Keyboard/
    KeyboardLightingCoordinator.swift
  Stores/
    AppModel.swift
  Views/
```

- 定义 `AgentStateSource` 协议；
- 定义统一状态和物理槽位模型；
- 先用 fixture 驱动 `SlotAllocationEngine`；
- 新 App 使用独立 bundle ID、图标、UserDefaults suite 和构建脚本；
- 构建脚本先生成并签名 Huginn standalone helper，再将其嵌入 App；
- 新旧 App 不允许同时控制同一把键盘，开发期通过进程检查或传输锁阻止双写。

验收：新 App 能展示 mock 会话，并稳定生成确定性的六槽快照。

### Phase 2：迁移 Codex 增强模式

目标：新 App 在没有任何旧 Hook 系统的情况下完整支持 Codex。

- 迁移 Codex Micro Native Shim、协议解码和 source controller；
- 抽出 `KeyboardLightingCoordinator`；
- 保留 USB、Bluetooth、ACK、心跳、重连、disable 和 fail-open；
- 支持 Codex 独占六槽、Codex 固定三槽和 compact 三槽；
- 物理键选择必须根据当前 assignment 反向发送正确的 Codex 原生 slot；
- selected 是 assignment 的属性，不能因为 compact 映射而丢失；
- 删除新 App 对 `AgentStateFile`、Darwin notification、IntegrationController 和旧 helper CLI 的依赖；
- 该阶段 App 包先包含主程序、图标和 Codex Micro shim；Huginn sidecar 在 Phase 3 加入。

验收：Codex 六态、亮度、selected、任务切换、USB/BLE 切换、退出释放均达到当前 enhanced 模式行为。

### Phase 3：内置 Huginn 与接口 spike

目标：证明 Huginn 可以作为无外部运行时依赖的内置 sidecar，并验证其公共接口。

- 固定 Huginn 版本和源码校验值；
- 构建 standalone Huginn helper，并在一台没有 uv/开发 Python 环境的测试机上启动；
- 增加或验证私有 state/config/descriptor 根目录和动态端口能力；
- 实现 `BundledHuginnSupervisor` 的启动、健康检查、退避重启和退出；
- 完成 token/API version 协商；
- 拉取一次完整 roster；
- 订阅 SSE 并打印去标识状态转换；
- 验证 sidecar 重启、token 轮换、SSE 断开、snapshot reconciliation；
- 验证 Claude Code 的七类状态；
- 记录不支持字段和版本兼容结论。

验收：用户不安装 Huginn、uv 或 Python，也能由 App 内置 sidecar 稳定复现 Claude Code 状态变化。

### Phase 4：接入 Huginn 与多来源分配

目标：Claude Code 等 Huginn Provider 可以使用数字键灯。

- 把已验证的 Huginn helper 纳入正式 App bundle，并实现 `HuginnStateSource`；
- 过滤 desktop activity tiles 和默认过滤 Huginn Codex 记录；
- 实现固定分区、共享池、混合固定三种模式；
- 实现槽位防抖、溢出统计和右侧全局聚合；
- UI 提供可视化的键位预览和每个键的来源/session；
- Huginn 断开只释放 Huginn 槽，不影响 Codex；
- 配置变化生成一次新的权威快照，不逐键发送中间状态。

验收：至少覆盖 `Codex 3 + Claude 3`、`Codex/Claude 共用 6`、固定两槽加共享四槽三种场景。

### Phase 5：切换产品与删除旧系统

目标：新 App 成为唯一产品实现。

- 删除或停止构建旧 Agent Hook helper；
- 删除 `IntegrationController` 和所有旧 Agent 安装器 UI；
- 删除旧 Hook 状态监控、状态文件、通知与通用 Provider 聚合代码；
- 删除不再使用的 Agent 图标和文案；
- 更新 README、隐私说明、第三方许可和卸载说明；
- 提供一次性迁移：清理由旧 NuphyBar 自己安装且能证明归属的 Hook；
- 迁移程序只删除带有 NuphyBar ownership marker 的配置，遇到用户同名配置必须拒绝修改；
- 旧 App 和新 App 的偏好设置不直接共用，必要字段显式迁移。

验收：默认全新安装不创建任何 Agent Hook；升级安装能安全移除旧 NuphyBar 自有 Hook；最终 App 自带 Huginn，不依赖外部 Huginn、Python、uv 或网络下载。

## 9. UI 计划

首版设置窗口建议分为三页。

### 状态源

- Codex Micro：停止、启动中、等待 ChatGPT、已连接、不兼容；
- Huginn：正在启动、同步中、已连接、已降级、反复崩溃、API 不兼容；
- Huginn 版本随 App 展示，不要求用户单独安装；
- 低延迟 Hook 是独立的显式开关，并注明关闭后仍可使用 watcher/poller；
- 展示每个来源当前会话数和最后更新时间。

### 键位

- 六个数字键的实时预览；
- 模式：固定分区、共享池、混合固定；
- Provider 配额和拖拽/选择分配；
- 每个键显示来源、项目/会话简称、状态和是否支持选择；
- 显示未分配会话数量；
- 提供“恢复默认分配”。

### 键盘

- USB/Bluetooth 当前传输；
- enhanced 固件兼容状态；
- 数字键灯、右侧状态条、亮度；
- 恢复普通键盘；
- 诊断能力后置，不阻塞首版拆分。

## 10. 数据与配置

配置必须版本化：

```swift
struct AppConfiguration: Codable {
    let schemaVersion: Int
    var allocation: SlotAllocationConfiguration
    var statusBarScope: StatusBarScope
    var brightnessPercent: Int
    var slotLightsEnabled: Bool
    var statusBarEnabled: Bool
}
```

要求：

- 原子写入；
- 未知新字段可忽略，未知 schema major fail closed 到默认分配；
- session 临时 assignment 与用户固定规则分开存储；
- 不持久化 transcript、prompt、response 或 Huginn token；
- Huginn token 每次从其受保护路径读取，不复制到 App 配置。

## 11. 测试计划

### 单元测试

- Codex Micro 与 Huginn 状态映射；
- 固定分区、共享池和混合固定分配；
- assignment 稳定性和防抖；
- 优先级抢占与槽位释放；
- Codex compact 映射及反向任务选择；
- 超过六会话时的确定性结果；
- Huginn Codex 去重；
- 配置编码、迁移和损坏恢复。

### 集成测试

- Huginn snapshot + SSE reconciliation；
- SSE 丢事件后通过 snapshot 修正；
- sidecar 重启和 token 轮换；
- Codex 与 Huginn 任一来源独立断开；
- USB/Bluetooth transport handoff；
- App 退出、崩溃模拟和租约超时释放；
- 两个 App 同时运行时的传输锁；
- 在没有系统 Python、uv 和 Huginn 的干净用户环境启动。

### 真机测试

- Codex 独占六槽；
- Codex 三槽 + Claude 三槽；
- Codex/Claude 共享六槽；
- 权限等待、输入等待、完成、错误和 idle；
- 物理键任务选择只作用于支持 selection 的 Codex assignment；
- Claude/Huginn 槽短按仍输入数字，长按不得错误触发 Codex 选择；
- 睡眠唤醒、蓝牙重连、USB 插拔和 Huginn 重启。

## 12. 风险与对策

| 风险 | 影响 | 对策 |
|---|---|---|
| Huginn API 尚未为本项目锁定具体 schema | 升级可能破坏解析 | Phase 3 固定 API range，严格解码关键字段，允许附加字段 |
| Huginn token 每次重启轮换 | SSE/HTTP 401 | 重新发现 descriptor 并读取 token，再做完整 snapshot |
| Huginn 不支持私有 state root 或动态端口 | 与用户已有 Huginn 冲突 | 将可覆盖路径/端口作为 Phase 3 阻断项，优先贡献上游正式接口 |
| standalone Python helper 体积较大 | App 包显著增大 | 对构建产物做 size budget，排除开发依赖和未使用资源，但不依赖系统 Python |
| nested helper 签名或公证失败 | App 无法发布或 helper 无法启动 | 在 CI 中独立验证 helper 签名、整包 deep verify 和 notarization smoke test |
| Huginn sidecar 崩溃循环 | CPU/日志膨胀、槽位闪烁 | 有上限退避、熔断、日志轮换；熔断时只释放 Huginn 槽 |
| Huginn 可选 Hook 被误解为 App 自有 Hook | 责任边界不清 | 默认关闭；只调用 Huginn 自有安装器；UI 显示 owner 和卸载入口 |
| Codex 同时被 Micro 和 Huginn 发现 | 重复占槽 | Micro 优先，默认过滤 Huginn Codex |
| 共享池频繁换槽 | 用户无法形成键位记忆 | sticky assignment、防抖和固定规则 |
| Codex 分区小于原生六槽 | 任务不可见或映射变化 | compact 稳定映射、溢出提示、可选固定原生槽 |
| 六槽中混入不可选择的 Huginn session | 长按语义不一致 | assignment 明确 `supportsSelection`，仅 Codex 槽发送 Agent Key |
| 旧 App 与新 App 同时发送 | 键盘状态互相覆盖 | 复用跨进程传输锁，启动时给出明确冲突提示 |
| 删除旧 Hook 误伤用户配置 | 配置损坏 | 只删除带 ownership marker 的片段，无法证明归属时不动 |

## 13. 预计工作量

| 阶段 | 预计时间 | 新写/重构代码量 |
|---|---:|---:|
| Phase 0：基线 | 1～2 天 | 主要是测试和记录 |
| Phase 1：App 与核心接口 | 2～3 天 | 800～1,400 行 |
| Phase 2：Codex 增强迁移 | 4～6 天 | 1,200～2,000 行 |
| Phase 3：内置 Huginn 与接口 spike | 3～5 天 | 500～900 行及打包配置 |
| Phase 4：Huginn 与多来源分配 | 4～7 天 | 1,500～2,500 行 |
| Phase 5：删除旧系统与发布 | 3～5 天 | 删除为主，另有迁移、许可和发布验证 |

总体预计：一个熟悉 Swift/macOS/HID 的开发者约 3～5 周。若 Huginn 已能直接使用私有 state root/动态端口，且首版不迁移完整诊断系统，可压缩到约 3 周；若需要先修改 Huginn 上游接口或解决公证问题，按 4～5 周安排更稳妥。

## 14. 最终验收标准

1. 用户只安装一个 `.app` 即可运行，不需要另装 Huginn、Python、uv、Homebrew 包或联网下载运行依赖。
2. 默认首次运行不会创建或修改任何 Agent Hook；只有用户显式开启低延迟模式时，才由内置 Huginn 管理它自己的 Hook。
3. Codex Micro 保持当前六态、selected 和物理键任务选择能力。
4. Huginn 的 Claude Code 状态可在 watcher 模式约 1～5 秒内反映到数字键，低延迟 Hook 模式更快但不作为默认前提。
5. 支持 `Codex 3 + Claude 3`、共享六槽和混合固定三种策略。
6. 会话状态变化不会导致无关槽位重排。
7. 超过六会话时行为确定、可解释且有 UI 提示。
8. 任一状态源断开不会破坏另一状态源。
9. Huginn sidecar 崩溃会自动有界恢复，持续失败后熔断且不影响 Codex。
10. App 退出、崩溃、断连或租约过期后，键盘恢复普通行为。
11. 旧 NuphyBar 自有 Hook 可以安全迁移删除，用户自有配置不被覆盖。
12. USB 与 Bluetooth 在同一统一快照下呈现一致。
13. 发布产物通过 helper 与外层 App 的签名、公证、许可清单和无外部运行时 smoke test。

## 15. 建议的第一个实施切片

先完成 Phase 0 和 Phase 1，但不要立即删除旧代码：

1. 建立 `UnifiedAgentSession`、`AgentStateSource` 和 `SlotAllocationEngine`；
2. 用 fixture 实现并测试三种槽位策略；
3. 新建独立 App target 和最小六键预览 UI；
4. 让现有 Codex Micro fixture 驱动新 App，但暂不连接真实 HID；
5. 分配稳定后再迁移真实 Codex shim 和键盘 transport；
6. 单独验证 Huginn standalone 打包，不让 Python sidecar 风险阻塞前两个阶段。

这样第一批提交只建立新边界，不同时触碰 ChatGPT shim、BLE 状态机和旧 Hook 删除，回归面最小，也为后续 Huginn 接入提供稳定接口。
