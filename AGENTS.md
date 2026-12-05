# NuphyMicro 开发入口

本仓库是 macOS Swift App 与 NuPhy Air60 V2 ANSI 固件项目。先读 [文档索引](docs/README.md)，
再按改动范围阅读 [开发规范](docs/DEVELOPMENT_STANDARD.zh-CN.md)。不必将所有历史记录载入上下文。

## 代码地图

- `Sources/AgentLightCore`：状态源、聚合、分配与协议纯模型。
- `Sources/AgentLightHID`：HID 编解码、能力协商、传输与恢复。
- `Sources/AgentLightApp`：SwiftUI、AppModel 与状态源/设备编排。
- `Tests`：对应 Swift 测试；`script`：App 构建与打包。
- `firmware/air60-v2-enhanced`：当前 enhanced QMK 源码、纯 C 测试及构建脚本。
- `firmware/air60-v2`：独立的旧二进制补丁轨道；不能代替 enhanced 十键固件。
- `firmware/upstream`：固定版本上游依赖；不要把临时构建补丁留在其中。

## 工作约定

- 开始先检查 `git status`，保留已有及并行任务的修改，不覆盖无关文件。
- Codex Micro 的六个原生槽与十个物理键是不同模型；设备能力必须协商，不能由 UI 推断。
- 状态源不写 HID；渲染缓存不决定输入接管。协议两端、失败恢复测试与规范一起更新。
- BLE responsive v3 区分绑定 generation 与状态 revision；普通状态更新不能使有效绑定失效。
- 丢包、坏包不得部分提交或续租；断连、release、TTL 维持普通键盘 fail-open。
- 测试/构建命令及最低范围只在开发规范维护。文档改动验证链接、命令和差异即可；
  行为改动按受影响层运行测试，固件改动还需完整 QMK 构建。
- 修改/构建不包含刷写授权；刷写需用户明确授权及匹配型号、镜像和恢复路径。
- 不提交生成物、恢复镜像、用户配置、普通按键或任务正文日志。
- `docs/archive` 和旧发布记录只提供历史证据；当前能力看能力矩阵，实测声明看验证记录。
