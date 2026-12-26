# Changelog

## 0.2.0 — 2026-12-26

- HiDPI：新增 `ui_scale`（默认 `auto`）。4K 自动 2x，2.5K 自动 1.5x，其余 1x；顶栏、字体、图标、启动器、控制中心、通知和设置面板一起缩放。
- 顶栏：工作区编号、当前窗口标题、完整日期时间、CPU/内存占用、网络名称、音量、通知、设置齿轮和电源按钮；没有电池时不显示电池。
- 系统与设备设置：可从顶栏齿轮、电源按钮、控制中心「系统设置」和启动器「系统设置」打开。包含显示与外观、网络与蓝牙、声音设备、输入与硬件、电源与会话。重启和关机需要点两次确认。

## 0.1.1 — 2026-12-26

真机测试反馈修复。

- 中文显示：按字符做字体回退。主字体缺少字形时，依次查找 Fontconfig 的 `sans-serif:lang=zh-cn`、Noto Sans CJK SC、思源黑体、文泉驿、DejaVu Sans，并读取字体集合的 face index；仍缺失时按字符集动态询问 Fontconfig，并扫描常见中文字体路径。没有任何字体覆盖的字符不再画成方框。
- 顶栏图标：启动器、网络、音量、电池、通知铃铛、控制中心改为内置矢量绘制，不再依赖图标字体。控制中心的减号改为 ASCII `-`。
- 应用图标：解析 `.desktop` 的 `Icon=`，在用户图标目录、hicolor 与常见主题、`/usr/share/pixmaps` 中查找 PNG，用 libpng 解码并平滑缩放到 32×32，结果缓存在内存中。没有 PNG（或只有 SVG）时显示带应用首字的彩色圆角方块。新增依赖 `libpng`。
- 启动器鼠标：启动器改为全屏透明遮罩，面板居中。悬停高亮并选中所在行，左键点击启动并关闭，点击面板外关闭，滚轮滚动列表；方向键、回车、Esc 和输入搜索保持不变。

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
