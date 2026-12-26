# AZS 设计说明

## 视觉

- 参考 Noctalia 的交互理念：顶部状态栏 + 浮层式启动器、通知中心、控制中心。
- 深色主题：深蓝黑背景、蓝紫强调色 `#7aa2f7`；浅色主题：浅灰背景、蓝色强调色 `#3b6fe0`。
- `auto` 主题：本地时间 19:00–07:00 使用深色，其余时间使用浅色。
- 圆角由 `corner_radius` 控制，弹窗带柔和阴影。

## 面板布局

- 左侧：启动器按钮、工作区圆点（当前工作区拉长并使用强调色）。
- 中间：日期、星期（中文字体可用时显示中文星期）与时间。
- 右侧：网络、音量、电池、通知铃铛（有未读时显示红点）、控制中心按钮。

## 启动器

- 搜索范围：名称、通用名称、注释、desktop id、Exec。
- 评分：子序列匹配，连续匹配、单词开头、前缀、完全匹配加分；名称子串命中优先。
- 支持中文名称与注释（按 UTF-8 字节匹配）。
- 无结果时，Enter 将输入作为命令执行（按参数拆分，不经过 shell）。

## 通知

- 遵循 freedesktop.org Desktop Notifications 规范 1.2：`Notify`、`CloseNotification`、`GetCapabilities`、`GetServerInformation`、`NotificationClosed`。
- 弹窗按优先级排序（critical → normal → low），同级按时间倒序，最多同时显示 4 条。
- 普通通知默认 6 秒后进入历史；critical 通知不自动消失。
- 勿扰模式只弹出 critical 通知。

## 控制中心

所有控制都通过用户权限下的标准工具或服务完成：`wpctl` / `pactl` / `amixer`、`brightnessctl`、`nmcli`、`powerprofilesctl`、`loginctl`。AZS 不直接以特权写硬件。

## 安全

- 启动应用时解析 Exec 为参数数组并 `execvp`，不调用 `sh -c`。
- 不依赖 root；`--check` 会在以 root 运行时给出警告。
