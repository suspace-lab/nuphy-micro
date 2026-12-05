# NuphyMicro 验证记录

## App 候选：2026-09-06 长按跳转排障

用户使用连发保护固件，报告任务灯亮、长按无数字输入但不跳转。现场协议日志显示完整
Agent Key 到达 App，多个事件已接受并进入路由；另有绑定/generation 拒绝，不能据此断言
所有长按故障都来自同一原因。App 界面与“切换到任务”按钮复现 Otty 终端定位错误 -10006。

- Otty 分支只执行其字典明确支持的 tab.selected，再激活应用；移除选中标签前后对
  window.miniaturized/index 的写入。Terminal 分支保留原窗口操作。
- 对照本机 `/Applications/Otty.app/Contents/Resources/Otty.sdef` 与
  [Otty AppleScript 文档](https://docs.otty.sh/reference/applescript)，不读取终端正文。
- 排障中发现新的 V3-only App 无法通过 `[126,112]` 发现用户旧候选；App 现在仅在未获
  能力时交替查询原 HELLO `[126,113]`。收到 V3 capability 后仍只运行 V3，V2-only
  回复仍不能授权发送或接管。新固件不需要添加旧状态解析。
- `swift test`：310 项通过；Release App 打包、签名验证、`git diff --check` 通过。
- 已更新 `dist/NuphyMicro.app`，原 App 备份在临时目录。本轮未修改、重建或刷写固件。
- 原生界面确认用户现有固件重新恢复“10 个数字键已同步”；未要求用户重刷。
- 重启会清空仅存内存的 Hook 任务记录。Otty 实际跳转仍需新 Hook 后验证，未将脚本编译
  或协议事件“已接受”视为最终跳转成功。


## 固件候选：2026-09-06 仅运行 V3

代码确认旧启动路径默认 V2，先发六键配置/快照，在 HELLO bit 2 到达后切换 V3；
USB 能力缺失和 BLE V3 恢复失败也保留 V2 回退。本次删除这些运行路径与旧单 usage 输入观察。

- USB 只接受 `NB,3,20` 加十键 capability descriptor；V2 ACK、事件和状态包被拒绝。
- BLE 只发 V3 HELLO `[126,112]` 发现能力；发现不接管、不续状态租约，无任务也能重试。
- 缺失/撤销 V3 能力不发送六键状态。固件不再解码 V2/legacy 状态或运行 compact fallback，
  输入与灯效只读取 V3；诊断请求也不再安装旧六键 owner。
- 保留 Codex Micro 六个原生槽、SAFE/FULL 物理编码，以及只用于历史夹具/诊断格式的纯编解码模型；
  它们不参与运行时协议回退。

验证：`swift test` 309 项通过；`swift build -c release` 通过；
`./firmware/air60-v2-enhanced/test.sh` 全部通过（含 FULL/SAFE 与 diagnostics on/off）。
旧协议成功接管的测试已替换为冷启动零接管、旧包不提交/不续租、旧 release 不影响 V3、
完整 V3 恢复与 TTL fail-open 测试；普通键长按隔离回归继续通过。
两份完整 QMK 构建、`git diff --check`、脚本语法及修改文档的本地链接检查通过。
Swift 首次沙箱构建因缓存目录不可写失败，获工具授权后完整检查成功。

| 配置 | bytes | firmwareBuildId | SHA-256 |
| --- | --- | --- | --- |
| diagnostics=yes | 81084 | 69f3e4c2 | 00463174eec3689d1f5531aefe7b525309cbe86f782e1df1ce7a5bd626aa04f1 |
| diagnostics=no | 70004 | 94fdd929 | 32d8705b7e611707b7219f472aada89475659568ecc746b031c8afbdd6004697 |

诊断版：`firmware/air60-v2-enhanced/build/NuphyMicro-Air60-V2-enhanced.bin`；
无诊断版：`/tmp/NuphyMicro-Air60-V2-enhanced-no-diagnostics.bin`。
构建产物不提交。App 与固件需配套更新；本次未刷写、未安装运行中的 App、尚未实机验证。
实机仍需验证冷启动、睡眠唤醒、App 重启、USB/BLE 切换、普通键长按和 TTL/release。

## 历史候选：2026-09-06 BLE 普通键连发保护

用户报告 BLE 下左右方向键、删除长按会中断。代码发现 ACK/电量/诊断回执在普通键
按住期间仍可注入额外键盘 usage；本次为该干扰路径增加输入隔离，尚未实机确认根因或修复效果。
普通输入开始时撤销当前合成 usage/chord，长按期间暂停额外 key-down，松开后完整重发
被中断的 HELLO/receipt；普通提示和电量 ACK 采用有界 pending 合并。接收、TTL 与 fail-open 不暂停。

验证：

- 固件完整 C 测试通过，包括直接执行生产 keymap 队列/pre-process 的 diagnostics on/off 测试。
- 模拟左右方向、退格、Delete 各持续 60 秒，同时排队 ACK/电量/提示，不产生合成 key-down；
  覆盖完整回执重发、多键、修饰键、NKRO、chord 抢占、会话队列取消和计时器回绕。
- 反向检查：临时移除输入 gate，两种配置都在长按期间的合成 key-down 断言失败。
- `swift test`：321 项通过；`swift build -c release` 通过。首次沙箱运行因编译缓存不可写失败，
  通过工具授权后执行成功；本次未修改 Swift 代码。
- `git diff --check` 与测试脚本语法检查通过。

最终镜像构建信息见本节下方；尚未刷写。硬件验收步骤见
[BLE 普通键长按连发](ENHANCED_V2_REGRESSION_GUARDS.zh-CN.md#8-ble-普通键长按连发)。

两份最终 QMK 完整构建均通过。

| 配置 | bytes | firmwareBuildId | SHA-256 |
| --- | --- | --- | --- |
| diagnostics=yes | 88144 | 7c928230 | 6cdbfe84493e7a0a0e386b5b17ef5e31cbd6fe2946878850d11564d8566e4185 |
| diagnostics=no | 77696 | e2d93dd8 | 1cd29cb850e4f0c949ca600ea737922dcdabbee757f688359e6217f61a492ada |

诊断版：`firmware/air60-v2-enhanced/build/NuphyMicro-Air60-V2-enhanced.bin`；
关闭诊断版：`/tmp/NuphyMicro-Air60-V2-enhanced-repeat-no-diagnostics.bin`。

## App 任务定位候选：2026-09-05

新增非 Micro 宿主定位、Hook 进程上下文与长按事件路由日志。Swift 305 项测试通过，
`script/build_app.sh` Release 构建、ad-hoc 签名及 deep verify 通过；候选位于
`/private/tmp/NuphyMicro-taskfocus/NuphyMicro.app`。没有改动或重新刷写固件。
此版本尚未替换当前运行的 App，终端/桌面实际跳转与蓝牙长按仍需验证。

## 前一候选：2026-09-05 HELLO 回复修复

用户报告已刷十键固件但蓝牙只覆盖前六键；运行 App 日志仍为 v2 heartbeat / proof timeout。
确认固件的 HELLO 接收未安排能力回复，且 legacy snapshot ACK 计数不包含 v2 快照。
修复使用独立 hello_response_pending，由 diagnostics on/off 两种运行循环排队回复。

新增 FULL/SAFE 测试覆盖无快照、半请求、重复发现与 release。移除修复时测试在 pending 断言失败，
修复后完整 C 测试通过；两种 QMK 构建通过，git diff --check 通过。本次未改 Swift 代码。
修复候选尚未刷写，尚不能确认它已消除该键盘上的全部回传异常。

| 配置 | bytes | firmwareBuildId | SHA-256 |
| --- | --- | --- | --- |
| diagnostics=yes | 87856 | 6a04d697 | 490f96c1920407f10893cf1bf2c0b31116914bbb6ec7195a1e2ab5b5edf53e3b |
| diagnostics=no | 77420 | 0c38d93d | add27bd42cef18c380c0276cd8898a467541045c56db37d446a5c20d535645eb |

诊断版另存为 `firmware/air60-v2-enhanced/build/NuphyMicro-Air60-V2-enhanced-hello-fix.bin`，
默认 enhanced.bin 同样已更新。以下旧哈希仅供区分已刷入的前一候选，不能继续作为最新构建哈希。

## 前一轮 responsive 候选：2026-09-05

记录对应 `feature/ten-key-end-to-end` 的十键 responsive v3 修订及当时工作树，包含尚未提交的修改。
这里记录已执行的检查，不将测试/构建推断为硬件通过。后续源码变化后需要重新验证，不能沿用旧哈希。

| 检查 | 已记录结果 |
| --- | --- |
| `swift test --disable-sandbox` | 全部 301 项通过 |
| `swift build -c release --disable-sandbox` | 全部产品构建通过 |
| `bash firmware/air60-v2-enhanced/test.sh` | v2/v3、诊断、控制及 BLE FULL/SAFE，diagnostics on/off 均通过 |
| `bash firmware/air60-v2-enhanced/build.sh` | diagnostics=yes 完整 QMK 构建通过 |
| `NUPHYBAR_DIAGNOSTICS=no bash firmware/air60-v2-enhanced/build.sh firmware/upstream/qmk_firmware /tmp/NuphyMicro-responsive-diagnostics-off.bin` | diagnostics=no 完整 QMK 构建通过 |
| `git diff --check` | 通过 |

Swift 测试覆盖状态源优先级、配置迁移与分配、六键兼容回退、十键 packet、绑定证明、
丢增量后的完整校正、HID 能力撤销、事件 CRC/乱序/超时、长按预发短按隔离及只读诊断证据。
固件测试验证同一语义的 C 实现与跨语言 golden。测试通过不等于无线报告实际转发无损。
`--disable-sandbox` 是该次 SwiftPM 运行参数，不是正常构建的必需条件。

## 前一轮固件产物（已被下方握手修复替代）

两份均为 Air60 V2 ANSI 候选，未刷写；不覆盖任何已发布或历史实测镜像。

| 配置 | bytes | firmwareBuildId | SHA-256 |
| --- | --- | --- | --- |
| diagnostics=yes | 87808 | d368c0cf | 4d9bd94768870ad5f9eff4c140ec61e5c2e37003e7bc3164f56edce90da8c278 |
| diagnostics=no | 77376 | f6f59adc | 1eb8c4f36f675bd397a3a31ce5a18cbb1da7f0efdf67fc07e198ad05cb117be8 |

默认输出为 `firmware/air60-v2-enhanced/build/NuphyMicro-Air60-V2-enhanced.bin`；
关闭诊断产物输出到临时目录。文件名会被后续构建复用，使用前必须核对 SHA-256。
旧 USB/BLE 基础 v3 的 2026-09-04 记录保留在对应协议文档，仅供追溯。

## UI 与打包记录

2026-09-05 UI 工作记录报告 App 测试 107 项及交互检查通过，范围见
[UI 说明](UI_SETTINGS_SHELL.zh-CN.md)。该次没有实体键盘，不能证明硬件灯光或真实任务切换。

2026-09-02 的记录包含 `script/build_app.sh` 与 ad-hoc codesign/deep verify 通过；
它不代表当前 responsive 修订已重新打包或完成正式签名、公证。当前轮次只完成上表 Release 编译。
打包脚本包含 `nuphy-hook-bridge` 与 shim 资源，不内嵌 Huginn/Python sidecar。

## 仍需验证

- 当前候选真实 USB/BLE 十键状态、Agent Key、FULL/SAFE 无线转发与实际延迟；
- 持续状态更新下长按、短按、数字 0、普通输入并发、改绑与租约失效；
- Desktop Native Shim 的真实状态/任务切换、App/键盘重启、睡眠唤醒和软恢复；
- Input Monitoring 授权流程、真实 Hook 安装/卸载/共存与外部来源回退；
- 当前 App 打包、正式签名、公证、Gatekeeper 和干净环境安装；
- 十键只读 State/Render proof 与实体灯效对账，特别是 factory owner 的未知 RGB 边界。

完整硬件矩阵及完成门槛统一见 [开发规范](DEVELOPMENT_STANDARD.zh-CN.md)。
历史六键实测只适用于记录中的 App/固件版本，见 [归档](README.md#历史证据)。

## 文档整理：2026-09-05

本轮仅调整 Markdown：删除旧计划、归档历史证据、合并 UI 说明、同步能力与协议入口。
验证本地 Markdown 文件链接、已删除文件的残留引用、构建脚本产物名称与 `git diff --check`；
不因文档变动重复执行固件构建，也不刷新上述行为测试或实机声明。

## Hook 接收与完成已读修复：2026-09-05

- NativeHookSocketServer 只允许成功启动的 owner 删除 socket，并使用独立锁阻止第二个监听器抢占；标题测试改用隔离路径。此前未启动实例的 deinit 会 unlink 正式 socket，导致真实 Hook 记录停在运行中。
- 完成已读按来源及完成阶段保持；重复快照不重新点绿，新一轮运行或新的 turn_id 清除已读。只有成功执行任务选择才确认已读。
- App supervisor 在能力未知时重试 HELLO，避免启动回包丢失后一直留在六键协议。
- `swift test --disable-sandbox`：307 项通过；Release App 打包并进行 ad-hoc 签名验证。候选安装到本地 `dist/NuphyMicro.app`；重启后已观察到真实 Native Hook 任务重新更新。
- 本轮未修改或刷写固件。完成后实体灯色、蓝牙长按清绿仍需实际按键确认；本地焦点控制对 Terminal/iTerm 按 TTY 选页，其他应用目前仅激活应用，不代表精确定位 Desktop 任务。

## 完成绿灯超时设置：2026-09-06

新增默认 30 秒、0–3600 秒持久设置；0 禁用自动清除。完成阶段计时不受重复快照影响，
自动清除与手动确认共用已读保持。新增超时生命周期与偏好边界测试通过。
并行 Hook 分配任务完成修复后，重新执行全量 Swift 测试：312 项通过。
实体超时灯效尚未实测，App 1 秒检查间隔与 BLE 传输延迟需叠加。
Release 打包与 codesign 验证通过，已安装并启动 `dist/NuphyMicro.app`；原生界面确认设置字段显示默认 30 秒。

## Hook 可选任务分配：2026-09-06

- 键盘页增加最近任务、优先任务、自定义分配，偏好和逐键任务 ID 分别持久化。
- 自动策略覆盖最新任务替换、注意/未读优先、Provider 分区与 Micro 原生槽保留；
  自定义覆盖固定键位、任务缺失/恢复、六键能力边界及空配置释放。
- `swift test`：316 项通过；`swift build -c release` 与 `git diff --check` 通过。
- 自定义任务选择器在 700pt 宽度完成有任务/任务不可用的离屏渲染检查。
- 此轮未刷写固件；实际 USB/BLE 按键选择、布局切换后的灯效和定位仍待实机验收。

## Provider 分区回退修复：2026-09-06

- 修复能力未知或回退六键时进入共享池、将 Claude Code 移到按键 1 的问题。
  自动分配始终保留十键 Provider 分区；旧设备只投影前六键，输入路由拒绝超出协商范围的键。
- 回归覆盖已错误占用 Codex 键位的旧布局、六/十键能力往返、两种 Hook 自动策略、四键容量与溢出。
- 全量 `swift test` 316 项通过；`build_app.sh` Release 构建、打包、签名验证及 `git diff --check` 通过。
- 已更新并重启 `dist/NuphyMicro.app`。原生界面显示十键已同步，1–6 为 Codex、7/8/9/0 为 Claude Code；
  当前只有 Codex 任务，Claude 分区等待新 Hook。未声称本次已验证真实 Claude 事件后的实体键盘长按。

## Claude 终端定位修复：2026-09-06

- 现场 Claude 父进程链为 Otty → login → zsh → claude；旧白名单缺少 `io.appmakes.otty`，
  导致任务显示“仅查看状态”，无法进入定位路由。未读取进程命令行、终端正文或环境转储。
- 对照 CodeIsland TerminalActivator / bridge 和 Otty 本机 scripting dictionary：补充 Otty 宿主，
  TERM_PROGRAM 回退、控制 TTY 查询、TTY 精确定位、窗口去最小化、无效窗口隔离。
  Otty 用 tab.selected 写入选中；其 window.selectedTab 只读，不套用 Terminal 的赋值语句。
- 相同会话的元数据缺失事件保留已有定位；新 SessionStart 或宿主改变清理旧提示。
  长按与 UI 共用路由，定位错误不再误报为 HID 失败。App 增加 Apple Events 用途声明。
- `swift test` 321 项通过，含 Terminal/Otty 脚本编译、Claude 定位适配、元数据保留和重置。
  Release App 打包与 codesign 验证通过，已更新并启动 `dist/NuphyMicro.app`。
- 原生界面确认十键重新同步；当前 Claude 等待新 Hook。真实 Otty 标签定位和物理长按结果
  仍等待用户操作确认，不能将脚本编译通过写成已完成端到端硬件验收。
