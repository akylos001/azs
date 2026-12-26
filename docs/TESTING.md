# AZS 测试

## 自动化测试

```bash
zig build test
```

| 目录 | 内容 |
|---|---|
| `tests/unit/desktop_test.zig` | `.desktop` 解析、隐藏条目、Exec 引号与字段码、应用扫描、终端包装、模糊搜索排序 |
| `tests/unit/config_test.zig` | 配置默认值、解析、非法值、范围限制、文件加载、主题切换 |
| `tests/unit/status_test.zig` | 伪造 sysfs 下的电池、网络、亮度解析；wpctl/pactl/amixer 输出解析；时钟格式；niri 工作区 JSON |
| `tests/unit/notification_test.zig` | 通知队列、替换、过期、删除、勿扰、历史上限、标记清理 |
| `tests/ui/render_test.zig` | 帧缓冲填充、裁剪、alpha 混合、圆角、预乘、布局、文本输入、列表、滑块、字体渲染、面板命中测试 |
| `tests/integration/shell_test.zig` | 离屏渲染全部界面、启动器输入过滤与键盘导航、主题覆盖、无显示器时连接失败、D-Bus 服务启动 |

测试入口为仓库根目录的 `test_root.zig`（Zig 不允许模块导入其根目录之外的文件）。

## 无显示器检查

```bash
./zig-out/bin/azs --check
./zig-out/bin/azs --preview /tmp/azs-prev   # 生成 panel/launcher/control_center/notifications/toasts/wallpaper .ppm
```

## 在 Arch Linux + Niri 上的手工验收（对应规范 4.3）

| # | 步骤 | 预期 |
|---|---|---|
| 1 | 在 Niri 中运行 `azs` | 顶部显示面板，窗口不会被面板遮挡（exclusive zone） |
| 2 | 打开启动器，输入关键字，Enter | 列表实时过滤，选中应用启动 |
| 3 | `notify-send "Hello" "World"` | 右上角弹出通知，通知中心可查看、删除、清除 |
| 4 | 控制中心调节音量；查看网络与工作区 | 音量变化，面板状态同步；工作区圆点反映 niri 当前工作区 |
| 5 | 修改 `~/.config/azs/config` 的 `theme`，`kill -HUP $(pidof azs)`；或在控制中心切换主题 | 主题切换生效 |
| 6 | 退出 Niri 或 `kill azs` | AZS 正常退出，无残留进程 |

记录：AZS 版本、Zig 版本、内核版本、GPU/CPU/内存、步骤、预期与实际结果、日志。

## 本机验证记录（构建机，Debian 13，Zig 0.17.1）

- `zig build -Doptimize=ReleaseSafe` 成功。
- `zig build test`：48 个测试全部通过（在设置了 `WAYLAND_DISPLAY` 的环境中，“无显示器连接失败”用例会跳过）。
- 在 headless labwc（wlroots，支持 layer-shell）中运行：面板、壁纸、启动器正常显示；`wtype` 输入可过滤应用；输入命令并回车可启动；`dbus-send` 发送的通知会弹出；SIGTERM / SIGINT 正常退出；合成器退出后 AZS 随之退出。
- 尚未在真实 Niri 会话中验证，需由 Akylos 在 Arch Linux 上完成。
