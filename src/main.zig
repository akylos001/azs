//! AZS - AZRNOS Shell. Entry point, CLI parsing and the Wayland event loop.
const std = @import("std");
const c = @import("c");
const build_options = @import("build_options");
const sys = @import("sys.zig");
const wl = @import("wayland/client.zig");
const shell_mod = @import("shell.zig");
const config_mod = @import("config/config.zig");
const theme_mod = @import("theme/theme.zig");
const status = @import("panel/status.zig");
const desktop = @import("launcher/desktop.zig");
const font_mod = @import("ui/font.zig");
const canvas_mod = @import("ui/canvas.zig");

pub const version = build_options.version;

const help_text =
    \\AZS - AZRNOS Shell (desktop shell for Niri and AZC)
    \\
    \\Usage: azs [options]
    \\
    \\Options:
    \\  -h, --help              Show this help
    \\  -V, --version           Show version
    \\      --config <path>     Use configuration file (default: ~/.config/azs/config)
    \\      --theme <mode>      Override theme: dark | light | auto
    \\      --check             Self-check system status readers, app scanner, theme/config
    \\                          and font discovery without needing a display
    \\      --launcher          Start with the application launcher open
    \\      --preview <dir>     Render panel/launcher/control center/notifications to PPM
    \\                          images in <dir> without a display (for UI inspection)
    \\
    \\Runtime: needs a Wayland compositor with wlr-layer-shell (Niri or AZC).
    \\
;

const Options = struct {
    config_path: ?[]const u8 = null,
    theme: ?theme_mod.Mode = null,
    check: bool = false,
    launcher: bool = false,
    settings: bool = false,
    preview: ?[]const u8 = null,
};

fn writeOut(comptime fmt: []const u8, args: anytype) void {
    var buf: [4096]u8 = undefined;
    const s = std.fmt.bufPrint(&buf, fmt, args) catch return;
    _ = sys.c.write(1, s.ptr, s.len);
}

fn logFile(msg: []const u8) void {
    const fd = sys.c.open("/tmp/azs.log", 1 | 0o100 | 0o2000, @as(c_uint, 0o644)); // WRONLY|CREAT|APPEND
    if (fd < 0) return;
    defer _ = sys.c.close(fd);
    _ = sys.c.write(fd, msg.ptr, msg.len);
}

fn writeErr(comptime fmt: []const u8, args: anytype) void {
    var buf: [4096]u8 = undefined;
    const s = std.fmt.bufPrint(&buf, fmt, args) catch return;
    _ = sys.c.write(2, s.ptr, s.len);
    logFile(s);
}

var stop_flag: bool = false;

fn onSignal(_: c_int) callconv(.c) void {
    stop_flag = true;
}

extern "c" fn signal(sig: c_int, handler: *const fn (c_int) callconv(.c) void) usize;

pub fn main(init: std.process.Init) !void {
    const alloc = init.gpa;
    const args = try init.minimal.args.toSlice(init.arena.allocator());
    var opts = Options{};
    var i: usize = 1;
    while (i < args.len) : (i += 1) {
        const a = args[i];
        if (std.mem.eql(u8, a, "--help") or std.mem.eql(u8, a, "-h")) {
            writeOut("{s}", .{help_text});
            return;
        } else if (std.mem.eql(u8, a, "--version") or std.mem.eql(u8, a, "-V")) {
            writeOut("azs {s}\n", .{version});
            return;
        } else if (std.mem.eql(u8, a, "--config")) {
            i += 1;
            if (i >= args.len) {
                writeErr("azs: --config requires a path\n", .{});
                std.process.exit(2);
            }
            opts.config_path = args[i];
        } else if (std.mem.startsWith(u8, a, "--config=")) {
            opts.config_path = a["--config=".len..];
        } else if (std.mem.eql(u8, a, "--theme") or std.mem.startsWith(u8, a, "--theme=")) {
            var v: []const u8 = undefined;
            if (std.mem.startsWith(u8, a, "--theme=")) {
                v = a["--theme=".len..];
            } else {
                i += 1;
                if (i >= args.len) {
                    writeErr("azs: --theme requires dark|light|auto\n", .{});
                    std.process.exit(2);
                }
                v = args[i];
            }
            opts.theme = theme_mod.Mode.parse(v) orelse {
                writeErr("azs: invalid theme '{s}' (expected dark, light or auto)\n", .{v});
                std.process.exit(2);
            };
        } else if (std.mem.eql(u8, a, "--check")) {
            opts.check = true;
        } else if (std.mem.eql(u8, a, "--settings")) {
            opts.settings = true;
        } else if (std.mem.eql(u8, a, "--launcher")) {
            opts.launcher = true;
        } else if (std.mem.eql(u8, a, "--preview")) {
            i += 1;
            if (i >= args.len) {
                writeErr("azs: --preview requires a directory\n", .{});
                std.process.exit(2);
            }
            opts.preview = args[i];
        } else {
            writeErr("azs: unknown option '{s}'\nTry 'azs --help'.\n", .{a});
            std.process.exit(2);
        }
    }

    var cfg = config_mod.Config{};
    var path_buf: [1024]u8 = undefined;
    const cfg_path: ?[]const u8 = opts.config_path orelse config_mod.defaultPath(&path_buf);
    var load_result = config_mod.LoadResult{ .loaded = false };
    if (cfg_path) |p| {
        load_result = config_mod.load(alloc, p, &cfg) catch |e| blk: {
            writeErr("azs: cannot read config {s}: {s}\n", .{ p, @errorName(e) });
            if (opts.config_path != null) std.process.exit(1);
            break :blk .{ .loaded = false };
        };
        if (!load_result.loaded and opts.config_path != null) {
            writeErr("azs: config file not found: {s}\n", .{p});
            std.process.exit(1);
        }
    }

    if (opts.check) {
        runCheck(alloc, &cfg, cfg_path, load_result, opts.theme);
        return;
    }

    var sh = shell_mod.Shell.init(alloc, cfg, opts.theme);
    defer sh.deinit();
    sh.open_launcher_on_start = opts.launcher;
    sh.open_settings_on_start = opts.settings;
    if (cfg_path) |p| sh.setConfigPath(p);

    if (opts.preview) |dir| {
        try runPreview(alloc, &sh, dir);
        return;
    }

    runShell(alloc, &sh) catch |e| {
        switch (e) {
            error.NoWaylandDisplay => writeErr("azs: cannot connect to a Wayland display (is WAYLAND_DISPLAY set? are you inside Niri/AZC?)\n", .{}),
            error.NoLayerShell => writeErr("azs: compositor does not support zwlr_layer_shell_v1\n", .{}),
            else => writeErr("azs: fatal error: {s}\n", .{@errorName(e)}),
        }
        std.process.exit(1);
    };
}

fn runShell(alloc: std.mem.Allocator, sh: *shell_mod.Shell) !void {
    const events = wl.Events{
        .ctx = sh,
        .draw = shell_mod.Shell.draw,
        .pointer_motion = shell_mod.Shell.pointerMotion,
        .pointer_button = shell_mod.Shell.pointerButton,
        .pointer_axis = shell_mod.Shell.pointerAxis,
        .pointer_leave = shell_mod.Shell.pointerLeave,
        .key = shell_mod.Shell.key,
        .closed = shell_mod.Shell.closed,
    };
    const client = try wl.Client.connect(alloc, events);
    defer client.disconnect();
    sh.client = client;
    sh.dbus = @import("notification/dbus.zig").Server.start(&sh.store);
    sh.dbus.?.bind();
    if (!sh.dbus.?.owned) std.log.warn("org.freedesktop.Notifications is owned by another daemon; using internal notification store only", .{});
    sh.loadApps();
    sh.refreshStatus();
    if (sys.getenv("AZS_PREVIEW_WIDTH")) |pw| {
        const w = std.fmt.parseInt(i32, pw, 10) catch 1920;
        sh.output_w = w;
        sh.output_h = @divTrunc(w * 9, 16);
        sh.applyScale();
    }
    try sh.setupSurfaces();

    _ = signal(2, onSignal); // SIGINT
    _ = signal(15, onSignal); // SIGTERM
    _ = signal(13, onSignalIgnore); // SIGPIPE
    _ = signal(1, onReload); // SIGHUP: reload config

    while (sh.running and !stop_flag) {
        if (reload_flag) {
            reload_flag = false;
            reloadConfig(alloc, sh);
        }
        const timeout = sh.tick();
        client.renderDirty();
        if (!client.prepareRead()) {
            var rbuf: [256]u8 = undefined;
            writeErr("azs: exiting (prepareRead): {s}\n", .{client.formatDisconnectReason(&rbuf)});
            break;
        }
        var fds: [2]sys.PollFd = .{
            .{ .fd = client.fd(), .events = sys.POLLIN, .revents = 0 },
            .{ .fd = sh.dbus.?.fd() orelse -1, .events = sys.POLLIN, .revents = 0 },
        };
        const pr = sys.c.poll(&fds, 2, timeout);
        if (pr > 0 and fds[0].revents & sys.POLLIN != 0) {
            client.readAndDispatch();
        } else {
            client.cancelRead();
        }
        if (fds[0].revents & (sys.POLLHUP | sys.POLLERR) != 0) {
            var rbuf: [256]u8 = undefined;
            writeErr("azs: exiting (poll HUP/ERR): {s}\n", .{client.formatDisconnectReason(&rbuf)});
            break;
        }
        if (client.disconnected) {
            var rbuf: [256]u8 = undefined;
            writeErr("azs: exiting (disconnected): {s}\n", .{client.formatDisconnectReason(&rbuf)});
            break;
        }
        if (pr > 0 and fds[1].fd >= 0) {
            if (sh.dbus.?.dispatch()) {
                sh.updateToastsPublic();
                if (sh.notif_surface) |s| s.dirty = true;
                if (sh.panel) |s| s.dirty = true;
            }
        } else if (fds[1].fd >= 0) {
            sh.dbus.?.flushClosed();
        }
    }
    client.flush();
}

fn onSignalIgnore(_: c_int) callconv(.c) void {}

var reload_flag: bool = false;
fn onReload(_: c_int) callconv(.c) void {
    reload_flag = true;
}

fn reloadConfig(alloc: std.mem.Allocator, sh: *shell_mod.Shell) void {
    var path_buf: [1024]u8 = undefined;
    const p = config_mod.defaultPath(&path_buf) orelse return;
    var cfg = config_mod.Config{};
    _ = config_mod.load(alloc, p, &cfg) catch return;
    sh.cfg = cfg;
    sh.theme_mode = cfg.theme;
    var t = theme_mod.Theme.resolve(cfg.theme, status.now().hour);
    t.corner_radius = cfg.corner_radius;
    if (cfg.accent) |ac| t.setAccent(ac);
    sh.theme = t;
    sh.font.setSize(cfg.font_size);
    sh.store.default_timeout_ms = cfg.notification_timeout_ms;
    if (sh.panel) |s| {
        c.zwlr_layer_surface_v1_set_size(s.layer_surface, 0, @intCast(cfg.bar_height));
        const place = shell_mod.Shell.panelPlacement(cfg.bar_height, shell_mod.Shell.underNiri());
        c.zwlr_layer_surface_v1_set_exclusive_zone(s.layer_surface, place.exclusive_zone);
        c.zwlr_layer_surface_v1_set_margin(s.layer_surface, place.margin_top, 0, 0, 0);
    }
    if (sh.client) |cl| cl.redrawAll();
}

fn runCheck(alloc: std.mem.Allocator, cfg: *const config_mod.Config, cfg_path: ?[]const u8, lr: config_mod.LoadResult, theme_override: ?theme_mod.Mode) void {
    writeOut("AZS {s} self-check\n", .{version});
    writeOut("  zig target: linux, libc linked\n", .{});
    writeOut("  uid: {d}{s}\n", .{ sys.c.getuid(), if (sys.c.getuid() == 0) " (warning: running as root is not recommended)" else "" });
    writeOut("  config: {s} ({s})\n", .{ cfg_path orelse "(no HOME)", if (lr.loaded) "loaded" else "not found, using defaults" });
    if (lr.loaded) writeOut("  config warnings: {d} unknown keys, {d} bad values\n", .{ lr.report.unknown_keys, lr.report.bad_values });
    const mode = theme_override orelse cfg.theme;
    const theme = theme_mod.Theme.resolve(mode, status.now().hour);
    writeOut("  theme: {s} -> {s}, accent #{x:0>6}, corner radius {d}\n", .{ mode.name(), theme.mode.name(), theme.accent & 0xffffff, cfg.corner_radius });
    writeOut("  font size: {d}, bar height: {d}\n", .{ cfg.font_size, cfg.bar_height });

    var font = font_mod.Font.init(alloc, cfg.font_size, cfg.fontFamily());
    defer font.deinit();
    writeOut("  font: {s} [{s}]\n", .{ font.family, font.primaryPath() });
    writeOut("  cjk fallback: {s}\n", .{font.fallbackPath()});
    writeOut("  cjk rendering: {s}\n", .{if (font.supportsCjk()) "yes" else "no (bitmap/latin only)"});
    writeOut("  text engine: {s}\n", .{if (font.hasVectorFont()) "FreeType + Fontconfig" else "built-in bitmap fallback"});

    const clk = status.now();
    var cbuf: [64]u8 = undefined;
    writeOut("  clock: {s}\n", .{status.formatClock(&cbuf, clk, true, cfg.clock_24h, font.supportsCjk())});

    const bat = status.readBattery(alloc, "");
    if (bat.present) {
        writeOut("  battery: {d}%{s}\n", .{ bat.percent, if (bat.charging) " charging" else "" });
    } else writeOut("  battery: not present\n", .{});

    const net = status.readNetwork(alloc, "");
    writeOut("  network: {s} {s}\n", .{ @tagName(net.kind), net.iface() });

    const vol = status.readVolume(alloc);
    if (vol.available) {
        writeOut("  volume: {d}%{s} (via {s})\n", .{ vol.percent, if (vol.muted) " muted" else "", vol.backend });
    } else writeOut("  volume: unavailable (wpctl not found or PipeWire not running)\n", .{});

    const br = status.readBrightness(alloc, "");
    if (br.available) {
        writeOut("  brightness: {d}% ({s})\n", .{ br.percent, br.device[0..br.device_len] });
    } else writeOut("  brightness: no backlight device\n", .{});

    var pbuf: [64]u8 = undefined;
    writeOut("  power profile: {s}\n", .{status.readPowerProfile("", &pbuf) orelse "unavailable"});

    if (status.readNiriWorkspaces(alloc)) |w| {
        writeOut("  workspaces (niri): {d}, active {d}\n", .{ w.count, w.active });
    } else writeOut("  workspaces: niri IPC unavailable\n", .{});

    const apps = desktop.scan(alloc) catch &.{};
    defer desktop.freeApps(alloc, @constCast(apps));
    writeOut("  desktop applications: {d}\n", .{apps.len});
    for (apps[0..@min(apps.len, 5)]) |app| writeOut("    - {s}\n", .{app.name});

    writeOut("  wayland display: {s}\n", .{sys.getenv("WAYLAND_DISPLAY") orelse "(not set)"});
    writeOut("  session bus: {s}\n", .{sys.getenv("DBUS_SESSION_BUS_ADDRESS") orelse "(not set)"});
    writeOut("self-check: OK\n", .{});
}

fn renderTo(sh: *shell_mod.Shell, tag: u32, w: i32, h: i32, path: []const u8) !void {
    const px = try sh.alloc.alloc(canvas_mod.Color, @intCast(w * h));
    defer sh.alloc.free(px);
    var cv = canvas_mod.Canvas.initScaled(px, w, h, sh.scale);
    cv.clear(0x00000000);
    shell_mod.Shell.draw(sh, tag, &cv);
    try cv.writePpm(sh.alloc, path, sh.theme.background);
    writeOut("  wrote {s} ({d}x{d})\n", .{ path, w, h });
}

fn runPreview(alloc: std.mem.Allocator, sh: *shell_mod.Shell, dir: []const u8) !void {
    sys.mkdirP(dir);
    sh.loadApps();
    sh.refreshStatus();
    if (sys.getenv("AZS_PREVIEW_WIDTH")) |pw| {
        const w = std.fmt.parseInt(i32, pw, 10) catch 1920;
        sh.output_w = w;
        sh.output_h = @divTrunc(w * 9, 16);
        sh.applyScale();
    }
    sh.cc.refresh(alloc);
    const now = sys.monotonicMs();
    _ = try sh.store.notify("AZS", 0, "欢迎使用 AZRNOS Shell", "通知遵循 freedesktop 通知规范。", .normal, -1, now);
    _ = try sh.store.notify("电池", 0, "电池电量低", "剩余 15%", .critical, -1, now);
    _ = try sh.store.notify("Firefox", 0, "下载完成", "azs-0.3.0.tar.gz", .low, -1, now);
    var buf: [1024]u8 = undefined;
    writeOut("AZS preview ({s} theme):\n", .{sh.theme.mode.name()});
    try renderTo(sh, shell_mod.tag_wallpaper, 960, 540, try std.fmt.bufPrint(&buf, "{s}/wallpaper.ppm", .{dir}));
    try renderTo(sh, shell_mod.tag_panel, sh.px(1280), sh.px(sh.cfg.bar_height), try std.fmt.bufPrint(&buf, "{s}/panel.ppm", .{dir}));
    try renderTo(sh, shell_mod.tag_launcher, sh.px(1280), sh.px(720), try std.fmt.bufPrint(&buf, "{s}/launcher.ppm", .{dir}));
    try renderTo(sh, shell_mod.tag_control, sh.px(@import("control_center/view.zig").width), sh.px(@import("control_center/view.zig").height), try std.fmt.bufPrint(&buf, "{s}/control_center.ppm", .{dir}));
    try renderTo(sh, shell_mod.tag_notifications, @import("notification/view.zig").center_width, @import("notification/view.zig").center_height, try std.fmt.bufPrint(&buf, "{s}/notifications.ppm", .{dir}));
    sh.settings.refresh(alloc);
    sh.settings.output_w = 3840;
    sh.settings.output_h = 2160;
    try renderTo(sh, shell_mod.tag_settings, sh.px(1280), sh.px(720), try std.fmt.bufPrint(&buf, "{s}/settings.ppm", .{dir}));
    try renderTo(sh, shell_mod.tag_toasts, @import("notification/view.zig").stackSize(3).w, @import("notification/view.zig").stackSize(3).h, try std.fmt.bufPrint(&buf, "{s}/toasts.ppm", .{dir}));
}
