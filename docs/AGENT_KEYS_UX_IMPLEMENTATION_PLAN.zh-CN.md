# Agent Keys UX 实施记录与后续计划

> 当前实现快照：2026-09-02。本文前半部分描述已经落地的交互；后半部分保留尚未完成的协议、可访问性与高级能力计划。若旧方案与“当前实现”冲突，以当前实现为准。

## 0. 当前实现

### Keys

- 直接复用主页背景中已经渲染的 Air60 V2 键盘，不再叠加另一套键盘或弹窗编辑器；
- Agent 分配栏位于数字行上方，明确表达“先选 Agent，再分配按键”；
- 点击 `Codex` 或 `Claude Code` 后，可以连续点击多个数字键完成批量分配；再次点击已选 Agent 可结束连续分配；
- Agent token 也可直接拖到任意数字键上，拖动不会带动窗口；
- 不能先点数字键、再到下方选择 Agent，避免选择上下文不明确；
- `Keyboard Default` 表示恢复键盘原厂行为；持久化数据中的旧 `unassigned` 自动迁移为该语义，界面不再显示 `Unassigned`；
- 数字 `0` 使用独立的 `digit0` 标识，命中区域、状态高亮与键帽边框使用同一份实测几何。

### Source

- Source 不再按 Agent 分组，而是单一的全局有序列表；
- 当前列表为 `Codex Micro`、`Native Hooks`、`External CCAM`、`CodeIsland`；
- 用户拖动整行调整优先级，进入新位置时立即预览排序，放手后顺序仍会持久化；
- 每个 Agent 自动使用列表中第一个兼容的 Source：`Codex Micro` 仅兼容 Codex，其余来源兼容 Codex 与 Claude Code；
- `Native Hooks` 标题可在本页展开配置，不打开新窗口。展开后按 Agent 显示安装状态，并可独立安装或卸载 Codex、Claude Code、OpenCode、Grok Build、Hermes、OpenClaw、Antigravity 的 Hook；
- 手动安装/卸载选择会持久化。用户明确卸载后，应用下次启动不会把该 Hook 自动装回；
- 页面底部旧 `Edit Layout` 菜单栏已经删除。

## 1. Review 结论

`Agent Keys` 页面的首要价值不是配置键位，而是让用户打开页面后立即回答三个问题：

1. 现在每个数字键是什么状态；
2. 这个键当前对应哪个 Agent、哪个任务；
3. 哪些任务需要我处理。

第二价值才是配置：用户应当在同一个主页面上决定接管哪些数字键，以及这些键分别分配给哪个 Agent。来源配置更低频、也更技术化，应放入同页的二级 `Source` tab，不与日常状态混在一起。

因此，原计划中的 `任务状态 / 键位布局` 一级切换不再采用。它会把两个紧密相关的动作拆开，并让用户为了确认配置结果来回切换。新结构为：

```text
Agent Keys
├─ Keys       默认页：实时状态 + 接管范围 + Agent 分配
└─ Source     二级页：全局来源优先级与就地配置
```

`Keys` 页面默认管理数字行 `1 2 3 4 5 6 7 8 9 0` 共 10 个键，默认分配为：

```text
1  2  3  4  5  6  │  7  8  9  0
Codex             │  Claude Code
```

即前 6 个键给 Codex，后 4 个键给 Claude Code。用户可在页面内修改接管键和分配关系。

## 2. 产品模型：必须区分三层状态

易用性的关键是不要把“接管”“分配”“当前任务”混成一个字段。

| 层级 | 用户问题 | 示例 |
|---|---|---|
| 接管状态 | Nuphy Micro 是否控制这个物理键 | `7` 已接管，`0` 未接管 |
| Agent 分配 | 已接管的键预留给谁使用 | `7` 分配给 Claude Code |
| 运行时占槽 | 此刻具体是哪一个任务 | `7` 是 Claude Code 的 “Fix login timeout” |

底层仍保留这三层，但当前 UI 把“接管”和“Agent 分配”合并为一次用户动作，避免暴露无意义的半配置状态：

- **未接管**：保持键盘原厂行为和外观；
- **已接管、未分配 Agent**：仅作为兼容旧数据的短暂内部状态，迁移后按 `Keyboard Default` 处理；
- **已分配 Agent、暂无任务**：显示 Agent logo 和“等待任务”，不能看起来像配置丢失；
- **已有任务**：显示 Agent logo、任务状态，并可查看任务摘要；
- **任务溢出**：Provider 分区已满，在键盘下方显示未上键任务数，不轮播键位。

## 3. 信息架构

### 3.1 页面顶栏

```text
‹ Agent Keys                    Keyboard connected
          [ Keys | Source ]
```

- 页面标题固定为 `Agent Keys`；
- 二级 tab 使用 `Keys / Source`，默认进入 `Keys`；
- 右侧只显示键盘连接与同步状态；
- Agent 来源健康不堆在顶栏，放在 `Source` tab，并在确实影响当前状态时于对应键上提示。

不再使用 `任务状态 / 键位布局` 模式切换。查看和配置共用同一组键卡，配置结果始终可见。

### 3.2 Keys 页整体布局

```text
┌──────────────────────────────────────────────────────────────┐
│ Agent Keys                         Keyboard connected        │
│                         [ Keys | Source ]                    │
│                                                              │
│  1    2    3    4    5    6   │   7    8    9    0          │
│ [C]  [C]  [C]  [C]  [C]  [C] │  [A]  [A]  [A]  [A]         │
│ Run  Idle Done Ask  Run  Idle │  Run  Idle Idle  Ask         │
│                                                              │
│ [先选 Agent]  Codex   Claude Code   Keyboard Default         │
│ [再点多个键，或把 Agent 拖到一个键上]                        │
│                                                              │
│ 2 tasks need attention · 1 task is not assigned to a key    │
└──────────────────────────────────────────────────────────────┘
```

页面按视觉优先级分为：

1. 十个数字键的实时状态；
2. 接管范围和 Agent 分配；
3. 异常与溢出摘要。

状态区占据最大视觉面积，配置区保持紧凑，避免配置控件抢走日常巡检的注意力。

## 4. 数字键状态设计

### 4.1 不点击也能看懂

每个数字键卡片固定显示：

- 物理键号；
- Agent logo；
- 状态颜色和非颜色状态符号；
- 极短状态文案，例如 `Working`、`Needs input`、`Done`、`Error`；
- 当前选中或固定状态（仅适用时）。

任务标题不常驻塞进键帽。十个键横向空间有限，标题会造成截断和视觉噪声；Agent 身份由 logo 一眼识别，任务内容通过 Hover 气泡查看。

### 4.2 状态语义

统一六态保持不变：

| 状态 | 主色 | 辅助表达 |
|---|---|---|
| unassigned | 无状态色 | 未接管或未配置边框 |
| idle | 低亮中性色 | `Idle` |
| thinking | 蓝色 | 运行符号 + `Working` |
| complete | 绿色 | 完成符号 + `Done` |
| requiresInput | 琥珀色 | 感叹号 + `Needs input` |
| error | 红色/紫红色 | 错误符号 + `Error` |

颜色不能是唯一线索。`requiresInput` 与 `error` 必须同时有图形或文字区别，满足色觉差异和低亮度场景。

视觉优先级为：

```text
requiresInput > error > thinking > complete > idle > unassigned
```

该优先级用于提醒和自动占槽，但已占槽任务继续使用 sticky assignment，普通状态更新不得让任务换键。

### 4.3 Hover 气泡

鼠标移到有任务的键上，短暂延迟后显示气泡：

```text
[Codex logo] Codex · Working
Fix BLE reconnect race
nuphy-micro · updated just now
```

气泡内容最多四项：

- Agent 名称和状态；
- 一至两行任务摘要；
- 项目/工作区简称；
- 最后更新时间；数据过期时在此明确提示。

不在气泡中放 source ID、session ID、端口或原始事件。气泡不承载必需操作，也不能成为键盘导航和 VoiceOver 用户获取信息的唯一方式。

### 4.4 点击与键盘访问

- 单击键卡：在稳定的下方详情区展开同样信息，并提供 `Open task`；
- 再次单击或点击空白处：收起详情；
- 键盘焦点停留时：显示与 Hover 等价的摘要；
- VoiceOver：读出“数字 4，Codex，Fix BLE reconnect race，需要输入”；
- 单击不会直接改变分配，也不会模拟物理 Agent Key 动作。

### 4.5 特殊状态

- **已分配但暂无任务**：保留 Agent logo，显示 `Waiting for task`；
- **Source 不可用**：键卡保留 Agent 分配，显示小型 warning 标记，Hover 解释原因；
- **状态过期**：保留最后状态但降低确定性，显示 `Possibly stale`；
- **未接管**：弱化并标记 `Keyboard default`，不显示误导性的 Agent 状态；
- **固定任务离线**：保留位置，显示 `Pinned · Offline`，不自动被其他任务覆盖。

## 5. 接管数字键

### 5.1 默认值

首次启动默认接管全部十个数字键，并采用：

- `1–6`：Codex；
- `7–0`：Claude Code。

若产品出于兼容性需要保留旧用户行为：

- 新安装使用十键 `6 + 4` 默认布局；
- 从旧版本升级且已有配置时，保留原接管范围并提供一次性“扩展到推荐的 10 键布局”；
- 不在升级时静默接管此前保持原厂行为的 `7–0`。

### 5.2 当前选择交互

接管与 Agent 分配被合并为一个直接动作：把键分给 Codex/Claude Code 即表示由应用接管；把键设为 `Keyboard Default` 即释放接管并恢复原厂行为。用户不需要理解两套开关，也不会产生“已接管但未分配”的中间状态。

当前支持两条等价路径：

- 先点击 Agent，再连续点击多个数字键；
- 直接把 Agent token 拖到目标数字键。

后续仍可评估 Shift 连选、All/None 和批量 Undo，但它们不是当前 UI 的既有能力。

## 6. Agent 分配

### 6.1 默认呈现

默认页面在数字键上方显示可操作的 Agent token：

```text
[Codex] [Claude Code] [Keyboard Default]
```

数字键本身显示 Agent logo、任务状态与当前分配，所以不再需要单独的 `Edit` 操作或底部布局菜单。

### 6.2 编辑方式

- 必须先选择 Agent，然后点击一个或多个键；不支持先选键再反向选择 Agent；
- 选中的 Agent 保持激活，直到用户再次点击它或选择另一个 token；
- 拖放只修改实际落点对应的键，不复用旧的点击选中键；
- 修改后键帽 logo、边框和状态立即更新；
- 一个键只分配给一个 Agent；`Keyboard Default` 清除 Agent 分配和应用接管。

首版不把 `shared / partitioned / hybrid / fixed` 等内部术语直接展示给用户。用户编辑的是“哪些键给哪个 Agent”，系统再生成结构化分配规则。

### 6.3 快捷预设

提供少量可解释的预设：

- `Recommended · Codex 6 / Claude 4`；
- `Codex only`；
- `Claude Code only`；
- `Split equally 5 / 5`；
- `Restore keyboard defaults`（取消所有接管，需要确认）。

预设点击后立即应用，并提供 `Undo`。不要在默认视图堆出大量 3/7、4/6 等组合；任意组合通过编辑态完成。

### 6.4 Agent 内部的任务分配

Agent 获得一组键后，其在线任务在该分区内自动分配：

- sticky assignment 优先，避免键位跳动；
- 需要输入/错误的未上键任务优先于普通运行任务；
- Codex 原生六槽在映射到十键产品槽时保留反向任务选择地址；
- Claude Code 任务只占用分给 Claude Code 的键；
- 分区满时显示 `N more tasks`，不轮播；
- 固定某个具体任务到某键属于后续高级能力，不阻塞首版。

## 7. Source 二级 tab

`Source` 是 `Agent Keys` 页面内的二级 tab，不再藏在全局 Option 多层路径中。它回答的是“来源按什么顺序被采用、现在是否收到事件、需要怎样配置”。

### 7.1 页面结构

```text
Source priority

≡  1  Codex Micro       Built in · Codex
≡  2  Native Hooks      Built in · click to configure Agent hooks
≡  3  External CCAM     External · Codex + Claude Code
≡  4  CodeIsland        External · Codex + Claude Code
```

每个 Source 占一行，常驻显示：

- 拖动手柄和当前优先级；
- Source 图标和名称；
- `Built in` 或 `External`；
- 支持的 Agent；
- 可读状态；
- 最近一次事件时间；
- 必要的就地操作。

### 7.2 Source 优先级语义

- 用户维护一份全局有序列表，不再为每个 Agent 分别操作下拉框；
- 每个 Agent 使用从上到下遇到的第一个兼容 Source；
- 调整顺序时实时预览，并持久化最终顺序；
- 不跨 Source 合并 session 或字段；
- 某 Source 是否 `Ready` 与它在列表中的位置是两件事，行内状态必须如实显示；
- Native Hooks 和外部 Source 的配置都应在此页就地完成，不弹出独立配置窗口。

### 7.3 Native Hooks 就地配置

点击 `Native Hooks` 标题展开 Agent 列表。每一行包含品牌图标、Agent 名称、`Installed / Not installed` 状态和 `Install / Uninstall` 操作。安装器只修改带 NuphyMicro ownership marker 的内容，不覆盖用户或其他工具的 Hook。

首次升级仍兼容旧行为：若从未保存过手动选择，应用会尝试准备 Codex，以及已存在配置目录的 Claude Code。用户一旦手动安装或卸载，该 Agent 后续启动行为以持久化选择为准。

### 7.4 状态必须分阶段表达

| 状态 | 用户文案 |
|---|---|
| builtInReady | Ready |
| selectedNeedsSetup | Selected · setup required |
| receiverStarting | Preparing receiver |
| receiverReadyWaitingForEvent | Receiver ready · waiting for event |
| active | Receiving status · 最近事件时间 |
| stale | Status may be stale · 最后事件时间 |
| unavailable | Source unavailable · 可行动原因 |

不能把“本地端口已监听”写成“已连接”。只有收到真实有效事件后才进入 `active`。

### 7.5 外部 Source 向导

CCAM、CodeIsland 等外部来源统一使用四步流程：

1. 说明它是需要用户单独安装和运行的外部程序；
2. 准备并展示 Nuphy Micro 的实际接收端点；
3. 给出外部程序中的准确配置路径和一键复制值；
4. 等待首个真实事件并验证成功。

Nuphy Micro 不自动下载安装外部程序，不启动或接管其生命周期，也不覆盖用户现有配置。token 默认隐藏，日志不得回显。

## 8. 关键 UX 决策

### 8.1 为什么状态和分配在同一页

用户调整分配时最需要看到当前结果。把状态与布局拆成两个模式，会增加切换和记忆成本；同页设计允许用户在修改后立即确认 logo、状态和任务是否落到预期键上。

### 8.2 为什么任务摘要放 Hover

常驻任务标题会让十键视图拥挤，而且标题长度不可控。logo + 状态适合扫视，摘要适合按需查看。点击详情和无障碍描述提供完整等价路径。

### 8.3 为什么 Source 是二级 tab

Source 是低频的基础设施配置，和“这个键现在是谁”不是同一个心智任务。它需要靠近 Agent Keys 以便排障，但不应持续占用 Keys 页空间。

### 8.4 为什么不暴露内部 allocation mode

`shared / partitioned / hybrid / fixed` 是实现模型，不是用户目标。首版 UI 使用“把这些键给这个 Agent”的直接语言，内部再转换成规则。

## 9. 当前技术边界与后续模型改造

配置层与来源层已经完成以下解耦：

- `KeyboardBindingStore.supportedKeyNumbers == 1...10`；
- binding 不存在即表示 `Keyboard Default`，不再保存“接管但未分配”的状态；
- 默认配置为 `1–6 Codex / 7–0 Claude Code`；
- Source 顺序独立持久化，并按 Agent 解析第一个兼容来源。

仍需明确区分的边界是：Codex Micro 原生状态仍只有六槽，而产品配置与键盘视觉已有十个物理键。部分设备传输路径仍使用六槽 snapshot 或连续 `activeKeyCount`，因此“UI 可配置十键”不能被误写成“所有固件路径已支持任意十键掩码”。

### 9.1 分离 Provider 容量与物理键容量

不要把 Codex 原生六槽容量继续当成整个产品的键位容量：

```swift
CodexMicroSnapshot.slotCount = 6       // Codex source capacity
AgentKeyLayout.physicalKeyCount = 10   // keyboard product capacity
```

分配结果应固定对应 `1...0` 十个物理位置。Codex 最多提供六个原生 session，但可以与 Claude Code 等其他 Provider 共同填满十键。

### 9.2 当前配置真相

当前由 `KeyboardBindingStore` 保存版本化的十键配置，其语义等价于：

```swift
struct AgentKeyLayoutConfiguration: Codable, Equatable, Sendable {
    var schemaVersion: Int
    var providerByKey: [Int: AgentProvider]   // 显示键号 1...10，10 表示物理 0 键
}
```

字典中不存在某键即表示 `Keyboard Default`。运行时 allocator 将 provider mapping 编译为每个 Provider 的可用键集合。UI 内部使用 `1...10`，显示层把 `10` 映射为物理 `0`；键盘矢量资源则使用独立的 `digit0` 元素标识，避免把物理 `0` 与数字索引 0 混淆。

### 9.3 接管协议

若要求用户任意选择接管键，协议必须从单一 `activeKeyCount` 扩展为 10-bit `claimedKeyMask`，并让 USB、BLE、ACK/commit proof、重连恢复和固件 fail-open 使用同一掩码。

在该协议完成前，产品只能安全提供“连续前缀 1…N”。UX 不应先展示任意选择再悄悄转换成前缀，因为这会接管用户没有选择的键。

### 9.4 ViewModel 输出

状态展示仍应逐步收敛为由 `AppModel` 向 UI 提供稳定 presentation：

```swift
struct AgentKeyPresentation {
    let physicalKey: Int
    let isClaimed: Bool
    let assignedProvider: AgentProvider?
    let session: UnifiedAgentSession?
    let sourceHealth: MonitorSourceSetupState?
}
```

View 只消费 presentation，不直接读取 Codex Micro snapshot、Hook event 或 HID schema。

同时提供有限意图接口：

```swift
func openAgentTask(id: SourceSessionID)
func moveMonitoringSource(_ source: MonitoringSourcePriorityItem,
                          onto target: MonitoringSourcePriorityItem)
func refreshNativeHookInstallations()
func setNativeHookInstalled(_ installed: Bool, for provider: AgentProvider)
```

一次布局操作必须是一次 store mutation、一次持久化和一次最终设备快照，不发送逐键中间状态。

## 10. 当前组件结构

```text
AgentKeysView
├─ Keys tab
│  ├─ assignmentPalette
│  │  └─ assignmentToken × 3
│  └─ KeyboardInteractiveSurface
│     └─ number-key hotspot × 10
└─ Source tab
   ├─ sourceRow × 4
   ├─ SourcePriorityDropDelegate
   └─ nativeHooksConfiguration
      └─ nativeHookAgentRow × 7
```

`KeyboardSceneView` 与 `KeyboardInteractiveSurface` 继续作为唯一键盘视觉和交互层；不得再为配置叠加第二套键盘。状态可读性不足时应改进原组件中的键帽、Hover 和无障碍描述。

## 11. 实施顺序

### Phase 0：十键基础能力

- 分离 Codex 六槽与产品十键常量；
- 将 allocator、presentation 和测试扩展为十个物理槽；
- 设计并实现 `claimedKeyMask` 的 USB/BLE/固件协议；
- 覆盖 ACK、重连、disable、lease expiry 和 fail-open；
- 新建 `AgentKeyLayoutStore`，默认 `1–6 Codex / 7–0 Claude Code`；
- 旧用户迁移时保留原接管范围。

验收：十个键可独立接管/释放，未接管键始终保持原厂行为；Codex 与 Claude Code 可同时占用各自分区。

### Phase 1：Keys 状态主视图

- 实现十键平面状态区；
- 每键显示 logo、六态和空状态；
- 实现 Hover 气泡、点击详情、任务摘要和 `Open task`；
- 实现 warning、stale、offline、overflow；
- 补齐键盘焦点和 VoiceOver。

验收：不点击即可识别每个键的 Agent 与状态；Hover 一次看到任务摘要。

### Phase 2：接管与 Agent 分配（核心交互已完成）

- [x] 在原键盘组件上实现十键直接编辑；
- [x] 实现“先选 Agent，再连续点击多个键”；
- [x] 实现 Agent token 到任意数字键的精确拖放；
- [x] 使用 `Keyboard Default` 释放接管，并迁移旧 `unassigned`；
- [x] 实现即时预览和批量 Undo 的 store 语义；
- [ ] 评估推荐 6/4、仅 Codex、仅 Claude、5/5 等快捷预设是否仍有必要。

验收：用户无需离开 Keys 页即可决定接管哪些键，并把任意已接管键分给 Codex 或 Claude Code。

### Phase 3：Source 二级 tab（核心交互已完成）

- [x] 将 Source 汇总为全局有序列表；
- [x] 实现拖动实时预览和顺序持久化；
- [x] 由每个 Agent 自动选取第一个兼容 Source；
- [x] 显示最近事件、等待事件和基础可用性状态；
- [x] 实现 Native Hooks 七个 Agent 的就地安装/卸载与偏好持久化；
- [ ] 为 CCAM、CodeIsland 补齐完整外部配置向导；
- [ ] 在 Keys 页按对应 Agent 补齐 source warning 和可操作的故障排查。

验收：不了解监控架构的用户也能判断每个 Agent 的 source 是否工作，以及下一步该做什么。

### Phase 4：高级能力与收尾

- 评估固定具体任务到键；
- 完成旧 `KeyboardBindingStore` 迁移或删除；
- 清理旧 Popover 主流程；
- 更新 README、Option 页面与协议文档；
- 完成最小窗口、Reduce Motion、文本放大和真机验证。

## 12. 测试重点

### 12.1 模型与迁移

- 新安装默认生成十键 `Codex 6 / Claude 4`；
- 旧安装不会静默接管 `7–0`；
- `0` 键与内部索引 9 的映射正确；
- 任意 claimed mask 和 provider mapping 可持久化、恢复与撤销；
- 未接管键不能残留 provider/session assignment；
- 损坏配置回退到上次有效值，而非意外扩大接管范围。

### 12.2 分配与传输

- Codex 六个原生 slot 与 Claude 四个任务同时正确上键；
- Provider 只使用分给自己的键；
- sticky assignment 不因状态刷新换键；
- 分区满时 overflow 数量准确；
- claimed mask 在 USB、BLE、ACK、重连与关闭释放路径一致；
- 单次批量编辑只产生一次最终快照；
- 未接管键短按、长按和灯效保持原厂行为。

### 12.3 UI 与易用性

- 页面默认进入 `Keys`；
- 十键在最小支持窗口下仍能辨认 logo、键号和状态；
- Hover 气泡不遮住目标键和相邻高优先级告警；
- 点击详情与 Hover 信息等价；
- 无鼠标时可完成查看、接管选择与 Agent 分配；
- `requiresInput`、`error` 不依赖颜色即可区分；
- Source 不可用不会让 Agent 分配看起来被删除；
- 无任务、十任务、超过十任务、键盘离线和 source 离线均有明确状态。

## 13. 最终验收标准

1. 打开 `Agent Keys > Keys` 后，不点击即可看出十个数字键各自的状态和 Agent。
2. 鼠标移到有任务的键上，可看到 Agent、任务摘要、项目和更新时间。
3. 默认布局是 `1–6 Codex，7–0 Claude Code`。
4. 用户能在 Keys 页决定接管哪些数字键，未接管键明确保持原厂行为。
5. 用户能在 Keys 页把任意已接管键分给 Codex 或 Claude Code。
6. 状态查看在编辑分配时始终可见，修改结果立即反馈。
7. Source 作为同页二级 tab，以全局有序列表配置来源优先级。
8. 每个 Agent 使用第一个兼容 Source；不同 Source 的数据不合并。
9. Native Hooks 可在 Source 页内按 Agent 独立安装或卸载，选择跨启动保持。
10. 普通状态刷新不会造成任务无故换键；溢出任务不会自动轮播。
11. 十键协议、接管掩码、持久化、迁移、USB/BLE 和物理按键行为一致。
12. 老用户升级不会在未明确同意时新增接管 `7–0`。
13. 页面支持键盘导航、VoiceOver、文本放大和 Reduce Motion。

## 14. 推荐的下一个开发切片

核心编辑交互与 Source 优先级已经落地，下一切片应集中完成可用性闭环：

1. 为 Native Hooks 的安装/卸载补充非阻塞执行、进行中状态和成功/失败反馈；
2. 用临时 HOME fixture 覆盖七个 Agent 的 UI 状态刷新与偏好持久化；
3. 为 CCAM、CodeIsland 加入同页配置说明和首个事件验证；
4. 在 Keys 页显示当前 Agent 的 Source warning；
5. 完成键盘导航、VoiceOver、Reduce Motion 与最小窗口检查；
6. 在真实安装环境逐项验证 Hook 安装、卸载、重启保持和第三方配置共存。
