# NuphyMicro

NuphyMicro 是一个常驻 macOS 菜单栏的轻量应用，负责让 Codex Micro 的
数字键灯光在后台稳定运行。它是从 NuphyBar 独立出来的新项目：本轮优先
原样迁移已验证的 Codex Micro 六槽协议、增强固件和真实行为，同时把非
Codex 来源缩成清晰的后续扩展接口。

产品名为 **Nuphy Micro**，bundle identifier 为 `com.qiaosu.NuphyMicro`。
迁移过程中没有修改 `../nuphybar`；复制时包含了它当前工作树里的 dirty
改动、未跟踪的增强协议文件和测试 fixture。

## 当前范围

- Codex Micro Native Shim：`unassigned`、`idle`、`thinking`、`complete`、
  `requiresInput`、`error` 六态。
- selected 任务保持，以及物理 Agent Key 长按选择 Codex 原生任务。
- Air60 V2 enhanced 固件的 USB Raw HID 与 Bluetooth LED Output Report。
- ACK/commit proof、心跳、重连/恢复、disable、租约超时、fail-open 和退出
  释放。
- Codex 亮度、数字键前缀 `1`–`6`、slot/status bar 开关、replay fixture、
  电量/充电遥测。
- 独立的 `AgentStateSource` 接口，以及固定分区/共享池/混合固定的确定性
  六键分配引擎，并由 `MonitorRegistry` 统一管理监控 Source。
- 内建 Codex / Claude Code lifecycle hooks、轻量 `nuphy-hook-bridge` 和
  user-private Unix socket，不依赖外部监控软件。

CCAM 不以内嵌服务或依赖的形式随应用运行。已独立运行的 CCAM 可通过轻量
`CcamMonitorSource` 作为可选外部数据源接入；未安装或未运行 CCAM 不影响
其他监控、蓝牙或控制功能。详见
[`docs/MONITORING_SOURCES.zh-CN.md`](docs/MONITORING_SOURCES.zh-CN.md)。

UI 预留十个数字键的展示空间，但当前 wire、固件和后台运行时只激活六个
键；不会向键盘发送 7–10 槽数据。打包后的 App 会幂等 merge 自己的 hooks，
不会覆盖用户、CCAM、CodeIsland 或其他监控软件的 hook。App 未运行时 bridge
安全失败；整个路径不依赖 Python、uv、网络服务或旧 Hook 状态文件。

## 运行架构

```text
Codex / Claude hooks ─→ nuphy-hook-bridge ─→ 私有 Unix socket ─┐
Codex Micro ───────────────────────────────────────────────────┤
external CCAM（可选）──────────────────────────────────────────┤
external CodeIsland webhook（可选）────────────────────────────┤
                                                              ▼
              MonitorRegistry → Adapter → Provider Source 筛选 → Aggregation
                                              │
                                              ▼
                                  AppModel / enhanced 传输状态机
      ├── USB：16-byte LightingPacketV2 → Air60 V2 Raw HID
      └── BLE：Agent Wire v2 → Keyboard LED Output Report ID 1
                                      │
                                      ▼
                         Air60 V2 enhanced 固件
```

每个 provider 同时只选择一个监控 Source。默认 Codex 使用 Codex Micro，
Claude Code 使用 Native Hooks；可在设置页分别切换。非激活 Source 的快照仍
会缓存以便立即切换，但不会影响任务列表、UI 或蓝牙状态。

CodeIsland 通过其可选 Webhook Forwarding 接入。URL 填写
`http://127.0.0.1:48321/codeisland/events`，event filter 留空。NuphyMicro
不会安装、启动或监督 CodeIsland。

状态源不直接接触 HID；分配引擎只负责把规范化会话映射到物理键。本轮
Codex-only 运行路径保留原生槽索引，因此 selected 和物理任务切换不会因
压缩映射丢失。

USB 和 BLE enhanced 写入共同使用
`~/Library/Application Support/AgentLight/transmission.lock`。这个旧路径
名是有意保留的，用于阻止旧 NuphyBar 进程与 NuphyMicro 交错发送报告。新
项目自己的回放和 shim 日志位于：

```text
~/Library/Application Support/NuphyMicro/
  codex-micro-replay.json
  codex-micro-shim.log
```

新 App 不读取或写入旧的 `AgentLight/state.json`，不注册旧 Agent 通知。
Native monitoring 使用打包的 bridge executable 和 socket monitor，不再依赖
旧 helper CLI。

## 构建和运行

需要 macOS 14+、Xcode/Swift 6.1。真机灯光还需要刷入匹配的 NuPhy Air60 V2
ANSI enhanced 固件。

```bash
# 完整 Swift 回归测试
swift test

# 构建 release 可执行文件
swift build -c release --product NuphyMicro

# 构建、ad-hoc 签名并 deep verify app
./script/build_app.sh "$PWD/dist/NuphyMicro.app"

# 安装到 ~/Applications 并启动（需要 macOS 图形环境）
./script/build_and_run.sh run

# 启动并执行后台进程 smoke check
./script/build_and_run.sh --verify
```

首次使用时：

1. App 启动后会立即检查 Input Monitoring；尚未决定时主动请求系统授权。
   如果之前拒绝过，后续每次启动会显示一次说明，可直接打开系统设置；也可
   随时在“键盘”页点击“允许访问”。返回 App 后会自动重新检查并刷新键盘连接。
2. 打开 enhanced keyboard，确认识别为 Air60 V2 enhanced。
3. 在 Codex Micro 页启动 Native Shim。ChatGPT 会被重启一次并加载内置
   shim；停止时会结束 shim 实例并正常重新打开 ChatGPT。

Native Shim 是针对 ChatGPT Electron `node-hid` 私有集成的兼容层。若
ChatGPT 更新导致协议不兼容，应用会显示 incompatible 并 fail-open，不会
猜测灯光状态。

## 固件测试和构建

增强固件及协议 fixture 位于
[`firmware/air60-v2-enhanced`](firmware/air60-v2-enhanced)。无需 QMK checkout
即可运行独立 C 测试：

```bash
./firmware/air60-v2-enhanced/test.sh
```

构建可刷写镜像需要固定版本的 NuPhy QMK 和 ARM 工具链。为避免把大型 QMK
依赖复制进新项目，本工作树未包含它：

```bash
git submodule update --init firmware/upstream/qmk_firmware
git -C firmware/upstream/qmk_firmware submodule update --init \
  lib/chibios lib/chibios-contrib lib/printf
./firmware/air60-v2-enhanced/build.sh
```

只把 Air60 V2 ANSI 镜像刷入对应键盘，并保留 NuPhy 官方恢复镜像。固件仍
保持六槽容量和普通按键 fail-open；UI 的 7–10 只是预留展示。

## 验证与限制

迁移后的 Swift 测试包含 Codex Micro、HID、ACK、心跳、诊断、重连、退出
释放和 fixture 回放，并额外覆盖统一模型/分配器及十键预览；最后一次完整
运行是 187 项、0 failures。独立固件 C 测试覆盖协议、诊断、控制、租约、
Agent Key 和 fail-open。具体命令及结果记录在
[`docs/VERIFICATION.zh-CN.md`](docs/VERIFICATION.zh-CN.md)，能力对照在
[`docs/MIGRATION_AND_CAPABILITY_MATRIX.zh-CN.md`](docs/MIGRATION_AND_CAPABILITY_MATRIX.zh-CN.md)。

真键盘、ChatGPT 重启、Bluetooth RF 时序、睡眠唤醒、刷固件、正式签名/公
证和无 QMK/工具链的干净机器验证仍需在 macOS 真机完成。构建脚本当前只做
ad-hoc 签名，不宣称 notarization。`plan.md` 保留为完整开发计划。

## 隐私与安全

应用只解释任务选择需要的保留 Agent Key usage，不保存或上传普通按键、
prompt、transcript、标题或路径。回放 fixture 只包含六槽规范化状态、
generation、selected 和时间戳。输入损坏、ACK 缺失、传输断开、租约过期或
退出时都会释放接管，让键盘回到 NuPhy 普通行为。
