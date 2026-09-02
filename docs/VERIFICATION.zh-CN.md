# NuphyMicro 验证记录

更新时间：2026-09-02

这份记录只写已经在当前工作树执行过的检查；真机和签名服务不可用时明确
标注为未验证，不把静态检查当作实机结论。

## 已执行

### Swift / macOS

```bash
swift test
```

最后一次干净构建后的完整结果为 **252 项、0 failures**。测试覆盖的关键回归包括：

- 六态与 selected 的完整快照、generation 去重和 malformed 输入 fail-closed；
- USB 16-byte Lighting v2 与 BLE Agent Wire v2 的 round-trip、CRC、delta、
  snapshot、configuration、commit proof；
- BLE ACK、battery/charging telemetry、Agent Key 去重、心跳与 LONG WAKE；
- USB/BLE 重连、睡眠唤醒、恢复快照、disable、lease expiry 和退出释放；
- Native Shim Unix socket 的固定报告、亮度代理、回放 fixture；
- 统一任务模型、Provider 分区、sticky、优先级、溢出和十键绑定迁移；
- Native Hooks、Codex Micro、CCAM、CodeIsland 的隔离、筛选和切换；
- 七种 Agent integration 的幂等安装、冲突保护和安全卸载。

本轮 Agent Keys UX 还完成了以下静态与构建验证：

- Agent token 点击后可连续分配多个键，拖放使用实际落点；
- `Keyboard Default` 替代旧 `Unassigned`，旧数据自动迁移；
- Source 使用单一有序列表，`dropEntered` 时实时预览；
- Native Hooks 在 Source 页内展开七个 Agent 的安装状态与操作；
- release `.app` 已重新打包，并通过 `codesign --verify --deep --strict`。

App 的启动入口会在 `applicationDidFinishLaunching` 后检查 Input Monitoring；
权限尚未决定时调用系统授权请求，App 从授权提示或系统设置重新激活时会再次
读取权限并刷新 HID。由于 macOS 不会在首次拒绝后再次显示原生授权框，App
在每次新启动时会显示一次说明和“打开系统设置”按钮；同一次运行不会重复
打扰，键盘页也始终保留“允许访问”入口。

### Enhanced firmware standalone C tests

```bash
./firmware/air60-v2-enhanced/test.sh
```

已通过 protocol、diagnostic、control 两种 diagnostics 编译配置的 standalone
测试。该测试不需要 QMK checkout，覆盖了协议长度/CRC、六槽状态、selected、
ACK、Agent Key、诊断帧、控制帧、租约和 fail-open 分支。

### Release 编译路径

```bash
swift build -c release --product NuphyMicro
./script/build_app.sh "$PWD/dist/NuphyMicro.app"
```

脚本会生成 `NuphyMicro.app`，拷贝 Codex Micro shim 资源，使用
`com.qiaosu.NuphyMicro` 写入 Info.plist，并执行 ad-hoc codesign 与
`codesign --verify --deep --strict`。构建脚本不会打包旧的 `agent-light`
helper、旧图标集或 Huginn/Python sidecar。

## 未能在本环境验证

- 真正的 Air60 V2 ANSI enhanced firmware 刷写和 USB Raw HID 读写；
- Bluetooth LED Output Report 的 RF 时序、输入稳定性、Agent Key 长按以及
  电量/充电遥测；
- ChatGPT Desktop 的退出/重启、Electron `node-hid` 私有协议和 Native Shim
  实际六槽事件；
- macOS Input Monitoring 授权、睡眠唤醒、蓝牙断连/重连以及旧 App 与新 App
  同时存在时的真实跨进程竞争；
- 未安装 Python/uv/Huginn 的干净用户环境（本版本本来不启动 Huginn）；
- Apple Developer 正式签名、notarization、Gatekeeper 安装和 DMG 分发。

## 手工验收清单（下一步真机）

1. 仅运行 NuphyMicro，打开 enhanced，确认键盘识别为 Air60 V2 enhanced Raw HID。
2. 启动 Codex Micro Native Shim，确认 ChatGPT 重启后六槽快照和 selected
   在 UI、USB 灯和 BLE 灯上保持一致。
3. 逐项制造 idle、thinking、complete、requiresInput、error、unassigned，
   检查右侧状态灯和六个数字键的亮度/状态。
4. 短按数字键应正常输入；长按受控键只选择对应 Codex 原生槽，不输出数字。
5. 在 USB/Bluetooth 间切换、拔插、睡眠唤醒，确认恢复后只出现一份最新权威
   快照，ACK/心跳重新建立，旧状态不会残留。
6. 停止 shim、关闭 enhanced、退出 App，确认灯光、输入和侧灯回到 NuPhy
   普通逻辑；强制断开或等待 firmware lease 也应 fail-open。
7. 用真实生成的 fixture 执行 replay，确认没有任务标题、prompt、路径或
   普通按键被写入 `NuphyMicro` Application Support。
8. 在 `Agent Keys → Source` 拖动各 Source，确认经过目标行时即时重排，重启后
   顺序保持，且每个 Agent 采用列表中第一个兼容来源。
9. 展开 `Native Hooks`，逐一核对七个 Agent 的真实安装状态；安装与卸载各验证
   一次，并确认用户或第三方 Hook 未被改写、手动卸载在重启后保持。
