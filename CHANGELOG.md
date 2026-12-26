# Changelog

## 0.1.0 — 2026-12-25

首个可测试版本（对应 AZRNOS 桌面规范 V1.1 阶段 0 / 阶段 1）。

- 建立独立、自包含的 `azs` 仓库与 Zig 0.17.1 构建流程，构建时调用 `wayland-scanner` 处理内置协议 XML。
- Wayland 客户端：`wl_compositor`、`wl_shm`、`wl_seat`（pointer / keyboard + xkbcommon）、`wl_output`、`zwlr_layer_shell_v1`，双缓冲共享内存。
- 内部 UI：ARGB8888 软件渲染、圆角、alpha 混合、布局、基础控件、FreeType + Fontconfig 中文文本与点阵回退。
- 顶部面板：时钟、电池、网络、音量、工作区、启动器 / 通知 / 控制中心按钮；背景层壁纸。
- 应用启动器：`.desktop` 扫描、模糊搜索、键盘与鼠标操作、无 shell 启动。
- 通知：freedesktop.org 通知 D-Bus 服务、弹窗、历史、优先级、勿扰。
- 控制中心：音量、亮度、网络 / Wi-Fi、电源模式、主题、勿扰、会话操作。
- 主题与配置：dark / light / auto，`~/.config/azs/config`，SIGHUP 重新加载。
- CLI：`--help`、`--version`、`--config`、`--theme`、`--check`、`--launcher`、`--preview`。
- 测试：单元、UI、集成测试；Arch PKGBUILD。
