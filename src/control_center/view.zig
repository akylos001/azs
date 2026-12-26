//! Control center UI: volume, brightness, network/Wi-Fi, power mode, theme,
//! do-not-disturb, night light and session actions.
const std = @import("std");
const canvas_mod = @import("../ui/canvas.zig");
const widgets = @import("../ui/widgets.zig");
const font_mod = @import("../ui/font.zig");
const theme_mod = @import("../theme/theme.zig");
const control = @import("control.zig");

pub const Rect = canvas_mod.Rect;

pub const width: i32 = 360;
pub const height: i32 = 516;

pub const Target = enum {
    none,
    volume_down,
    volume_up,
    volume_mute,
    volume_slider,
    brightness_down,
    brightness_up,
    brightness_slider,
    wifi,
    power_profile,
    theme,
    dnd,
    night_light,
    lock,
    suspend_,
    logout,
    settings,
};

pub const Hits = struct {
    rects: [16]struct { t: Target, r: Rect } = undefined,
    count: usize = 0,
    volume_slider: Rect = .{ .x = 0, .y = 0, .w = 0, .h = 0 },
    brightness_slider: Rect = .{ .x = 0, .y = 0, .w = 0, .h = 0 },

    fn add(self: *Hits, t: Target, r: Rect) void {
        if (self.count < self.rects.len) {
            self.rects[self.count] = .{ .t = t, .r = r };
            self.count += 1;
        }
    }

    pub fn hit(self: *const Hits, x: i32, y: i32) Target {
        for (self.rects[0..self.count]) |e| if (e.r.contains(x, y)) return e.t;
        return .none;
    }
};

pub const DrawArgs = struct {
    cv: *canvas_mod.Canvas,
    font: *font_mod.Font,
    theme: *const theme_mod.Theme,
    state: *const control.State,
    dnd: bool,
    hover: Target,
    cjk: bool,
};

fn button(a: DrawArgs, hits: *Hits, t: Target, r: Rect, label: []const u8, active: bool) void {
    var b = widgets.Button{ .label = label, .rect = r, .style = if (active) .accent else .normal };
    b.hovered = a.hover == t;
    b.draw(a.cv, a.font, a.theme);
    hits.add(t, r);
}

pub fn draw(a: DrawArgs) Hits {
    var hits = Hits{ .rects = undefined, .count = 0 };
    const cv = a.cv;
    const th = a.theme;
    const font = a.font;
    const st = a.state;
    cv.clear(0x00000000);
    (widgets.Popup{ .rect = .{ .x = 0, .y = 0, .w = width, .h = height } }).draw(cv, th);

    const title: []const u8 = if (a.cjk) "控制中心" else "Control Center";
    _ = font.drawTextCenteredY(cv, 16, .{ .x = 0, .y = 10, .w = width, .h = 32 }, title, th.foreground);

    const pad: i32 = 16;
    var y: i32 = 52;
    var buf: [96]u8 = undefined;

    // Quick toggles row: Wi-Fi, theme, DND, night light
    const gap: i32 = 8;
    const tw = @divTrunc(width - 2 * pad - 3 * gap, 4);
    const wifi_label: []const u8 = if (st.wifi_enabled) |on| (if (on) "Wi-Fi" else "Wi-Fi off") else "Wi-Fi";
    button(a, &hits, .wifi, .{ .x = pad, .y = y, .w = tw, .h = 56 }, wifi_label, st.wifi_enabled orelse (st.network.kind == .wifi));
    button(a, &hits, .theme, .{ .x = pad + (tw + gap), .y = y, .w = tw, .h = 56 }, if (th.mode == .light) "Light" else "Dark", false);
    button(a, &hits, .dnd, .{ .x = pad + 2 * (tw + gap), .y = y, .w = tw, .h = 56 }, "DND", a.dnd);
    button(a, &hits, .night_light, .{ .x = pad + 3 * (tw + gap), .y = y, .w = tw, .h = 56 }, "Night", st.night_light);
    y += 68;

    // Volume
    const vol_txt = if (!st.volume.available)
        "Volume: unavailable"
    else if (st.volume.muted)
        std.fmt.bufPrint(&buf, "Volume: muted ({d}%)", .{st.volume.percent}) catch "Volume"
    else
        std.fmt.bufPrint(&buf, "Volume: {d}%", .{st.volume.percent}) catch "Volume";
    _ = font.drawTextCenteredY(cv, pad, .{ .x = pad, .y = y, .w = width - 2 * pad, .h = 24 }, vol_txt, th.foreground);
    y += 26;
    button(a, &hits, .volume_down, .{ .x = pad, .y = y, .w = 32, .h = 30 }, "-", false);
    button(a, &hits, .volume_up, .{ .x = width - pad - 32 - 64 - 8, .y = y, .w = 32, .h = 30 }, "+", false);
    button(a, &hits, .volume_mute, .{ .x = width - pad - 64, .y = y, .w = 64, .h = 30 }, if (st.volume.muted) "Unmute" else "Mute", st.volume.muted);
    const vs = Rect{ .x = pad + 42, .y = y, .w = width - pad - 32 - 64 - 8 - (pad + 42) - 12, .h = 30 };
    (widgets.Slider{ .value = @intCast(@min(st.volume.percent, 100)) }).draw(cv, th, vs);
    hits.add(.volume_slider, vs.inset(-4));
    hits.volume_slider = vs;
    y += 44;

    // Brightness
    var bbuf: [64]u8 = undefined;
    const br_txt = if (st.brightness.available)
        std.fmt.bufPrint(&bbuf, "Brightness: {d}%", .{st.brightness.percent}) catch "Brightness"
    else
        "Brightness: unavailable";
    _ = font.drawTextCenteredY(cv, pad, .{ .x = pad, .y = y, .w = width - 2 * pad, .h = 24 }, br_txt, th.foreground);
    y += 26;
    button(a, &hits, .brightness_down, .{ .x = pad, .y = y, .w = 32, .h = 30 }, "-", false);
    button(a, &hits, .brightness_up, .{ .x = width - pad - 32, .y = y, .w = 32, .h = 30 }, "+", false);
    const bs = Rect{ .x = pad + 42, .y = y, .w = width - 2 * pad - 84, .h = 30 };
    (widgets.Slider{ .value = st.brightness.percent }).draw(cv, th, bs);
    hits.add(.brightness_slider, bs.inset(-4));
    hits.brightness_slider = bs;
    y += 46;

    // Network + power profile card
    const card = Rect{ .x = pad, .y = y, .w = width - 2 * pad, .h = 76 };
    (widgets.Panel{ .rect = card, .background = th.surface_alt, .radius = th.corner_radius_small }).draw(cv, th);
    const net_kind: []const u8 = switch (st.network.kind) {
        .offline => "offline",
        .ethernet => "ethernet",
        .wifi => "Wi-Fi",
        .other => "connected",
    };
    const net_txt = std.fmt.bufPrint(&buf, "Network: {s}{s}{s}", .{ net_kind, if (st.network.name_len > 0) " · " else "", st.network.iface() }) catch "Network";
    _ = font.drawTextCenteredY(cv, card.x + 12, .{ .x = card.x, .y = card.y + 4, .w = card.w, .h = 32 }, net_txt, th.foreground);
    var pbuf: [96]u8 = undefined;
    const pp = std.fmt.bufPrint(&pbuf, "Power mode: {s}", .{st.profile()}) catch "Power mode";
    _ = font.drawTextCenteredY(cv, card.x + 12, .{ .x = card.x, .y = card.y + 38, .w = card.w - 90, .h = 32 }, pp, th.foreground);
    button(a, &hits, .power_profile, .{ .x = card.x + card.w - 80, .y = card.y + 40, .w = 70, .h = 28 }, "Cycle", false);
    y += 88;

    // Battery
    var batbuf: [64]u8 = undefined;
    const bat = if (st.battery.present)
        std.fmt.bufPrint(&batbuf, "Battery: {d}%{s}", .{ st.battery.percent, if (st.battery.charging) " (charging)" else "" }) catch "Battery"
    else
        "Battery: not present";
    _ = font.drawTextCenteredY(cv, pad, .{ .x = pad, .y = y, .w = width - 2 * pad, .h = 24 }, bat, th.muted);
    y += 36;

    button(a, &hits, .settings, .{ .x = pad, .y = y, .w = width - 2 * pad, .h = 36 }, if (a.cjk) "系统设置" else "System Settings", false);
    y += 46;

    // Session actions
    const bw = @divTrunc(width - 2 * pad - 2 * gap, 3);
    button(a, &hits, .lock, .{ .x = pad, .y = y, .w = bw, .h = 36 }, "Lock", false);
    button(a, &hits, .suspend_, .{ .x = pad + bw + gap, .y = y, .w = bw, .h = 36 }, "Suspend", false);
    var lo = widgets.Button{ .label = "Log out", .rect = .{ .x = pad + 2 * (bw + gap), .y = y, .w = bw, .h = 36 }, .style = .danger };
    lo.hovered = a.hover == .logout;
    lo.draw(cv, font, th);
    hits.add(.logout, lo.rect);
    return hits;
}
