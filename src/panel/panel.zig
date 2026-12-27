//! Top status bar / panel: open applications (left), app menu button (center),
//! clock, network,
//! volume, battery, notification and control center buttons.
const std = @import("std");
const canvas_mod = @import("../ui/canvas.zig");
const font_mod = @import("../ui/font.zig");
const theme_mod = @import("../theme/theme.zig");
const status = @import("status.zig");
const icons = @import("../ui/icons.zig");
const roll_mod = @import("../ui/roll.zig");
const app_icons = @import("../launcher/icons.zig");
const desktop = @import("../launcher/desktop.zig");
const apps_mod = @import("apps.zig");
pub const Roll = roll_mod.Roll;

pub const Rect = canvas_mod.Rect;
pub const Canvas = canvas_mod.Canvas;

pub const Target = union(enum) {
    none,
    launcher,
    clock,
    network,
    volume,
    battery,
    notifications,
    control,
    settings,
    power,
    cpu,
};

pub const LauncherAction = enum { none, toggle_menu, open_terminal };

/// Center app-menu button: left click toggles the app menu, right click opens a terminal.
pub fn launcherAction(button: anytype) LauncherAction {
    return switch (button) {
        .left => .toggle_menu,
        .right => .open_terminal,
        else => .none,
    };
}

/// Horizontal placement of the center app-menu button (logical pixels).
pub fn centerButtonX(bar_w: i32, button_w: i32) i32 {
    return @divTrunc(bar_w - button_w, 2);
}

pub const Hits = struct {
    launcher: Rect = .{ .x = 0, .y = 0, .w = 0, .h = 0 },
    /// Open-application icons on the left (index into open_apps order).
    open_apps: [apps_mod.max_open]Rect = @splat(.{ .x = 0, .y = 0, .w = 0, .h = 0 }),
    open_app_count: usize = 0,
    clock: Rect = .{ .x = 0, .y = 0, .w = 0, .h = 0 },
    network: Rect = .{ .x = 0, .y = 0, .w = 0, .h = 0 },
    volume: Rect = .{ .x = 0, .y = 0, .w = 0, .h = 0 },
    battery: Rect = .{ .x = 0, .y = 0, .w = 0, .h = 0 },
    notifications: Rect = .{ .x = 0, .y = 0, .w = 0, .h = 0 },
    control: Rect = .{ .x = 0, .y = 0, .w = 0, .h = 0 },
    settings: Rect = .{ .x = 0, .y = 0, .w = 0, .h = 0 },
    power: Rect = .{ .x = 0, .y = 0, .w = 0, .h = 0 },

    pub fn hit(self: *const Hits, x: i32, y: i32) Target {
        if (self.launcher.contains(x, y)) return .launcher;
        if (self.notifications.contains(x, y)) return .notifications;
        if (self.power.contains(x, y)) return .power;
        if (self.settings.contains(x, y)) return .settings;
        if (self.control.contains(x, y)) return .control;
        if (self.volume.contains(x, y)) return .volume;
        if (self.network.contains(x, y)) return .network;
        if (self.battery.contains(x, y)) return .battery;
        if (self.clock.contains(x, y)) return .clock;
        return .none;
    }
};

pub const DrawArgs = struct {
    cv: *Canvas,
    font: *font_mod.Font,
    theme: *const theme_mod.Theme,
    clock: status.Clock,
    show_seconds: bool,
    clock_24h: bool,
    cjk: bool,
    battery: status.Battery,
    network: status.Network,
    volume: status.Volume,
    unread: usize,
    dnd: bool,
    launcher_open: bool,
    control_open: bool,
    notif_open: bool,
    hover: Target = .none,
    message: []const u8 = "",
    cpu_percent: u8 = 0,
    mem_percent: u8 = 0,
    /// Open applications (left side).
    apps: []const desktop.App = &.{},
    open_apps: []const usize = &.{},
    icon_cache: ?*app_icons.Cache = null,
    network_label: []const u8 = "",
    settings_open: bool = false,
    /// Optional rolling-number states (number-flow style). Null draws static text.
    rolls: ?*Rolls = null,
    now_ms: i64 = 0,
};

/// Rolling readouts shown in the status bar.
pub const Rolls = struct {
    clock: Roll = .{},
    cpu: Roll = .{},
    mem: Roll = .{},
    volume: Roll = .{},
    battery: Roll = .{},

    pub fn animating(self: *const Rolls, now_ms: i64) bool {
        return self.clock.animating(now_ms) or self.cpu.animating(now_ms) or self.mem.animating(now_ms) or self.volume.animating(now_ms) or self.battery.animating(now_ms);
    }
};

fn drawMaybeRoll(a: DrawArgs, x: i32, r: Rect, txt: []const u8, col: canvas_mod.Color, which: enum { clock, cpu, mem, volume, battery }) i32 {
    const rolls = a.rolls orelse return a.font.drawTextCenteredY(a.cv, x, r, txt, col);
    const roll: *Roll = switch (which) {
        .clock => &rolls.clock,
        .cpu => &rolls.cpu,
        .mem => &rolls.mem,
        .volume => &rolls.volume,
        .battery => &rolls.battery,
    };
    _ = roll.set(txt, a.now_ms);
    return roll_mod.draw(a.cv, a.font, x, r, roll, a.now_ms, col);
}

fn pill(cv: *Canvas, r: Rect, bg: canvas_mod.Color, radius: i32) void {
    cv.fillRoundedRect(r, radius, bg);
}

fn drawLauncherIcon(cv: *Canvas, r: Rect, col: canvas_mod.Color) void {
    const s: i32 = 4;
    const gap: i32 = 3;
    const total = s * 2 + gap;
    const x0 = r.x + @divTrunc(r.w - total, 2);
    const y0 = r.y + @divTrunc(r.h - total, 2);
    cv.fillRoundedRect(.{ .x = x0, .y = y0, .w = s, .h = s }, 1, col);
    cv.fillRoundedRect(.{ .x = x0 + s + gap, .y = y0, .w = s, .h = s }, 1, col);
    cv.fillRoundedRect(.{ .x = x0, .y = y0 + s + gap, .w = s, .h = s }, 1, col);
    cv.fillRoundedRect(.{ .x = x0 + s + gap, .y = y0 + s + gap, .w = s, .h = s }, 1, col);
}

fn drawBell(cv: *Canvas, r: Rect, col: canvas_mod.Color) void {
    const cx = r.x + @divTrunc(r.w, 2);
    const cy = r.y + @divTrunc(r.h, 2);
    cv.fillRoundedRect(.{ .x = cx - 5, .y = cy - 6, .w = 10, .h = 9 }, 4, col);
    cv.fillRect(.{ .x = cx - 7, .y = cy + 3, .w = 14, .h = 2 }, col);
    cv.fillCircle(cx, cy + 7, 2, col);
}

fn drawSliders(cv: *Canvas, r: Rect, col: canvas_mod.Color, knob: canvas_mod.Color) void {
    const cx = r.x + @divTrunc(r.w, 2);
    const cy = r.y + @divTrunc(r.h, 2);
    cv.fillRoundedRect(.{ .x = cx - 7, .y = cy - 5, .w = 14, .h = 2 }, 1, col);
    cv.fillRoundedRect(.{ .x = cx - 7, .y = cy + 3, .w = 14, .h = 2 }, 1, col);
    cv.fillCircle(cx - 3, cy - 4, 3, knob);
    cv.fillCircle(cx + 3, cy + 4, 3, knob);
}

pub fn draw(a: DrawArgs) Hits {
    const cv = a.cv;
    const th = a.theme;
    const font = a.font;
    var hits = Hits{};
    const b = cv.bounds();
    const W = b.w;
    const H = b.h;
    cv.clear(th.surface);
    cv.fillRect(.{ .x = 0, .y = H - 1, .w = W, .h = 1 }, th.border);

    const pad: i32 = 6;
    const bh = H - 2 * pad + 2;
    const by = @divTrunc(H - bh, 2);
    const btn_w = bh + 4;

    // Center: app menu button, exactly centered on the bar.
    // Left click opens the app menu, right click opens a terminal.
    const label = "应用";
    const label_w = font.textWidth(label);
    const lw = bh + 6 + label_w + 10;
    const lb = Rect{ .x = @divTrunc(W - lw, 2), .y = by, .w = lw, .h = bh };
    const lbg = if (a.launcher_open) th.accent else th.surface_alt;
    pill(cv, lb, lbg, th.corner_radius_small);
    const lfg = if (a.launcher_open) th.accent_foreground else th.foreground;
    icons.draw(cv, .launcher, .{ .x = lb.x + 2, .y = lb.y, .w = bh, .h = bh }, lfg);
    _ = font.drawTextCenteredY(cv, lb.x + bh + 2, lb, label, lfg);
    hits.launcher = lb;

    // Left: only the currently open applications.
    const isz = @max(12, bh - 6);
    var x = pad;
    const left_limit = lb.x - 8;
    for (a.open_apps, 0..) |app_idx, k| {
        if (k >= apps_mod.max_open) break;
        if (app_idx >= a.apps.len) continue;
        if (x + bh > left_limit) break;
        const r = Rect{ .x = x, .y = by, .w = bh, .h = bh };
        const app = &a.apps[app_idx];
        var drawn = false;
        if (a.icon_cache) |ic| {
            if (ic.get(app.icon)) |img| {
                const ix = r.x + @divTrunc(r.w - img.w, 2);
                const iy = r.y + @divTrunc(r.h - img.h, 2);
                app_icons.blit(cv, img, ix, iy);
                drawn = true;
            }
        }
        if (!drawn) app_icons.drawBadge(cv, font, .{ .x = r.x + @divTrunc(bh - isz, 2), .y = r.y + @divTrunc(bh - isz, 2), .w = isz, .h = isz }, app.name);
        // Running indicator under the icon.
        cv.fillRoundedRect(.{ .x = r.x + @divTrunc(bh, 2) - 5, .y = H - 3, .w = 10, .h = 2 }, 1, th.accent);
        hits.open_apps[hits.open_app_count] = r;
        hits.open_app_count += 1;
        x += bh + 2;
    }

    // Right side, from the right edge
    var rx = W - pad;
    // power
    rx -= btn_w;
    const pb = Rect{ .x = rx, .y = by, .w = btn_w, .h = bh };
    pill(cv, pb, if (a.hover == .power) th.surface_alt else 0x00000000, th.corner_radius_small);
    icons.draw(cv, .power, pb, th.foreground);
    hits.power = pb;

    // settings gear
    rx -= btn_w + 2;
    const gb = Rect{ .x = rx, .y = by, .w = btn_w, .h = bh };
    pill(cv, gb, if (a.settings_open) th.accent else if (a.hover == .settings) th.surface_alt else 0x00000000, th.corner_radius_small);
    icons.draw(cv, .gear, gb, if (a.settings_open) th.accent_foreground else th.foreground);
    hits.settings = gb;

    // control center
    rx -= btn_w + 2;
    const cb = Rect{ .x = rx, .y = by, .w = btn_w, .h = bh };
    pill(cv, cb, if (a.control_open) th.accent else if (a.hover == .control) th.surface_alt else 0x00000000, th.corner_radius_small);
    icons.draw(cv, .sliders, cb, if (a.control_open) th.accent_foreground else th.foreground);
    hits.control = cb;

    // notifications
    rx -= btn_w + 2;
    const nb = Rect{ .x = rx, .y = by, .w = btn_w, .h = bh };
    pill(cv, nb, if (a.notif_open) th.accent else if (a.hover == .notifications) th.surface_alt else 0x00000000, th.corner_radius_small);
    icons.draw(cv, .bell, nb, if (a.notif_open) th.accent_foreground else if (a.dnd) th.muted else th.foreground);
    if (a.unread > 0) {
        cv.fillCircle(nb.x + nb.w - 6, nb.y + 6, 4, th.danger);
    }
    hits.notifications = nb;

    const chip_pad: i32 = 8;
    var buf: [64]u8 = undefined;
    if (a.battery.present) {
        const txt = std.fmt.bufPrint(&buf, "{d}%{s}", .{ a.battery.percent, if (a.battery.charging) "+" else "" }) catch "";
        const tw = font.textWidth(txt) + chip_pad + 24;
        rx -= tw + 4;
        const r = Rect{ .x = rx, .y = by, .w = tw, .h = bh };
        if (a.hover == .battery) pill(cv, r, th.surface_alt, th.corner_radius_small);
        const fc = if (a.battery.charging) th.success else if (a.battery.percent <= 15) th.danger else th.foreground;
        icons.battery(cv, .{ .x = r.x + 2, .y = r.y, .w = 22, .h = r.h }, th.muted, a.battery.percent, a.battery.charging, fc);
        _ = drawMaybeRoll(a, r.x + 26, r, txt, th.foreground, .battery);
        hits.battery = r;
    }
    {
        var vbuf: [32]u8 = undefined;
        const txt = if (!a.volume.available)
            "--"
        else if (a.volume.muted)
            ("静音")
        else
            std.fmt.bufPrint(&vbuf, "{d}%", .{a.volume.percent}) catch "";
        const tw = font.textWidth(txt) + chip_pad + 22;
        rx -= tw + 4;
        const r = Rect{ .x = rx, .y = by, .w = tw, .h = bh };
        if (a.hover == .volume) pill(cv, r, th.surface_alt, th.corner_radius_small);
        const scol = if (a.volume.muted or !a.volume.available) th.muted else th.foreground;
        icons.draw(cv, if (a.volume.muted) .speaker_muted else .speaker, .{ .x = r.x + 2, .y = r.y, .w = 20, .h = r.h }, scol);
        _ = drawMaybeRoll(a, r.x + 24, r, txt, if (a.volume.muted) th.muted else th.foreground, .volume);
        hits.volume = r;
    }
    {
        const txt: []const u8 = if (a.network_label.len > 0) a.network_label else switch (a.network.kind) {
            .offline => "未连接",
            .ethernet => "有线",
            .wifi => "Wi-Fi",
            .other => a.network.iface(),
        };
        const tw = font.textWidth(txt) + chip_pad + 24;
        rx -= tw + 4;
        const r = Rect{ .x = rx, .y = by, .w = tw, .h = bh };
        if (a.hover == .network) pill(cv, r, th.surface_alt, th.corner_radius_small);
        const ncol = if (a.network.kind == .offline) th.danger else th.success;
        const net_icon: icons.Icon = switch (a.network.kind) {
            .offline => .offline,
            .wifi => .wifi,
            else => .ethernet,
        };
        icons.draw(cv, net_icon, .{ .x = r.x + 2, .y = r.y, .w = 22, .h = r.h }, ncol);
        _ = font.drawTextCenteredY(cv, r.x + 26, r, txt, th.foreground);
        hits.network = r;
    }
    {
        var cbuf: [32]u8 = undefined;
        var mbuf: [32]u8 = undefined;
        const cpu_txt = std.fmt.bufPrint(&cbuf, "CPU {d}%", .{a.cpu_percent}) catch "";
        const mem_txt = std.fmt.bufPrint(&mbuf, "内存 {d}%", .{a.mem_percent}) catch "";
        const cpu_w = font.textWidth(cpu_txt);
        const gap: i32 = 12;
        const tw = cpu_w + gap + font.textWidth(mem_txt) + chip_pad * 2;
        rx -= tw + 4;
        const r = Rect{ .x = rx, .y = by, .w = tw, .h = bh };
        _ = drawMaybeRoll(a, r.x + chip_pad, r, cpu_txt, th.muted, .cpu);
        _ = drawMaybeRoll(a, r.x + chip_pad + cpu_w + gap, r, mem_txt, th.muted, .mem);
    }

    // Clock on the right, just left of the status chips.
    var cbuf: [96]u8 = undefined;
    const ctext = formatCenter(&cbuf, a.clock, a.show_seconds, a.clock_24h, a.cjk);
    const cw = font.textWidth(ctext);
    rx -= cw + 16;
    if (rx >= lb.x + lb.w + 4) {
        _ = drawMaybeRoll(a, rx + 8, .{ .x = 0, .y = 0, .w = W, .h = H }, ctext, th.foreground, .clock);
        hits.clock = .{ .x = rx, .y = 0, .w = cw + 16, .h = H };
    }

    if (a.message.len > 0) {
        const mw = font.textWidth(a.message) + 20;
        const mr = Rect{ .x = lb.x + lb.w + 12, .y = by, .w = mw, .h = bh };
        pill(cv, mr, th.surface_alt, th.corner_radius_small);
        font.drawTextCentered(cv, mr, a.message, th.warning);
    }
    return hits;
}

const weekdays_zh = [_][]const u8{ "周日", "周一", "周二", "周三", "周四", "周五", "周六" };

/// Center clock, always Simplified Chinese: "周六 12月26日 06:30" (12-hour mode
/// prefixes 上午/下午). cjk is kept for API compatibility and ignored.
pub fn formatCenter(buf: []u8, clk: status.Clock, seconds: bool, h24: bool, cjk: bool) []const u8 {
    _ = cjk;
    var hour = clk.hour;
    var prefix: []const u8 = "";
    if (!h24) {
        prefix = if (hour < 12) "上午 " else "下午 ";
        hour = hour % 12;
        if (hour == 0) hour = 12;
    }
    const wd = clk.weekday % 7;
    if (seconds) return std.fmt.bufPrint(buf, "{s} {d}月{d}日 {s}{d:0>2}:{d:0>2}:{d:0>2}", .{ weekdays_zh[wd], clk.month, clk.day, prefix, hour, clk.minute, clk.second }) catch "";
    return std.fmt.bufPrint(buf, "{s} {d}月{d}日 {s}{d:0>2}:{d:0>2}", .{ weekdays_zh[wd], clk.month, clk.day, prefix, hour, clk.minute }) catch "";
}
