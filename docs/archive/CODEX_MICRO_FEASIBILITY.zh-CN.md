# Codex Micro 只读接入可行性记录

> 历史记录：NuphyBar 2026-08 的实验与实机证据。文中“当前”、常量、路径和 UI 均指记录当时，
> 不代表 NuphyMicro 当前工作树，也不能作为十键 v3 已实机验证的依据。
> 当前入口见 [文档索引](../README.md)，验证范围见 [验证记录](../VERIFICATION.zh-CN.md)。

> 记录日期：2026-08-27
> 结论：**Native Shim 已作为显式启用的实验状态源实现；旧 Codex Hook 与 stable-v7 仍保留回退。**
> 范围：进程内合成 Micro、原生六槽状态接收与现有聚合灯光接入。

## 已由官方文档确认

OpenAI 的 [Codex Micro 文档](https://learn.chatgpt.com/docs/features/codex-micro) 当前确认：

- Codex Micro 与 ChatGPT Desktop 配合，USB-C 和蓝牙均可连接；
- ChatGPT 检测设备后提供 `Settings > Codex Micro`，macOS 需要 Input Monitoring；
- 六个 Agent Key 可跟随任务，状态为 `Idle / Thinking / Complete / Requires input / Error / No assigned chat`；
- 状态色依次为白、蓝、绿、琥珀、红、熄灭，选中任务在原状态色上脉冲；
- ChatGPT 会在通信丢失后自动重试；
- 官方兼容设备是 Codex Micro 与 Creator Micro 2。

## 官方仍未公开

截至记录日期，上述公开文档没有给出以下第三方接口：

- macOS App 可订阅六槽任务状态的 SDK、通知或 IPC API；
- HID VID/PID、Report Descriptor、Report ID、字段布局或握手；
- 设备发现与身份认证规则；
- 协议版本、兼容承诺、重同步和错误处理规范；
- 第三方键盘模拟兼容设备的许可与分发政策。

仓库现在把社区观察到的 Report `0x06`、63/64-byte 分帧和 `v.oai.thstatus` 放在独立的 `CodexMicroCommunityProtocol.swift` 中，并明确标为非官方实验接口。Native Shim 会在被它启动的 ChatGPT 进程内合成兼容设备描述，但不会向 macOS 注册系统级 HID，也不会修改 ChatGPT 应用文件。`LightingProtocolV2.swift` 仍是 **NuphyBar App 与未来 enhanced 固件之间的新协议**，不是 Codex Micro 协议。

## 开源互操作证据

本实现主要参考 MIT 许可的 [FreeMicro](https://github.com/eliBenven/freemicro)，并用 [Codex Micro Open](https://github.com/arthurcolle/codex-micro-open) 和 [Codex Micro Lab](https://github.com/42libft/codex-micro-lab) 交叉核对。社区项目报告的共同接口事实是：

- vendor usage page `0xFF00`、Report ID `6`；
- USB 为 63-byte buffer，BLE 的 IOKit 路径为带 Report ID 前缀的 64-byte buffer；
- opcode/channel `2`，一个 frame 最多承载 61-byte UTF-8，消息以 CRLF 结束；
- `v.oai.thstatus` 的参数是六个 `{id,c,b,e,s,sk,sa}` 条目；
- 状态颜色为 `#FFFFFF / #304FFE / #00FF4C / #FF6D00 / #FF0033`；
- selected 槽保持原色并使用 breath effect `4`、speed `0.4`；未分配槽为 color/brightness/effect 全零。

这些项目声明在自有真实硬件上验证，但仍属于社区逆向结果，可能随 ChatGPT Desktop 或设备固件版本变化。NuphyBar 的解码器因此只接受完整、唯一、可识别的六槽快照；未知颜色、未知 effect、重复槽、坏长度、超限缓存会进入 incompatible，而不是猜测状态。

## 已交付的只读探针

`codex-micro-probe` 只枚举当前进程可见的 HID 描述信息，不打开单个设备、不注册按键动作、不发送 Output/Feature Report，也不读取任务内容。

```bash
swift run codex-micro-probe --filter "Micro"
```

它也能离线重放去标识的社区 Report 6 捕获。文件每行一个 63/64-byte 十六进制 frame，可包含 `#` 注释行：

```bash
swift run codex-micro-probe --decode-hex-file capture.txt
```

输出只包含 generation、六槽粗粒度状态和 selected 槽；其他 RPC 的参数会在解码时丢弃。输入文件上限为 5 MB，内部重组缓冲区上限为 16 KiB。

建议分别在以下场景保存输出并注明 ChatGPT Desktop 版本、macOS 版本、连接方式与时间：

1. Micro 未连接；
2. USB-C 连接且 ChatGPT 未启动；
3. USB-C 连接且 ChatGPT 已启动；
4. 蓝牙连接且 ChatGPT 未启动；
5. 蓝牙连接且 ChatGPT 已启动；
6. 睡眠唤醒与 ChatGPT 重启之后。

探针的 JSON 只包含 registry ID、VID/PID、厂商/产品名、transport、usage page/usage 与最大报告长度。不要提交序列号、任务标题、提示词、回复正文或其他个人数据。

## 已验证的 Native Shim 接入

单纯 IOHIDManager 枚举仍不能窃听另一个进程写给物理设备的 Output Report。NuphyBar 现在采用 [maxxspotter/codex-micro-app](https://github.com/maxxspotter/codex-micro-app) 已验证的进程内 Native Shim 路线：

- 用户在 NuphyBar 中明确启动 Native Shim；
- NuphyBar 退出已运行的 ChatGPT，并用 `NODE_OPTIONS=--require=preload.cjs` 重新启动一次；
- preload 仅在该 ChatGPT 进程内包装 `node-hid` 与 HID topology watcher，加入合成 Micro 描述；
- `FakeHIDAsync` 通过权限为 `0600` 的本地 Unix socket 与 NuphyBar 通信；
- ChatGPT 原生 Micro 通道写出的 `v.oai.thstatus` 进入已有的有界六槽解码器；
- 停止 shim 时终止这一实例并以普通方式重新打开 ChatGPT。

这不是系统级虚拟 HID：macOS 和其他 App 看不到新增设备，因此不需要 `com.apple.developer.hid.virtual.device` entitlement。代价是它依赖 ChatGPT 当前的 Electron、`node-hid` 和 topology watcher 加载方式，ChatGPT 更新可能要求兼容性修复。

shim 默认关闭，不会自动退出或重启 ChatGPT。启用时，状态源门控文件会让旧 Codex Hook 暂停写入，避免两个 Codex 来源竞争；其他 Agent Hook 不受影响。断开、停止、失败和 App 退出都会清除六槽记录并释放门控。

系统级虚拟设备仍有发布障碍：macOS 26 的 `IOHIDUserDeviceCreateWithProperties` 需要 Apple 限制性 entitlement；Native Shim 通过进程内适配绕开这一系统级设备要求。

## 已完成的安全接口

- `CodexMicroSnapshot`：严格六槽完整快照、稳定会话 ID、公开状态到 `AgentEvent` 的映射；
- `CodexMicroCommunityProtocol`：有长度和缓冲上限的 Report 6/CRLF 重组、JSON 消毒、完整六槽与 selected 解码；
- `CodexMicroSource`：只读、transport-neutral 的同步/连接/不兼容/断连状态及原子清理；
- `CodexMicroShimDeviceServer`：单客户端 Unix socket、64-byte Report 6 双向传输、状态/版本握手回复与 Agent Key 发送；
- `CodexMicroShimLauncher`：显式退出/重启 ChatGPT、注入资源定位、停止后普通重启；
- `CodexStateSourceGate`：Native Shim 活跃时仅抑制旧 Codex Hook；
- `LightingPacketV2`：16-byte 固定长度、版本、类型、feature flags、generation、selected、六槽 3-bit 打包、aggregate、租约与 CRC-8；
- `EnhancedLightingStateMachine`：仅合法完整快照进入 active；heartbeat 只续租；旧/重复世代无效；disable、坏包、断连、睡眠和 5 秒租约到期全部 fail-open 到 ordinary；
- stable-v7、现有 2-byte BLE Output Report、Codex Hook 和其他 Provider 均未修改。

验证命令：

```bash
swift test
```

## 阶段结论

Native Shim 已打通“ChatGPT 原生六槽 → NuphyBar → enhanced Air60 USB/蓝牙固件”的完整开发路径。它仍属于随 ChatGPT 内部实现变化的实验兼容层，不应表述为 OpenAI 官方 API。USB 使用 VIA Raw HID 能力探测与五秒租约；蓝牙使用标准 LED Output Report 紧凑帧、CRC-8 与十五秒租约。2.4G 暂不宣称支持。剩余工作是用户执行最终真机刷写与场景验收。
