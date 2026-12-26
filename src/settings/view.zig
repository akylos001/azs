//! System & Device Settings panel: sidebar tabs and content pages.
const std = @import("std");
const canvas_mod = @import("../ui/canvas.zig");
const font_mod = @import("../ui/font.zig");
const theme_mod = @import("../theme/theme.zig");
const widgets = @import("../ui/widgets.zig");
const icons = @import("../ui/icons.zig");
const model = @import("model.zig");
const status = @import("../panel/status.zig");
const metrics = @import("../panel/metrics.zig");

pub const Rect = canvas_mod.Rect;
pub const Canvas = canvas_mod.Canvas;

pub const panel_width: i32 = 760;
pub const panel_height: i32 = 520;
pub const sidebar_width: i32 = 190;
pub const tab_height: i32 = 44;
pub const tab_top: i32 = 64;

pub const Tab = enum(u8) { display = 0, network = 1, sound = 2, hardware = 3, power = 4 };
pub const tab_count = 5;

pub fn tabName(t: Tab, cjk: bool) []const u8 {
    return switch (t) {
        .display => if (cjk) "显示与外观" else "Display & Appearance",
        .network => if (cjk) "网络与蓝牙" else "Network & Bluetooth",
        .sound => if (cjk) "声音设备" else "Sound & Audio",
        .hardware => if (cjk) "输入与硬件" else "Input & Hardware",
        .power => if (cjk) "电源与会话" else "Power & Session",
    };
}

pub const Action = union(enum) {
    none,
    tab: Tab,
    scale_auto,
    scale: u8, // tenths? use index
    bar: i32,
    theme_dark,
    theme_light,
    wifi_toggle,
    bt_toggle,
    sink: usize,
    volume_down,
    volume_up,
    volume_mute,
    volume_slider,
    suspend_,
    reboot,
    poweroff,
    logout,
    close,
};

pub const Hit = struct { action: Action, rect: Rect };

pub const Hits = struct {
    items: [64]Hit = undefined,
    len: usize = 0,
    panel: Rect = .{ .x = 0, .y = 0, .w = 0, .h = 0 },
    volume_slider: Rect = .{ .x = 0, .y = 0, .w = 0, .h = 0 },

    pub fn add(self: *Hits, a: Action, r: Rect) void {
        if (self.len >= self.items.len) return;
        self.items[self.len] = .{ .action = a, .rect = r };
        self.len += 1;
    }

    pub fn hit(self: *const Hits, x: i32, y: i32) Action {
        var i = self.len;
        while (i > 0) {
            i -= 1;
            if (self.items[i].rect.contains(x, y)) return self.items[i].action;
        }
        return .none;
    }
};

/// Sidebar tab rectangle for tab index `i`, relative to panel origin.
pub fn tabRect(panel: Rect, i: usize) Rect {
    return .{ .x = panel.x + 10, .y = panel.y + tab_top + @as(i32, @intCast(i)) * (tab_height + 4), .w = sidebar_width - 20, .h = tab_height };
}

pub fn tabAt(panel: Rect, x: i32, y: i32) ?Tab {
    var i: usize = 0;
    while (i < tab_count) : (i += 1) {
        if (tabRect(panel, i).contains(x, y)) return @fromBackingInt(@intCast(i));
    }
    return null;
}

pub const State = struct {
    tab: Tab = .display,
    hover: Action = .none,
    scroll: i32 = 0,
    panel: Rect = .{ .x = 0, .y = 0, .w = 0, .h = 0 },

    interfaces: model.List = .{},
    wifi: model.Radio = .unknown,
    wifi_nets: model.List = .{},
    bt: model.Radio = .unknown,
    bt_devices: model.List = .{},
    sinks: model.List = .{},
    audio_backend: model.AudioBackend = .none,
    source_buf: [96]u8 = @splat(0),
    source_len: usize = 0,
    inputs: model.List = .{},
    cpu_buf: [128]u8 = @splat(0),
    cpu_len: usize = 0,
    gpu_buf: [128]u8 = @splat(0),
    gpu_len: usize = 0,
    kernel_buf: [80]u8 = @splat(0),
    kernel_len: usize = 0,
    disk: model.Disk = .{},
    uptime: u64 = 0,
    mem: metrics.Memory = .{},

    confirm: Action = .none,
    confirm_until: i64 = 0,

    output_w: i32 = 0,
    output_h: i32 = 0,
    output_scale: i32 = 1,

    pub fn refresh(self: *State, alloc: std.mem.Allocator) void {
        model.readInterfaces(alloc, &self.interfaces);
        self.wifi = model.wifiRadio(alloc);
        model.wifiNetworks(alloc, &self.wifi_nets);
        self.bt = model.bluetoothState(alloc);
        model.bluetoothDevices(alloc, &self.bt_devices);
        self.audio_backend = model.readSinks(alloc, &self.sinks);
        const src = model.defaultSource(alloc, &self.source_buf);
        self.source_len = src.len;
        model.readInputDevices(alloc, &self.inputs);
        self.cpu_len = model.cpuModel(alloc, &self.cpu_buf).len;
        self.gpu_len = model.gpuName(alloc, &self.gpu_buf).len;
        self.kernel_len = model.kernelRelease(&self.kernel_buf).len;
        self.disk = model.diskRoot();
        self.uptime = model.uptimeSeconds(alloc);
        if (@import("../sys.zig").readFile(alloc, "/proc/meminfo", 1 << 16)) |txt| {
            defer alloc.free(txt);
            self.mem = metrics.parseMeminfo(txt);
        } else |_| {}
    }
};

pub const DrawArgs = struct {
    cv: *Canvas,
    font: *font_mod.Font,
    theme: *const theme_mod.Theme,
    state: *State,
    cjk: bool,
    scale_setting: f32, // 0 = auto
    effective_scale: f32,
    bar_height: i32,
    volume: status.Volume,
};

fn button(a: DrawArgs, hits: *Hits, action: Action, r: Rect, label: []const u8, active: bool) void {
    const th = a.theme;
    var bg = if (active) th.accent else th.surface_alt;
    if (std.meta.eql(a.state.hover, action) and !active) bg = th.hover;
    a.cv.fillRoundedRect(r, th.corner_radius_small, bg);
    a.font.drawTextCentered(a.cv, r, label, if (active) th.accent_foreground else th.foreground);
    hits.add(action, r);
}

fn caption(a: DrawArgs, x: i32, y: i32, text: []const u8, col: canvas_mod.Color) void {
    _ = a.font.drawTextCenteredY(a.cv, x, .{ .x = x, .y = y, .w = 400, .h = 24 }, text, col);
}

fn row(a: DrawArgs, x: i32, y: i32, w: i32, left: []const u8, right: []const u8, highlight: bool) void {
    const th = a.theme;
    const r = Rect{ .x = x, .y = y, .w = w, .h = 30 };
    a.cv.fillRoundedRect(r, 6, if (highlight) th.surface_alt else 0x00000000);
    _ = a.font.drawTextCenteredY(a.cv, x + 10, r, left, th.foreground);
    const rw = a.font.textWidth(right);
    _ = a.font.drawTextCenteredY(a.cv, x + w - rw - 10, r, right, th.muted);
}

/// Draws the settings panel centered on a fullscreen transparent backdrop.
pub fn draw(a: DrawArgs) Hits {
    const cv = a.cv;
    const th = a.theme;
    const st = a.state;
    var hits = Hits{};
    cv.clear(0x00000000);
    const b = cv.bounds();
    const pw = @min(panel_width, b.w - 16);
    const ph = @min(panel_height, b.h - 16);
    const P = Rect{ .x = @divTrunc(b.w - pw, 2), .y = @divTrunc(b.h - ph, 2), .w = pw, .h = ph };
    st.panel = P;
    hits.panel = P;
    (widgets.Popup{ .rect = P }).draw(cv, th);

    // sidebar
    cv.fillRoundedRect(.{ .x = P.x + 1, .y = P.y + 1, .w = sidebar_width, .h = ph - 2 }, th.corner_radius, th.surface_alt);
    _ = a.font.drawTextCenteredY(cv, P.x + 20, .{ .x = P.x, .y = P.y + 16, .w = sidebar_width, .h = 36 }, if (a.cjk) "系统设置" else "Settings", th.foreground);
    var i: usize = 0;
    while (i < tab_count) : (i += 1) {
        const t: Tab = @fromBackingInt(@intCast(i));
        const r = tabRect(P, i);
        const active = st.tab == t;
        if (active) {
            cv.fillRoundedRect(r, th.corner_radius_small, th.accent);
        } else if (std.meta.eql(st.hover, Action{ .tab = t })) {
            cv.fillRoundedRect(r, th.corner_radius_small, th.hover);
        }
        _ = a.font.drawTextCenteredY(cv, r.x + 14, r, tabName(t, a.cjk), if (active) th.accent_foreground else th.foreground);
        hits.add(.{ .tab = t }, r);
    }

    const cx = P.x + sidebar_width + 24;
    const cw = P.w - sidebar_width - 48;
    var y = P.y + 20;
    _ = a.font.drawTextCenteredY(cv, cx, .{ .x = cx, .y = y, .w = cw, .h = 32 }, tabName(st.tab, a.cjk), th.foreground);
    y += 46;
    const old_clip = cv.clip;
    cv.clip = old_clip.intersect(.{ .x = P.x + sidebar_width, .y = P.y, .w = P.w - sidebar_width, .h = ph });
    defer cv.clip = old_clip;
    y -= st.scroll;

    switch (st.tab) {
        .display => drawDisplay(a, &hits, cx, y, cw),
        .network => drawNetwork(a, &hits, cx, y, cw),
        .sound => drawSound(a, &hits, cx, y, cw),
        .hardware => drawHardware(a, cx, y, cw),
        .power => drawPower(a, &hits, cx, y, cw),
    }
    return hits;
}

fn drawDisplay(a: DrawArgs, hits: *Hits, cx: i32, y0: i32, cw: i32) void {
    const st = a.state;
    const th = a.theme;
    var y = y0;
    var buf: [128]u8 = undefined;
    const res = std.fmt.bufPrint(&buf, "{d} × {d}", .{ st.output_w, st.output_h }) catch "";
    row(a, cx, y, cw, if (a.cjk) "分辨率" else "Resolution", res, true);
    y += 34;
    var sbuf: [64]u8 = undefined;
    const sc = std.fmt.bufPrint(&sbuf, "{d:.2}x  (wl_output {d})", .{ a.effective_scale, st.output_scale }) catch "";
    row(a, cx, y, cw, if (a.cjk) "当前缩放" else "Current scale", sc, true);
    y += 46;

    caption(a, cx, y, if (a.cjk) "界面缩放" else "UI scale", th.muted);
    y += 28;
    const labels = [_][]const u8{ if (a.cjk) "自动" else "Auto", "1.0x", "1.5x", "2.0x" };
    const vals = [_]f32{ 0, 1.0, 1.5, 2.0 };
    const bw = @divTrunc(cw - 3 * 8, 4);
    for (labels, vals, 0..) |lb, v, k| {
        const r = Rect{ .x = cx + @as(i32, @intCast(k)) * (bw + 8), .y = y, .w = bw, .h = 34 };
        const active = @abs(a.scale_setting - v) < 0.01;
        const act: Action = if (k == 0) .scale_auto else .{ .scale = @intCast(k) };
        button(a, hits, act, r, lb, active);
    }
    y += 50;

    caption(a, cx, y, if (a.cjk) "状态栏高度" else "Top bar height", th.muted);
    y += 28;
    const bl = [_][]const u8{ if (a.cjk) "紧凑 (32)" else "Compact (32)", if (a.cjk) "标准 (36)" else "Standard (36)", if (a.cjk) "宽大 (44)" else "Large (44)" };
    const bh = [_]i32{ 32, 36, 44 };
    const bw2 = @divTrunc(cw - 2 * 8, 3);
    for (bl, bh, 0..) |lb, h, k| {
        const r = Rect{ .x = cx + @as(i32, @intCast(k)) * (bw2 + 8), .y = y, .w = bw2, .h = 34 };
        button(a, hits, .{ .bar = h }, r, lb, a.bar_height == h);
    }
    y += 50;

    caption(a, cx, y, if (a.cjk) "主题" else "Theme", th.muted);
    y += 28;
    const bw3 = @divTrunc(cw - 8, 2);
    button(a, hits, .theme_dark, .{ .x = cx, .y = y, .w = bw3, .h = 34 }, if (a.cjk) "深色" else "Dark", th.mode == .dark);
    button(a, hits, .theme_light, .{ .x = cx + bw3 + 8, .y = y, .w = bw3, .h = 34 }, if (a.cjk) "浅色" else "Light", th.mode == .light);
}

fn radioText(r: model.Radio, cjk: bool) []const u8 {
    return switch (r) {
        .on => if (cjk) "已开启" else "on",
        .off => if (cjk) "已关闭" else "off",
        .unavailable => if (cjk) "不可用" else "unavailable",
        .unknown => if (cjk) "未知" else "unknown",
    };
}

fn drawNetwork(a: DrawArgs, hits: *Hits, cx: i32, y0: i32, cw: i32) void {
    const st = a.state;
    const th = a.theme;
    var y = y0;
    caption(a, cx, y, if (a.cjk) "网络接口" else "Network interfaces", th.muted);
    y += 28;
    if (st.interfaces.len == 0) {
        row(a, cx, y, cw, if (a.cjk) "没有检测到网络接口" else "No network interfaces", "", false);
        y += 32;
    }
    for (st.interfaces.slice()) |*it| {
        row(a, cx, y, cw, it.textA(), it.textB(), true);
        y += 32;
    }
    y += 10;
    caption(a, cx, y, "Wi-Fi", th.muted);
    const wr = Rect{ .x = cx + cw - 90, .y = y - 4, .w = 90, .h = 30 };
    if (st.wifi == .on or st.wifi == .off) {
        button(a, hits, .wifi_toggle, wr, if (st.wifi == .on) (if (a.cjk) "关闭" else "Turn off") else (if (a.cjk) "开启" else "Turn on"), st.wifi == .on);
    }
    y += 28;
    if (st.wifi == .unavailable) {
        row(a, cx, y, cw, if (a.cjk) "nmcli 不可用或没有 Wi-Fi" else "nmcli unavailable or no Wi-Fi", "", false);
        y += 32;
    } else {
        row(a, cx, y, cw, if (a.cjk) "Wi-Fi 状态" else "Wi-Fi status", radioText(st.wifi, a.cjk), true);
        y += 32;
        for (st.wifi_nets.slice()[0..@min(st.wifi_nets.len, 5)]) |*n| {
            row(a, cx, y, cw, n.textA(), n.textB(), n.flag);
            y += 32;
        }
    }
    y += 10;
    caption(a, cx, y, if (a.cjk) "蓝牙" else "Bluetooth", th.muted);
    const br = Rect{ .x = cx + cw - 90, .y = y - 4, .w = 90, .h = 30 };
    if (st.bt == .on or st.bt == .off) {
        button(a, hits, .bt_toggle, br, if (st.bt == .on) (if (a.cjk) "关闭" else "Turn off") else (if (a.cjk) "开启" else "Turn on"), st.bt == .on);
    }
    y += 28;
    if (st.bt == .unavailable) {
        row(a, cx, y, cw, if (a.cjk) "bluetoothctl 不可用或没有蓝牙适配器" else "bluetoothctl unavailable or no adapter", "", false);
    } else {
        row(a, cx, y, cw, if (a.cjk) "蓝牙状态" else "Bluetooth status", radioText(st.bt, a.cjk), true);
        y += 32;
        for (st.bt_devices.slice()[0..@min(st.bt_devices.len, 4)]) |*d| {
            row(a, cx, y, cw, d.textA(), d.ident(), false);
            y += 32;
        }
    }
}

fn drawSound(a: DrawArgs, hits: *Hits, cx: i32, y0: i32, cw: i32) void {
    const st = a.state;
    const th = a.theme;
    var y = y0;
    var vbuf: [64]u8 = undefined;
    const vt = if (!a.volume.available) (if (a.cjk) "音量：不可用" else "Volume: unavailable") else if (a.volume.muted) (if (a.cjk) "音量：静音" else "Volume: muted") else std.fmt.bufPrint(&vbuf, "{s}{d}%", .{ if (a.cjk) "音量：" else "Volume: ", a.volume.percent }) catch "";
    caption(a, cx, y, vt, th.foreground);
    y += 30;
    button(a, hits, .volume_down, .{ .x = cx, .y = y, .w = 36, .h = 30 }, "-", false);
    button(a, hits, .volume_up, .{ .x = cx + cw - 36 - 80 - 8, .y = y, .w = 36, .h = 30 }, "+", false);
    button(a, hits, .volume_mute, .{ .x = cx + cw - 80, .y = y, .w = 80, .h = 30 }, if (a.volume.muted) (if (a.cjk) "取消静音" else "Unmute") else (if (a.cjk) "静音" else "Mute"), a.volume.muted);
    const vs = Rect{ .x = cx + 46, .y = y, .w = cw - 46 - 36 - 80 - 8 - 12, .h = 30 };
    (widgets.Slider{ .value = @intCast(@min(a.volume.percent, 100)) }).draw(a.cv, th, vs);
    hits.add(.volume_slider, vs.inset(-4));
    hits.volume_slider = vs;
    y += 46;

    caption(a, cx, y, if (a.cjk) "输出设备（点击切换）" else "Output devices (click to switch)", th.muted);
    y += 28;
    if (st.sinks.len == 0) {
        row(a, cx, y, cw, if (a.cjk) "没有找到音频服务（wpctl / pactl）" else "No audio server found (wpctl / pactl)", "", false);
        y += 32;
    }
    for (st.sinks.slice(), 0..) |*s, k| {
        const r = Rect{ .x = cx, .y = y, .w = cw, .h = 32 };
        const hov = std.meta.eql(st.hover, Action{ .sink = k });
        a.cv.fillRoundedRect(r, 6, if (s.flag) th.accent else if (hov) th.hover else th.surface_alt);
        _ = a.font.drawTextCenteredY(a.cv, cx + 10, r, s.textA(), if (s.flag) th.accent_foreground else th.foreground);
        if (s.flag) {
            const t = if (a.cjk) "默认" else "default";
            _ = a.font.drawTextCenteredY(a.cv, cx + cw - a.font.textWidth(t) - 10, r, t, th.accent_foreground);
        }
        hits.add(.{ .sink = k }, r);
        y += 36;
    }
    y += 10;
    const src = st.source_buf[0..st.source_len];
    row(a, cx, y, cw, if (a.cjk) "默认输入 / 麦克风" else "Default input / microphone", if (src.len > 0) src else (if (a.cjk) "未知" else "unknown"), true);
}

fn drawHardware(a: DrawArgs, cx: i32, y0: i32, cw: i32) void {
    const st = a.state;
    const th = a.theme;
    var y = y0;
    caption(a, cx, y, if (a.cjk) "键盘与鼠标" else "Keyboards & mice", th.muted);
    y += 28;
    if (st.inputs.len == 0) {
        row(a, cx, y, cw, if (a.cjk) "没有检测到输入设备" else "No input devices detected", "", false);
        y += 32;
    }
    for (st.inputs.slice()[0..@min(st.inputs.len, 6)]) |*d| {
        row(a, cx, y, cw, d.textA(), d.textB(), true);
        y += 32;
    }
    y += 10;
    caption(a, cx, y, if (a.cjk) "硬件概览" else "Hardware summary", th.muted);
    y += 28;
    row(a, cx, y, cw, "CPU", st.cpu_buf[0..st.cpu_len], true);
    y += 32;
    var mb: [64]u8 = undefined;
    const mt = std.fmt.bufPrint(&mb, "{d:.1} / {d:.1} GiB ({d}%)", .{ @as(f64, @floatFromInt(st.mem.total_kb -| st.mem.avail_kb)) / 1048576.0, @as(f64, @floatFromInt(st.mem.total_kb)) / 1048576.0, st.mem.usedPercent() }) catch "";
    row(a, cx, y, cw, if (a.cjk) "内存" else "Memory", mt, true);
    y += 32;
    row(a, cx, y, cw, "GPU", st.gpu_buf[0..st.gpu_len], true);
    y += 32;
    var db: [64]u8 = undefined;
    const dt = std.fmt.bufPrint(&db, "{d:.1} / {d:.1} GiB", .{ @as(f64, @floatFromInt(st.disk.used_kb)) / 1048576.0, @as(f64, @floatFromInt(st.disk.total_kb)) / 1048576.0 }) catch "";
    row(a, cx, y, cw, if (a.cjk) "磁盘 /" else "Disk /", dt, true);
    y += 32;
    row(a, cx, y, cw, if (a.cjk) "内核" else "Kernel", st.kernel_buf[0..st.kernel_len], true);
    y += 32;
    var ub: [64]u8 = undefined;
    const ut = std.fmt.bufPrint(&ub, "{d}h {d}m", .{ st.uptime / 3600, (st.uptime % 3600) / 60 }) catch "";
    row(a, cx, y, cw, if (a.cjk) "运行时间" else "Uptime", ut, true);
}

fn drawPower(a: DrawArgs, hits: *Hits, cx: i32, y0: i32, cw: i32) void {
    const st = a.state;
    var y = y0 + 6;
    const h: i32 = 46;
    const confirming_reboot = std.meta.eql(st.confirm, Action.reboot);
    const confirming_off = std.meta.eql(st.confirm, Action.poweroff);
    button(a, hits, .suspend_, .{ .x = cx, .y = y, .w = cw, .h = h }, if (a.cjk) "挂起" else "Suspend", false);
    y += h + 10;
    button(a, hits, .reboot, .{ .x = cx, .y = y, .w = cw, .h = h }, if (confirming_reboot) (if (a.cjk) "再次点击确认重启" else "Click again to reboot") else (if (a.cjk) "重启" else "Reboot"), confirming_reboot);
    y += h + 10;
    button(a, hits, .poweroff, .{ .x = cx, .y = y, .w = cw, .h = h }, if (confirming_off) (if (a.cjk) "再次点击确认关机" else "Click again to power off") else (if (a.cjk) "关机" else "Power off"), confirming_off);
    y += h + 10;
    button(a, hits, .logout, .{ .x = cx, .y = y, .w = cw, .h = h }, if (a.cjk) "退出桌面" else "Log out", false);
}
