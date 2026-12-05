# 与 AI 协作构建或移植固件

[English](AI_FIRMWARE_GUIDE.en.md)

先确定轨道：当前十键方案使用 `firmware/air60-v2-enhanced` QMK 源码；
`firmware/air60-v2` 是旧官方二进制补丁轨道。两者的协议、恢复基线和产物不能混用。
具体命令与实机矩阵只在 [开发规范](DEVELOPMENT_STANDARD.zh-CN.md) 和对应固件 README 维护。

## 构建当前 Air60 V2 ANSI 候选的请求模板

```text
在 NuphyMicro 仓库中检查并构建 Air60 V2 ANSI enhanced 候选。
读取 AGENTS.md、docs/README.md、开发规范和 firmware/air60-v2-enhanced/README.md。
核对固定 QMK 版本与工具链，按变更运行 Swift/C 测试和完整 QMK diagnostics on/off 构建。
保留 Caps Lock、普通输入、租约 fail-open、旧版本协商和有限轮询 TTL。
报告行为变化、测试结果、绝对产物路径、准确型号、build ID、SHA-256 和尚未实测的项目。
本次授权包括检查、修复和构建，不包括刷写。
```

## 移植到其他型号

指定准确型号、ANSI/ISO 布局及 QMK/NuPhy IO 轨道。先检查该型号的官方源码、
恢复镜像、HID descriptor、matrix/LED 拓扑和无线桥接能力，记录版本与哈希。
不复用 Air60 的固定地址、灯索引或镜像。先定义该型号可支持的状态/输入/租约语义，
再选择协议；所有动画留在固件，不能为动画持续传帧或永久加速 RF 轮询。

新型号需要自己的源码或经验证补丁、测试、产物名、恢复路径与分阶段实机验收。
没有这些证据时只称移植候选，不宣称正式支持。

## 刷写边界

修改或构建不隐含刷写授权。执行前需用户明确授权，并核对实际设备型号/布局、
候选 SHA-256、恢复镜像、必要的 VIA 备份及唯一匹配 DFU 目标。授权在当前会话中已明确给出时，
无需重复索要固定格式口令；型号、产物或目标发生变化时重新确认范围。

刷写后按开发规范检查普通输入、Caps Lock、USB/BLE、状态、短按/长按、断连、睡眠与 TTL，
记录具体 App/固件版本。失败时保留证据并恢复匹配的官方镜像，不把构建成功当成实机通过。
