# AZS — AZRNOS Shell

当前版本：**0.1.1**

AZS 是 AZRNOS 原生桌面 Shell，使用 Zig 编写，作为独立的 Wayland 客户端运行在合成器之上。
当前阶段（V1.1 规范 · 阶段 1）先在 **Arch Linux + Niri** 上验证，之后运行在 AZC 上。

AZS 自包含：内部自带轻量 UI / 渲染模块，不依赖任何 AZ-UI、AZ-Common 等公共仓库，也不依赖 Noctalia 或其他桌面环境。

## 功能

- **状态栏 / 面板**：通过 `zwlr_layer_shell_v1` 锚定在屏幕顶部并设置 exclusive zone；显示实时时钟（日期、星期、可选秒）、电池（`/sys/class/power_supply`）、网络（`/sys/class/net`）、音量（PipeWire `wpctl`，回退 `pactl` / `amixer`）、工作区圆点（通过 `$NIRI_SOCKET` 查询 niri），以及启动器 / 通知中心 / 控制中心按钮。
- **桌面背景**：background 层的渐变壁纸。
- **应用启动器**：扫描 `~/.local/share/applications`、`$XDG_DATA_DIRS/applications` 下的 `.desktop` 文件，按名称 / 注释 / 命令模糊搜索，Enter 启动；没有匹配时把输入当作命令运行。启动时不经过 shell，避免命令注入。
- **通知中心**：实现 freedesktop.org Desktop Notifications 服务（`org.freedesktop.Notifications`，基于 libdbus），支持接收、弹窗、历史、优先级（low/normal/critical）、替换、过期、单条删除、全部清除、勿扰模式。
- **控制中心**：音量（滑块 / ± / 静音）、亮度（`/sys/class/backlight`，通过 `brightnessctl` 或可写 sysfs）、Wi-Fi（`nmcli`）、电源模式（`platform_profile` / `powerprofilesctl`）、主题切换、勿扰、夜间模式、锁屏 / 挂起 / 注销（logind）。全部以普通用户权限执行。
- **主题与配置**：深色 / 浅色 / 自动主题，从 `~/.config/azs/config` 读取；`SIGHUP` 可重新加载配置。
- **内部 UI**：ARGB8888 软件帧缓冲渲染，支持圆角矩形、alpha 混合、阴影、渐变；布局容器；控件 Button、Label、TextInput、Panel、Popup、List、CheckBox、Switch、Slider；FreeType + Fontconfig 文本渲染，自动查找支持中文的字体，找不到字体时回退到内置 5x7 点阵字体。
- **输入**：`wl_seat` 指针（移动、点击、滚轮）与键盘（`libxkbcommon` 解析 keymap）。

## 依赖

构建依赖（Arch Linux）：

```bash
sudo pacman -S --needed zig wayland wayland-protocols libxkbcommon freetype2 fontconfig dbus
```

本仓库已内置 `protocols/wlr-layer-shell-unstable-v1.xml` 和 `protocols/xdg-shell.xml`，构建时由 `wayland-scanner` 生成代码，可离线构建，不需要安装 wlr-protocols。

运行依赖：`wayland`、`libxkbcommon`、`freetype2`、`fontconfig`、`dbus`，以及支持 `wlr-layer-shell-unstable-v1` 的合成器（Niri 或 AZC）。
可选：`pipewire`（`wpctl`）或 `pulseaudio`（`pactl`）用于音量，`brightnessctl` 用于亮度，`networkmanager`（`nmcli`）用于 Wi-Fi，`power-profiles-daemon` 用于电源模式，`libnotify`（`notify-send`）用于发送测试通知，中文字体如 `noto-fonts-cjk`。

> Zig 版本：本项目使用 **Zig 0.17.1** 构建与测试。Zig 0.17 的 `std` 与 `build.zig` API 与旧版本不同，建议使用相同版本。

## 构建

```bash
cd azs
zig build -Doptimize=ReleaseSafe
# 生成 ./zig-out/bin/azs
```

## 测试

```bash
zig build test          # 单元测试、UI 测试、集成测试
zig fmt --check build.zig test_root.zig src tests

./zig-out/bin/azs --version
./zig-out/bin/azs --check                 # 无需显示器的自检
./zig-out/bin/azs --preview /tmp/azs-prev  # 无需显示器，把各界面渲染成 PPM 图片
```

## 在 Arch Linux + Niri 上运行

1. 安装并进入 Niri 会话（例如在 greetd / TTY 中启动 `niri`）。
2. 在 Niri 的终端（如 `foot`）里运行：

   ```bash
   cd azs
   zig build -Doptimize=ReleaseSafe
   ./zig-out/bin/azs
   ```

   顶部应出现 AZS 状态栏，背景层显示 AZS 壁纸。
3. 交互：
   - 点击左上角方格按钮，或运行 `./zig-out/bin/azs --launcher` 打开启动器；输入文字搜索，`↑`/`↓` 选择，`Enter` 启动，`Esc` 关闭。
   - 点击右上角铃铛打开通知中心；点击滑块图标打开控制中心。
   - 在音量图标上滚动滚轮调节音量，右键 / 中键切换静音。
   - 点击工作区圆点切换 niri 工作区。
4. 测试通知：

   ```bash
   notify-send "Hello" "来自 AZS 的通知"
   notify-send -u critical "Battery low" "15% remaining"
   ```

   如果已有其他通知守护进程（dunst、mako 等），请先关闭它，否则 AZS 只能使用内部通知存储。
5. 自动启动：在 `~/.config/niri/config.kdl` 中加入

   ```kdl
   spawn-at-startup "azs"
   ```

6. 退出：`Ctrl+C`、`kill azs`（SIGTERM），或退出合成器（AZS 会安全退出）。

## 命令行

| 选项 | 说明 |
|---|---|
| `-h`, `--help` | 显示帮助 |
| `-V`, `--version` | 显示版本 |
| `--config <path>` | 指定配置文件（默认 `~/.config/azs/config`） |
| `--theme <dark\|light\|auto>` | 覆盖主题 |
| `--check` | 自检：配置、主题、字体、状态读取、应用扫描（不需要显示器） |
| `--launcher` | 启动时打开应用启动器 |
| `--preview <dir>` | 不连接显示器，把面板、启动器、控制中心、通知渲染为 PPM |

## 配置文件

`~/.config/azs/config`（`key = value`）：

```ini
theme = dark            # dark | light | auto（19:00–07:00 使用深色）
# accent = #7aa2f7
font_family = sans-serif
font_size = 14
bar_height = 34
corner_radius = 12
show_seconds = false
clock_24h = true
wallpaper = true
workspaces = 5          # 无法连接 niri IPC 时显示的工作区数量
launcher_width = 560
notification_timeout = 6
# terminal = foot       # Terminal=true 的应用使用的终端
```

修改后执行 `kill -HUP $(pidof azs)` 重新加载。

## 打包

```bash
cd azs/packaging/arch
makepkg -si
```

## 目录

```text
azs/
├── README.md  CHANGELOG.md
├── build.zig  build.zig.zon  test_root.zig
├── protocols/            # 内置 layer-shell 与 xdg-shell XML
├── docs/                 # ARCHITECTURE.md, DESIGN.md, TESTING.md
├── src/
│   ├── main.zig  shell.zig  sys.zig  c.h
│   ├── wayland/          # layer-shell / shm / seat 客户端
│   ├── ui/               # 帧缓冲渲染、字体、布局、控件
│   ├── panel/            # 状态栏与系统状态读取
│   ├── launcher/         # .desktop 解析、模糊搜索、启动
│   ├── notification/     # 通知存储与 D-Bus 服务、界面
│   ├── control_center/   # 控制中心状态、控制接口、界面
│   ├── theme/  config/
├── tests/ unit/ ui/ integration/
└── packaging/arch/PKGBUILD
```

## 已知限制

- 目前只在第一个输出上创建面板与背景；多显示器独立面板属于高级验收项。
- 系统托盘（StatusNotifier）、图标主题、图片壁纸尚未实现。
- 文本按字形逐个绘制（FreeType），尚未接入 HarfBuzz 复杂文字 shaping。
- 中文输入法协议（text-input-v3）尚未接入，启动器目前接收合成器传来的键盘文本。
