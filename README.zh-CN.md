# NuphyMicro

[English](README.md) · [文档索引](docs/README.md)

NuphyMicro 是从 NuphyBar 独立出来的 macOS 菜单栏应用，将 Codex / Claude Code
任务状态映射到 NuPhy Air60 V2 ANSI 的数字键和状态灯。产品名为 **Nuphy Micro**，
bundle identifier 为 `com.qiaosu.NuphyMicro`。

当前工作树包含 USB/BLE 十键 v3 与 responsive 修订，均为构建验证候选，尚未完成实机验收。
仅支持 V3：协商失败或不支持 V3 时所有键保持普通输入；App 与固件需配套更新。

## 当前功能

- Codex Micro Native Shim 接收原生六槽和 selected 状态；内建 Hooks 接入 Codex、Claude Code。
- 可选外部 CCAM、CodeIsland；所有来源持续接收数据，每个 Agent 使用最高优先级可用来源的整组任务。
  断连或事件过期后自动回退，恢复后切回，不混合多个来源的任务。
- 十键逐键分配，新配置默认为前六键 Codex、后四键 Claude Code；旧配置保留接管范围。
  未协商 V3 的设备不接收任务状态，Provider 满额时展示溢出。
- 键盘页点键查看详情，选择 Agent 后连续分配或拖放；支持完成、撤销、Esc 退出。
  Keyboard Default 释放接管，只读任务不提供任务切换按钮。
- 亮度、数字键灯与状态条开关，电量/充电遥测，ACK、心跳、重连和租约释放。
- BLE responsive v3 区分绑定与状态版本，单键 delta 和完整校正保留有效按键授权；
  快速事件与 500ms 长按等待重叠。无线时延仍需实测。

Hooks 安装器提供七种 Agent 的管理入口；当前统一任务消费支持 Codex 与 Claude Code。
安装器幂等合并自有条目，不覆盖第三方配置；明确卸载的 Hook 不会在下次启动静默装回。
不内嵌 Huginn、Python、uv 或 CCAM 服务。详见 [来源说明](docs/MONITORING_SOURCES.zh-CN.md)。

## 数据流与兼容性

```text
Codex Micro / Native Hooks / 外部 CCAM / CodeIsland
    → MonitorRegistry → 按 Provider 选来源 → 聚合与分配 → AppModel
    → USB: Lighting v3 十键
    → BLE: responsive v3 / 基础 v3
    → Air60 V2 ANSI enhanced 固件
```

Codex Micro 的六槽是来源容量，物理十键是产品容量，任务切换通过当前映射返回原生槽。
状态源不写 HID，固件根据已提交状态本地渲染动画。坏包保留上一份有效状态且不续租；
断连、明确释放或租约到期恢复普通键盘输入和灯效。

USB/BLE 共用旧路径 `~/Library/Application Support/AgentLight/transmission.lock`，
防止 NuphyBar 与 NuphyMicro 交错发送。当前 App 不依赖旧 `AgentLight/state.json`；
回放和 shim 日志位于 `~/Library/Application Support/NuphyMicro`。

## 构建与使用

需要 macOS 14+、Xcode / Swift 6.1。

```bash
swift test
swift build -c release --product NuphyMicro
./script/build_app.sh "$PWD/dist/NuphyMicro.app"
./script/build_and_run.sh run
```

App 检查 Input Monitoring 权限；返回系统设置授权后会重新检查并刷新连接。
在设置中启用增强模式，并明确启动 Codex Native Shim；启动/停止 shim 会重启 Desktop。
Shim 依赖进程内私有集成，属于实验兼容层；上游变化可能需要适配。
来源排序与 Hook 管理位于顶层“来源”页。

## 固件与验证

```bash
./firmware/air60-v2-enhanced/test.sh
git submodule update --init firmware/upstream/qmk_firmware
git -C firmware/upstream/qmk_firmware submodule update --init \
  lib/chibios lib/chibios-contrib lib/printf
./firmware/air60-v2-enhanced/build.sh
```

QMK 构建需要 ARM 工具链；步骤见 [enhanced README](firmware/air60-v2-enhanced/README.md)。
构建不包含刷写。只使用准确匹配 Air60 V2 ANSI 的镜像并保留官方恢复镜像。
`firmware/air60-v2` 是独立的旧二进制补丁轨道，不提供当前十键功能；不宣称 2.4G 或其他型号支持。

测试结果、当前固件哈希、旧实测边界和待验证项统一见 [验证记录](docs/VERIFICATION.zh-CN.md)。
编码时间不是实测延迟，候选构建也不是发布支持声明。App 打包默认 ad-hoc 签名，不宣称正式公证。

## 隐私

任务操作只解释保留的 Agent Key 报告，不记录普通按键。诊断与 replay 仅保留规范化状态、
版本、时间及必要协议证据，不写入提示词、回复正文或任务标题；旧完整诊断与十键只读 proof
的范围见 [可观测性说明](docs/OBSERVABILITY_AND_DIAGNOSTICS.zh-CN.md)。
