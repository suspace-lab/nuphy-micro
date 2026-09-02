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

打包 App 内含 `Contents/Helpers/nuphy-hook-bridge`。`Agent Keys → Source` 中点击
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

Aggregator 仍为每个 provider 只接受一个 active monitoring source；active source
是该 Agent 从列表顶部向下找到的第一个兼容项。`codexmicro` 只兼容 Codex，其他
三项当前兼容 Codex 与 Claude Code。拖动经过新位置时 UI 立即预览排序，最终顺序
持久化。

所有 Source 的最新快照仍会缓存，但非 active Source 不进入 canonical task、
字段补全、Bluetooth 或 UI。切换 Source 后直接使用目标 Source 已缓存的完整
快照，不做跨 Source session merge 或 cwd/title 推断。这里的“优先级选择”只决定
采用哪个完整 Source，不会把多个来源的数据拼在一起。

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
