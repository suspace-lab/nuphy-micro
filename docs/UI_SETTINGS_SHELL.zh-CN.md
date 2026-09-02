# Nuphy Micro Option 页面

Nuphy Micro 不再创建独立设置窗口。所有仍然有效的配置集中在主窗口的
`Option` 页面，菜单栏菜单只保留“打开 Nuphy Micro”和“退出”。

## 当前配置

- **Agent**：显示 Codex Micro Native Shim 状态并提供启动/停止操作。
- **Keyboard**：显示键盘连接与 enhanced 固件状态，提供权限/重新检测、增强模式、
  数字键状态灯、右侧状态条和亮度控制。
- **App**：提供界面语言和登录时启动。

数字键绑定继续由主窗口的 `Agent Keys` 页面负责。旧设置页中的 Huginn 占位、
未启用的分配策略、重复的恢复按钮、传输说明和只读版本卡片不再保留。

## 能力边界

当前核心 wire protocol 仍为六槽。`Agent Keys` 页面只让数字键 `1...6` 参与实际
绑定和灯光预览，未分配或不在活动前缀内的键保持原厂外观。
