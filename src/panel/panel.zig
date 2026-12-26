//! Top status bar / panel: launcher button, workspace pills, clock, network,
//! volume, battery, notification and control center buttons.
const std = @import("std");
const canvas_mod = @import("../ui/canvas.zig");
const font_mod = @import("../ui/font.zig");
const theme_mod = @import("../theme/theme.zig");
const status = @import("status.zig");

pub const Rect = canvas_mod.Rect;
pub const Canvas = canvas_mod.Canvas;

pub const Target = union(enum) {
    none,
    launcher,
    workspace: u8,
    clock,
    network,
    volume,
    battery,
    notifications,
    control,
};

pub const Hits = struct {
    launcher: Rect = .{ .x = 0, .y = 0, .w = 0, .h = 0 },
    workspaces: [10]Rect = @splat(.{ .x = 0, .y = 0, .w = 0, .h = 0 }),
    workspace_count: u8 = 0,
    clock: Rect = .{ .x = 0, .y = 0, .w = 0, .h = 0 },
    network: Rect = .{ .x = 0, .y = 0, .w = 0, .h = 0 },
    volume: Rect = .{ .x = 0, .y = 0, .w = 0, .h = 0 },
    battery: Rect = .{ .x = 0, .y = 0, .w = 0, .h = 0 },
    notifications: Rect = .{ .x = 0, .y = 0, .w = 0, .h = 0 },
    control: Rect = .{ .x = 0, .y = 0, .w = 0, .h = 0 },

    pub fn hit(self: *const Hits, x: i32, y: i32) Target {
        if (self.launcher.contains(x, y)) return .launcher;
        for (self.workspaces[0..self.workspace_count], 0..) |r, i| {
            if (r.contains(x, y)) return .{ .workspace = @intCast(i) };
        }
        if (self.notifications.contains(x, y)) return .notifications;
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
    workspaces: status.Workspaces,
    unread: usize,
    dnd: bool,
    launcher_open: bool,
    control_open: bool,
    notif_open: bool,
    hover: Target = .none,
    message: []const u8 = "",
};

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
    const W = cv.width;
    const H = cv.height;
    cv.clear(th.surface);
    cv.fillRect(.{ .x = 0, .y = H - 1, .w = W, .h = 1 }, th.border);

    const pad: i32 = 6;
    const bh = H - 2 * pad + 2;
    const by = @divTrunc(H - bh, 2);

    // Launcher button
    const lb = Rect{ .x = pad, .y = by, .w = bh + 4, .h = bh };
    const lbg = if (a.launcher_open) th.accent else if (a.hover == .launcher) th.surface_alt else 0x00000000;
    pill(cv, lb, lbg, th.corner_radius_small);
    drawLauncherIcon(cv, lb, if (a.launcher_open) th.accent_foreground else th.foreground);
    hits.launcher = lb;

    // Workspace pills
    var x = lb.x + lb.w + 8;
    const count = @min(a.workspaces.count, 10);
    hits.workspace_count = count;
    var i: u8 = 0;
    while (i < count) : (i += 1) {
        const active = (i + 1) == a.workspaces.active;
        const pw: i32 = if (active) 22 else 10;
        const ph: i32 = 10;
        const r = Rect{ .x = x, .y = @divTrunc(H - ph, 2), .w = pw, .h = ph };
        const col = if (active) th.accent else if (std.meta.eql(a.hover, Target{ .workspace = i })) th.foreground else th.muted;
        cv.fillRoundedRect(r, ph / 2, col);
        hits.workspaces[i] = .{ .x = x - 3, .y = 0, .w = pw + 6, .h = H };
        x += pw + 6;
    }

    // Right side, from the right edge
    var rx = W - pad;
    const btn_w = bh + 4;
    // control center
    rx -= btn_w;
    const cb = Rect{ .x = rx, .y = by, .w = btn_w, .h = bh };
    pill(cv, cb, if (a.control_open) th.accent else if (a.hover == .control) th.surface_alt else 0x00000000, th.corner_radius_small);
    drawSliders(cv, cb, if (a.control_open) th.accent_foreground else th.foreground, if (a.control_open) th.accent else th.surface);
    hits.control = cb;

    // notifications
    rx -= btn_w + 2;
    const nb = Rect{ .x = rx, .y = by, .w = btn_w, .h = bh };
    pill(cv, nb, if (a.notif_open) th.accent else if (a.hover == .notifications) th.surface_alt else 0x00000000, th.corner_radius_small);
    drawBell(cv, nb, if (a.notif_open) th.accent_foreground else if (a.dnd) th.muted else th.foreground);
    if (a.unread > 0) {
        cv.fillCircle(nb.x + nb.w - 6, nb.y + 6, 4, th.danger);
    }
    hits.notifications = nb;

    // status chips: battery, volume, network
    var buf: [64]u8 = undefined;
    const chip_pad: i32 = 8;
    if (a.battery.present) {
        const txt = std.fmt.bufPrint(&buf, "{d}%{s}", .{ a.battery.percent, if (a.battery.charging) "+" else "" }) catch "";
        const tw = font.textWidth(txt) + 22;
        rx -= tw + 4;
        const r = Rect{ .x = rx, .y = by, .w = tw, .h = bh };
        if (a.hover == .battery) pill(cv, r, th.surface_alt, th.corner_radius_small);
        // battery icon
        const iw: i32 = 16;
        const ih: i32 = 9;
        const ix = r.x + 2;
        const iy = r.y + @divTrunc(r.h - ih, 2);
        cv.strokeRoundedRect(.{ .x = ix, .y = iy, .w = iw, .h = ih }, 2, 1, th.muted);
        cv.fillRect(.{ .x = ix + iw, .y = iy + 3, .w = 2, .h = 3 }, th.muted);
        const fw = @divTrunc((iw - 4) * a.battery.percent, 100);
        const fc = if (a.battery.charging) th.success else if (a.battery.percent <= 15) th.danger else th.foreground;
        if (fw > 0) cv.fillRect(.{ .x = ix + 2, .y = iy + 2, .w = fw, .h = ih - 4 }, fc);
        _ = font.drawTextCenteredY(cv, ix + iw + 5, r, txt, th.foreground);
        hits.battery = r;
    }
    {
        var vbuf: [32]u8 = undefined;
        const txt = if (!a.volume.available)
            "--"
        else if (a.volume.muted)
            "mute"
        else
            std.fmt.bufPrint(&vbuf, "{d}%", .{a.volume.percent}) catch "";
        const tw = font.textWidth(txt) + chip_pad + 16;
        rx -= tw + 4;
        const r = Rect{ .x = rx, .y = by, .w = tw, .h = bh };
        if (a.hover == .volume) pill(cv, r, th.surface_alt, th.corner_radius_small);
        // speaker icon
        const sx = r.x + 4;
        const sy = r.y + @divTrunc(r.h, 2);
        const scol = if (a.volume.muted or !a.volume.available) th.muted else th.foreground;
        cv.fillRect(.{ .x = sx, .y = sy - 3, .w = 3, .h = 6 }, scol);
        cv.fillRoundedRect(.{ .x = sx + 3, .y = sy - 6, .w = 4, .h = 12 }, 1, scol);
        if (!a.volume.muted and a.volume.available) cv.strokeRoundedRect(.{ .x = sx + 6, .y = sy - 5, .w = 6, .h = 10 }, 3, 1, scol);
        _ = font.drawTextCenteredY(cv, sx + 15, r, txt, if (a.volume.muted) th.muted else th.foreground);
        hits.volume = r;
    }
    {
        const txt: []const u8 = switch (a.network.kind) {
            .offline => if (a.cjk) "离线" else "offline",
            .ethernet => if (a.cjk) "有线" else "wired",
            .wifi => "Wi-Fi",
            .other => a.network.iface(),
        };
        const tw = font.textWidth(txt) + chip_pad + 14;
        rx -= tw + 4;
        const r = Rect{ .x = rx, .y = by, .w = tw, .h = bh };
        if (a.hover == .network) pill(cv, r, th.surface_alt, th.corner_radius_small);
        const ncol = if (a.network.kind == .offline) th.danger else th.success;
        const nx = r.x + 6;
        const ny = r.y + @divTrunc(r.h, 2);
        if (a.network.kind == .wifi) {
            cv.fillCircle(nx + 3, ny + 4, 2, ncol);
            cv.strokeRoundedRect(.{ .x = nx - 1, .y = ny - 2, .w = 9, .h = 9 }, 4, 1, ncol);
            cv.strokeRoundedRect(.{ .x = nx - 4, .y = ny - 6, .w = 15, .h = 14 }, 7, 1, ncol);
        } else {
            cv.fillCircle(nx + 3, ny, 4, ncol);
        }
        _ = font.drawTextCenteredY(cv, nx + 14, r, txt, th.foreground);
        hits.network = r;
    }

    // Clock centered
    var cbuf: [64]u8 = undefined;
    const ctext = status.formatClock(&cbuf, a.clock, a.show_seconds, a.clock_24h, a.cjk);
    const cw = font.textWidth(ctext);
    const cx = @divTrunc(W - cw, 2);
    _ = font.drawTextCenteredY(cv, cx, .{ .x = 0, .y = 0, .w = W, .h = H }, ctext, th.foreground);
    hits.clock = .{ .x = cx - 8, .y = 0, .w = cw + 16, .h = H };

    if (a.message.len > 0) {
        const mw = font.textWidth(a.message) + 20;
        const mr = Rect{ .x = hits.clock.x - mw - 12, .y = by, .w = mw, .h = bh };
        pill(cv, mr, th.surface_alt, th.corner_radius_small);
        font.drawTextCentered(cv, mr, a.message, th.warning);
    }
    return hits;
}
