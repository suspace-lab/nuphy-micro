# 文档索引

当前工作树基线：2026-09-05。USB/BLE 十键 v3（包括 responsive 修订）为自动测试与构建通过的候选，
尚未完成硬件验收。不要将 NuphyBar 六键历史实测记录套用到该候选。

| 要解决的问题 | 维护入口 |
| --- | --- |
| 安装、运行、产品范围 | [中文 README](../README.zh-CN.md) / [English README](../README.md) |
| 开发约束与验证命令 | [AGENTS.md](../AGENTS.md)、[开发规范](DEVELOPMENT_STANDARD.zh-CN.md) |
| 当前架构、迁移边界与能力 | [能力矩阵](MIGRATION_AND_CAPABILITY_MATRIX.zh-CN.md) |
| 状态来源、Hooks、优先级和回退 | [Monitoring Sources](MONITORING_SOURCES.zh-CN.md) |
| 键盘、来源、设置与待验收交互 | [UI 说明](UI_SETTINGS_SHELL.zh-CN.md) |
| USB 十键 packet、ACK 与 sparse mask | [Lighting v3](LIGHTING_PROTOCOL_V3.zh-CN.md) |
| BLE bit 2 基础十键协议 | [BLE v3 基础](BLE_TEN_KEY_IMPLEMENTATION.zh-CN.md) |
| BLE bit 3 增量、绑定、快速事件与十键 proof | [BLE responsive v3](BLE_RESPONSIVE_V3.zh-CN.md) |
| 已退役六键协议历史与 RF 约束 | [Agent Wire v2 / legacy](AGENT_WIRE_PROTOCOL.zh-CN.md)、[回归保护](ENHANCED_V2_REGRESSION_GUARDS.zh-CN.md) |
| 诊断证据、承载差异和隐私 | [可观测性规范](OBSERVABILITY_AND_DIAGNOSTICS.zh-CN.md) |
| 已执行检查、候选哈希及未验证项 | [验证记录](VERIFICATION.zh-CN.md) |
| 固件构建与型号移植 | [enhanced README](../firmware/air60-v2-enhanced/README.md)、[AI 协作指南](AI_FIRMWARE_GUIDE.zh-CN.md) / [English](AI_FIRMWARE_GUIDE.en.md) |

## 文档维护边界

协议字节布局只在对应协议文档维护；验证次数和当前候选哈希集中在验证记录。
README 描述使用方式，AGENTS 提供导航，开发规范定义约束，避免复制成多个版本。
功能尚未实现或未经实测时明确标注，不把计划写成现有能力。

已移除被现有模型与协议取代的 Huginn 根计划、初始 Codex 固件计划和旧 Keys/Source UX 计划。
交互现状与待验收项合并到 UI 说明，原始已跟踪计划可从 Git 历史查询。

## 历史证据

以下记录保留具体排障和实测依据，不是当前实现规范：

- [2026-08 Air60 工程记录](archive/AIR60_V2_AGENT_LIGHT_ENGINEERING_NOTES.zh-CN.md)
- [2026-08 可观测性实测记录](archive/OBSERVABILITY_IMPLEMENTATION_STATUS.zh-CN.md)
- [2026-08 Codex Micro 接入研究](archive/CODEX_MICRO_FEASIBILITY.zh-CN.md)
- [旧 v0.5.8](releases/v0.5.8.md)、[旧 v0.5.9](releases/v0.5.9.md)

旧版本名称、固件哈希及时间数据保留原值，不随新候选覆盖。
