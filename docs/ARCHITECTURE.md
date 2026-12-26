# AZS 架构

## 定位

AZS 是运行在 Wayland 合成器（初期为 Niri，最终为 AZC）之上的桌面 Shell 客户端。它不负责窗口合成、DRM/KMS 或用户认证，也不以 root 运行。

```text
            Niri / AZC (Wayland compositor)
                       │  wl_compositor, wl_shm, wl_seat, zwlr_layer_shell_v1
                 src/wayland/client.zig
                       │  draw / pointer / key 事件
                   src/shell.zig  (状态与事件分发)
      ┌────────┬───────┼───────────┬──────────────┐
   panel/   launcher/ notification/ control_center/  theme/ + config/
      └────────┴───────┴─────┬─────┴──────────────┘
                         src/ui/  (Canvas, Font, Layout, Widgets)
                             │
        FreeType / Fontconfig / libdbus / sysfs / wpctl / niri IPC
```

## 模块

| 模块 | 职责 |
|---|---|
| `src/main.zig` | CLI 解析、`--check`、`--preview`、事件循环（poll Wayland fd 与 D-Bus fd）、信号处理 |
| `src/shell.zig` | Shell 状态：各 layer surface 的创建/销毁、绘制分发、输入处理、定时刷新 |
| `src/wayland/client.zig` | 连接合成器、绑定全局对象、layer surface、memfd + wl_shm 双缓冲、seat 输入 |
| `src/ui/canvas.zig` | ARGB8888 软件帧缓冲：矩形、圆角矩形、描边、阴影、渐变、alpha 混合、裁剪 |
| `src/ui/font.zig` | Fontconfig 字体发现（含中文回退）、FreeType 字形缓存、点阵字体回退 |
| `src/ui/layout.zig` | 行 / 列线性布局 |
| `src/ui/widgets.zig` | Button、Label、TextInput、Panel、Popup、List、CheckBox、Switch、Slider |
| `src/panel/` | 状态栏绘制与命中测试；时钟、电池、网络、音量、亮度、电源模式、niri 工作区读取 |
| `src/launcher/` | `.desktop` 解析与扫描、模糊搜索、启动器界面、无 shell 启动 |
| `src/notification/` | 通知队列 / 历史 / 优先级；`org.freedesktop.Notifications` D-Bus 服务；弹窗与通知中心界面 |
| `src/control_center/` | 控制中心状态与非 root 控制接口；控制中心界面 |
| `src/theme/`, `src/config/` | 主题调色板；配置解析与加载 |
| `src/sys.zig` | libc 封装：文件、目录、进程、时间、poll |

## Surface 与层级

| Surface | 层 | 锚点 | 说明 |
|---|---|---|---|
| 壁纸 | background | 四边 | exclusive zone -1 |
| 面板 | top | 上、左、右 | exclusive zone = bar_height |
| 启动器 | overlay | 无（居中） | 独占键盘 |
| 控制中心 / 通知中心 | overlay | 上、右 | on-demand 键盘（Esc 关闭） |
| 通知弹窗 | overlay | 上、右 | 不接收键盘 |

弹窗类 surface 按需创建，关闭时销毁，避免空闲时占用资源。

## 事件循环

1. 处理定时任务（时钟、状态刷新、通知过期）。
2. 重绘标记为 dirty 的 surface。
3. `wl_display_prepare_read` → `poll` Wayland 与 D-Bus fd → 读取并分发。
4. 合成器断开或收到 SIGINT/SIGTERM 时退出；SIGHUP 重新加载配置。

## 构建

`build.zig` 调用 `wayland-scanner` 从 `protocols/` 生成 client header 与 private code，并用 `addTranslateC` 把 C 头文件翻译为 Zig 模块 `c`（Zig 0.17 已移除 `@cImport`）。
