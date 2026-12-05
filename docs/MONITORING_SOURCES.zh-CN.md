# Monitoring Source 边界

NuphyMicro 的监控核心不依赖 CCAM。当前依赖方向是：

```text
Native Hooks ──→ NuphyMicro ←── Codex Micro
                        ↑
                        ├── external CCAM（可选）
                        └── external CodeIsland（可选）
```

## Source Registry

`MonitorRegistry` 管理四个独立 driver：

- `NativeHookMonitor`：默认内建，监听本地 Unix socket；
- `BufferedMonitorSourceDriver(codexmicro)`：接收 Codex Micro 原生六槽状态；
- `CcamMonitorSource`：可选外部 REST/WebSocket 客户端。
- `CodeIslandMonitorSource`：可选 loopback webhook receiver。

每个 driver 独立启动和停止。Native socket 或外部 CCAM 不可用不会阻止其他
driver；Registry 只发布规范化 observation batch，不接触蓝牙或控制路由。

## Native Hook 数据流

```text
Codex / Claude stdin JSON
  → nuphy-hook-bridge（只校验、补 provider、短连接）
  → user-private Unix socket（目录 0700、socket 0600）
  → NativeHookMonitor
  → NativeCodexAdapter / NativeClaudeAdapter
  → UnifiedTaskObservation
  → MonitorRegistry / AgentStateAggregator
```

bridge 不做状态推断、不输出 stdout。JSON 错误、socket 不存在或连接失败均以
成功退出方式 fail-open，不阻塞 Agent。Adapter 只保留 lifecycle、permission
route、session/turn/tool 等最小 metadata；prompt、tool input 和 response 不进入
长期 observation。

## Hook 安装、卸载与共存

打包 App 内含 `Contents/Helpers/nuphy-hook-bridge`。顶层“来源”页 中点击
`Native Hooks` 可展开就地配置菜单，分别查看和修改以下 Agent 的 Hook：

- Codex
- Claude Code
- OpenCode
- Grok Build
- Hermes
- OpenClaw
- Antigravity

`IntegrationInstaller` 对每个 Agent 独立执行幂等安装或卸载：

- Codex：尊重 `CODEX_HOME`，安装 `SessionStart`、`SessionEnd`、
  `UserPromptSubmit`、`PreToolUse`、`PermissionRequest`、`PostToolUse`、`Stop`；
- Claude Code：安装相同生命周期，并利用 `Notification` 区分
  `agent_needs_input` / `elicitation_dialog`；
- 每组带 `_nuphy_micro = native-hook-v1` ownership marker；
- 安装只替换自己的旧版本，卸载只删除自己的条目；
- 用户 hooks、CCAM、CodeIsland 和其他软件条目原样保留；
- command timeout 为 1 秒，实际 bridge 连接失败通常立即返回。

用户手动选择会写入 `UserDefaults`。明确卸载的 Agent 不会在下次启动时被自动
装回；明确安装的 Agent 若文件丢失，会在后续启动时重新准备。为了兼容已有用户，
从未保存过手动选择时仍采用旧默认：准备 Codex，并在 `~/.claude` 已存在时准备
Claude Code。

Codex 会要求用户通过 `/hooks` 审阅新或变化后的非托管 hook；未信任前跳过该
hook，不影响 Codex 或其他 Source。

## Adapter 与 Source 优先级

Codex `SessionStart → idle`、工作事件 `→ thinking`、`Stop → complete/unread`、
`SessionEnd → idle`。`PermissionRequest` 优先检查显式 approval route；
`auto_review`、`guardian_subagent`、`dontAsk`、`bypassPermissions` 保持
`thinking`，明确用户 reviewer 映射为高置信 `requiresInput`，无法确认时保守
映射为低置信 `requiresInput`。

Claude 保留 permission 与 question 的内部 reason；failure 映射为 error。
UI 不再按 Agent 分别选择 Source，而是维护一份可拖动的全局有序列表。默认顺序：

1. Codex Micro（优先级项 `codexMicro`，实际 Source `codexmicro`）
2. Native Hooks（`nativeHooks` / `native-hooks`）
3. External CCAM（`externalCCAM`，按 Agent 解析为 `ccam-codex` 或 `ccam-claudecode`）
4. CodeIsland（`codeIsland` / `codeisland`）

所有 Source 持续接收其支持的 Agent 事件。Aggregator 为每个 provider 独立维护
完整优先级链，运行时选择最高优先级可用来源的整组任务。`codexmicro` 只兼容
Codex，其他三项当前兼容 Codex 与 Claude Code。拖动排序会立即根据缓存重算，
最终顺序持久化。

“可用”要求来源已有未过期的任务事件，且没有报告断连或失败。没有收到事件
不能仅凭优先级或接收端启动就被标记为当前采用。高优先级来源失效或事件过期
后自动整体回退；恢复可用后自动切回。Codex 连接状态与 CCAM 的可用状态会立即
参与选择，其余事件型来源按事件时效判断。

例如 Codex Micro 有任务 A，而 Native Hooks 有任务 B：若前者可用，Codex 只
显示 A；前者不可用后改用 Native Hooks 的整组任务 B。Claude Code 独立选取
自己的来源，不受 Codex 的选择影响。

所有来源的最新事件持续缓存；只有当前采用来源的任务进入 canonical task、
Bluetooth 和任务 UI。其他来源仍可显示其最近事件时间。不做跨来源任务合并、
字段补全或 cwd/title 推断，也不为每个任务单独选择不同来源。同一来源同一任务
的乱序旧事件不会覆盖较新的状态。空批次继续沿用现有事件保留期限，不视为断连。

Source 内部仍以稳定 session/task ID 区分多个并发任务。Codex Micro 的槽位 ID
只需在 Codex Micro Source 内保持稳定，不再需要与 Native hook session UUID
做跨 Source 去重。Monitoring Source 的选择也不会改变独立的 Control Router。

## External CCAM

`CcamMonitorSource` 只是连接已由用户独立安装并运行的 CCAM 的兼容层。它通过
loopback REST API 获取完整快照，并把 WebSocket 消息作为低延迟刷新信号。它不会：

- 下载、安装或启动 CCAM；
- 创建或迁移 CCAM 数据库；
- 在 NuphyMicro 进程中运行 CCAM server；
- 打包 CCAM 后端、前端资源或 runtime；
- 监督或重启 CCAM 子进程。

默认外部地址为 `http://127.0.0.1:4820`，可用 `CCAM_URL` 覆盖；认证 token
优先读取 `CCAM_TOKEN`，并兼容外部 CCAM 既有的 `DASHBOARD_TOKEN`。连接失败时
Source 状态为 `unavailable`，只记录一次状态转换，Native Hooks、Codex Micro、
聚合、蓝牙和控制链路继续运行。

## External CodeIsland

CodeIsland 保持完全独立安装和运行。NuphyMicro 不连接它的输入 Unix socket，
也不修改或复用 CodeIsland 安装的 hooks；接入使用 CodeIsland 的 Webhook
Forwarding JSON envelope：

1. 按 CodeIsland 官方说明独立安装并启动；
2. 在 NuphyMicro 设置中为 Codex 或 Claude 选择 `CodeIsland`；
3. 在 CodeIsland `Settings → Behavior → Webhook Forwarding` 中启用转发；
4. URL 填 `http://127.0.0.1:48321/codeisland/events`，event filter 留空。

receiver 只绑定 `127.0.0.1`，不暴露局域网或公网端口。端口可通过
`CODEISLAND_WEBHOOK_PORT` 修改。CodeIsland 未安装、未运行、未启用 webhook，
或 receiver 启动失败时，都不会影响其他 Source。NuphyMicro 不会下载、安装、
启动、停止或监督 CodeIsland。

保留的兼容边界包括：

- `CcamMonitorSource`
- `CcamCodexAdapter`
- `CcamClaudeCodeAdapter`
- `CcamRawSession` / `CcamSessionPage`（仅用于外部 API 解码）
- `CodeIslandMonitorSource` / `CodeIslandAdapter`
- `CodeIslandWebhookEvent`（仅用于外部 webhook envelope 解码）

未来的 AgentHUD 等 Source 应以同样方式接入：外部软件拥有自己的安装、
进程和存储生命周期，NuphyMicro 只实现轻量 Source/Adapter。

## Native Hooks 触发记录

在“来源”中展开 Native Hooks，默认显示“触发记录”，可切换到“Hook 配置”。

- 显示本次应用运行最近 100 条已接收事件，新记录在前；不落盘，不回溯重启前历史。
- 支持 Agent 筛选；列表显示事件名称、映射状态和接收时间。
- 展开后查看事件时间、接收时间、会话、轮次、工具名和项目路径。
- 未映射事件也保留并明确标记；触发记录与来源优先级独立，不等于任务已被当前采用。
- 清空只影响触发历史，不会清除当前任务或修改来源配置。
- 历史模型只保留上述摘要字段，不保存原始 Hook payload、提示词或工具参数。

Native Hooks 的 Codex 任务标题通过 `session_id` 关联
`$CODEX_HOME/session_index.jsonl`（默认 `~/.codex/session_index.jsonl`）中的
`thread_name` 补全，参考 CodeIsland 的 SessionTitleStore 查询方式。
应用每 2 秒检查索引变更，标题延迟生成或改名后同步更新任务和已有触发记录。
补全只更新显示元数据，不改变来源优先级、任务状态或事件时间；索引不存在或
格式不可读时仍正常接收 Hook，以项目目录作为显示回退。

## 任务窗口定位（2026-09-05 候选）

状态来源与打开任务的动作分开。Micro 原生任务继续通过 sourceSlot 选槽；其他来源
可携带 `host_bundle_id` / `term_bundle_id`、`terminal_tty` / `tty_path`。
Native bridge 有界检查最多 16 层进程父链，只提取允许的宿主 bundle 与控制 TTY；
也从 `/dev/tty` 查询设备标识，并以 `__CFBundleIdentifier`、已知 `TERM_PROGRAM` 回退识别宿主。
包括 Otty (`io.appmakes.otty`)；不读取终端输入、命令行、任务正文或整个环境。
已有缓存任务要等新 Hook 事件才具备这些字段。相同运行会话后续缺失宿主元数据的事件保留
已知定位信息；新 SessionStart、宿主改变、Monitor 重建会清理或替换旧信息。

LocalTaskFocusController 只做窗口焦点操作，不执行审批、发送文本或控制 Agent。
Terminal.app / Otty / iTerm2 有有效 TTY 时选择匹配标签并恢复最小化窗口；空/不可读窗口
不能中断后续窗口查找。Otty 使用其可写的 tab.selected 属性（window.selectedTab 只读）。
Terminal/Otty 缺少 TTY 时只接受唯一目录匹配：Terminal 比对标签标题，Otty 比对 working directory；
已知 TTY 找不到时不回退到其他标签。其他已识别宿主目前仅激活应用，尚不保证定位到具体
会话、窗口或 pane。宿主未知时仍不可跳转；不能仅凭 Provider 猜测宿主。
App 声明 Apple Events 用途，权限拒绝、脚本错误、标签不存在分别反馈。长按与界面按钮
共用同一定位入口，仅成功后确认已读；定位失败不再错误标记 HID 同步失败。

实现参考 [CodeIsland TerminalActivator](https://github.com/wxtsky/CodeIsland/blob/63013bfb5c4e948f7dfed3677ddcb1c930af9afa/Sources/CodeIsland/TerminalActivator.swift)
的宿主/TTY 路由思路。CodeIsland 还包含更多终端、tmux 和窗口匹配策略，本候选没有宣称全部移植。
Otty 接口另见 [官方 AppleScript 文档](https://docs.otty.sh/reference/applescript) 与本机 Otty.sdef。
真实蓝牙长按及各宿主跳转仍须分别验收。

## Hook 任务分配策略

键盘页提供持久化的 Hook 任务分配选择，默认“优先任务”。“最近任务”只按有效 Hook
任务的更新时间降序选择；“优先任务”按等待/错误、未读完成、运行中、其他任务排序，
同级按最近更新。时间相同以任务 ID 稳定排序。切换策略立即重新分配；新事件可以替换
旧键位上的任务，过期或撤回的任务会移除。来源优先级和来源有效期不受影响。

软件分配数量由配置的 Agent 键决定，不固定为六；能力未知、六键和十键设备均遵守 Provider 分区。
协商能力只限制设备投影与输入路由，超范围任务保留软件键位，不挪用其他 Agent 的键。
自动模式下 Micro 的 sourceSlot 固定映射和其他来源的分配语义保持原样。

“自定义分配”则由用户为物理键指定当前采用的具体任务，覆盖自动布局，支持包括 Micro 在内
的当前任务。只存储任务 ID；缺失任务的键位不回退到其他任务；重复选择同一任务会移动绑定。
解除绑定后该键恢复默认行为。切换自动/自定义保留各自配置；具体任务的原有 sourceSlot
仍保留用于反向定位，不从物理键号推断原生槽位。
