//! Built-in geometric UI icons drawn directly by the renderer.
//! They do not depend on icon fonts, emoji or Nerd Fonts, so they look the
//! same on every system.
const std = @import("std");
const canvas_mod = @import("canvas.zig");
const Canvas = canvas_mod.Canvas;
const Color = canvas_mod.Color;
const Rect = canvas_mod.Rect;

pub const Icon = enum {
    launcher,
    bell,
    sliders,
    wifi,
    ethernet,
    offline,
    speaker,
    speaker_muted,
    battery,
    search,
    power,
    minus,
    plus,
    gear,
    settings,
};

fn put(cv: *Canvas, x: i32, y: i32, col: Color, cov: u8) void {
    if (cov == 0) return;
    cv.blendCoveragePhysical(x, y, col, cov);
}

/// Anti-aliased line with the given thickness (in pixels).
pub fn line(cv: *Canvas, lx0: f32, ly0: f32, lx1: f32, ly1: f32, lt: f32, col: Color) void {
    const x0f = cv.toPhysF(lx0);
    const y0f = cv.toPhysF(ly0);
    const x1f = cv.toPhysF(lx1);
    const y1f = cv.toPhysF(ly1);
    const thickness = lt * cv.scale;
    const pad = thickness / 2 + 1.5;
    const minx: i32 = @intFromFloat(@floor(@min(x0f, x1f) - pad));
    const maxx: i32 = @intFromFloat(@ceil(@max(x0f, x1f) + pad));
    const miny: i32 = @intFromFloat(@floor(@min(y0f, y1f) - pad));
    const maxy: i32 = @intFromFloat(@ceil(@max(y0f, y1f) + pad));
    const dx = x1f - x0f;
    const dy = y1f - y0f;
    const len2 = dx * dx + dy * dy;
    var y = miny;
    while (y <= maxy) : (y += 1) {
        var x = minx;
        while (x <= maxx) : (x += 1) {
            const px = @as(f32, @floatFromInt(x)) + 0.5;
            const py = @as(f32, @floatFromInt(y)) + 0.5;
            var t: f32 = 0;
            if (len2 > 0) t = std.math.clamp(((px - x0f) * dx + (py - y0f) * dy) / len2, 0, 1);
            const qx = x0f + t * dx;
            const qy = y0f + t * dy;
            const d = @sqrt((px - qx) * (px - qx) + (py - qy) * (py - qy));
            const cov = std.math.clamp(thickness / 2 + 0.5 - d, 0, 1);
            put(cv, x, y, col, @intFromFloat(cov * 255));
        }
    }
}

/// Anti-aliased circle outline.
pub fn ring(cv: *Canvas, cxf: f32, cyf: f32, radius: f32, thickness: f32, col: Color) void {
    arc(cv, cxf, cyf, radius, thickness, col, -std.math.pi, std.math.pi);
}

/// Anti-aliased arc. Angles in radians, 0 = right, increasing clockwise (screen y down).
pub fn arc(cv: *Canvas, lcx: f32, lcy: f32, lr: f32, lt: f32, col: Color, a0: f32, a1: f32) void {
    const cxf = cv.toPhysF(lcx);
    const cyf = cv.toPhysF(lcy);
    const radius = lr * cv.scale;
    const thickness = lt * cv.scale;
    const pad = radius + thickness / 2 + 1.5;
    const minx: i32 = @intFromFloat(@floor(cxf - pad));
    const maxx: i32 = @intFromFloat(@ceil(cxf + pad));
    const miny: i32 = @intFromFloat(@floor(cyf - pad));
    const maxy: i32 = @intFromFloat(@ceil(cyf + pad));
    var y = miny;
    while (y <= maxy) : (y += 1) {
        var x = minx;
        while (x <= maxx) : (x += 1) {
            const px = @as(f32, @floatFromInt(x)) + 0.5 - cxf;
            const py = @as(f32, @floatFromInt(y)) + 0.5 - cyf;
            const d = @sqrt(px * px + py * py);
            var cov = std.math.clamp(thickness / 2 + 0.5 - @abs(d - radius), 0, 1);
            if (cov <= 0) continue;
            if (a1 - a0 < 2 * std.math.pi - 0.001) {
                const ang = std.math.atan2(py, px);
                if (ang < a0 or ang > a1) {
                    // soften ends: allow a small cap
                    const end_d = @min(angleDist(ang, a0), angleDist(ang, a1)) * @max(d, 0.5);
                    cov *= std.math.clamp(thickness / 2 + 0.5 - end_d, 0, 1);
                }
            }
            put(cv, x, y, col, @intFromFloat(cov * 255));
        }
    }
}

fn angleDist(a: f32, b: f32) f32 {
    var d = @abs(a - b);
    if (d > std.math.pi) d = 2 * std.math.pi - d;
    return d;
}

fn dot(cv: *Canvas, lcx: f32, lcy: f32, lr: f32, col: Color) void {
    const cxf = cv.toPhysF(lcx);
    const cyf = cv.toPhysF(lcy);
    const radius = lr * cv.scale;
    const minx: i32 = @intFromFloat(@floor(cxf - radius - 1.5));
    const maxx: i32 = @intFromFloat(@ceil(cxf + radius + 1.5));
    const miny: i32 = @intFromFloat(@floor(cyf - radius - 1.5));
    const maxy: i32 = @intFromFloat(@ceil(cyf + radius + 1.5));
    var y = miny;
    while (y <= maxy) : (y += 1) {
        var x = minx;
        while (x <= maxx) : (x += 1) {
            const px = @as(f32, @floatFromInt(x)) + 0.5 - cxf;
            const py = @as(f32, @floatFromInt(y)) + 0.5 - cyf;
            const d = @sqrt(px * px + py * py);
            const cov = std.math.clamp(radius + 0.5 - d, 0, 1);
            put(cv, x, y, col, @intFromFloat(cov * 255));
        }
    }
}

fn f(v: i32) f32 {
    return @floatFromInt(v);
}

/// Draws `icon` centered in `r`, sized to fit (about 16-18 px).
pub fn draw(cv: *Canvas, icon: Icon, r: Rect, col: Color) void {
    const cx = f(r.x) + f(r.w) / 2;
    const cy = f(r.y) + f(r.h) / 2;
    const t: f32 = 1.6;
    switch (icon) {
        .launcher => {
            const s: i32 = 4;
            const gap: i32 = 3;
            const x0 = r.x + @divTrunc(r.w - (s * 3 + gap * 2), 2);
            const y0 = r.y + @divTrunc(r.h - (s * 3 + gap * 2), 2);
            var iy: i32 = 0;
            while (iy < 3) : (iy += 1) {
                var ix: i32 = 0;
                while (ix < 3) : (ix += 1) {
                    cv.fillRoundedRect(.{ .x = x0 + ix * (s + gap), .y = y0 + iy * (s + gap), .w = s, .h = s }, 1, col);
                }
            }
        },
        .bell => {
            // dome
            arc(cv, cx, cy - 1, 5.2, t, col, -std.math.pi, 0);
            line(cv, cx - 5.2, cy - 1, cx - 5.2, cy + 3.5, t, col);
            line(cv, cx + 5.2, cy - 1, cx + 5.2, cy + 3.5, t, col);
            line(cv, cx - 7.5, cy + 4.2, cx + 7.5, cy + 4.2, t, col);
            line(cv, cx, cy - 7.6, cx, cy - 6.0, t, col);
            dot(cv, cx, cy + 6.6, 1.6, col);
        },
        .sliders => {
            line(cv, cx - 7, cy - 4.5, cx + 7, cy - 4.5, t, col);
            line(cv, cx - 7, cy + 4.5, cx + 7, cy + 4.5, t, col);
            dot(cv, cx - 2.5, cy - 4.5, 2.6, col);
            dot(cv, cx + 2.5, cy + 4.5, 2.6, col);
        },
        .wifi => {
            const by = cy + 5.5;
            arc(cv, cx, by, 10.5, t, col, -std.math.pi * 0.78, -std.math.pi * 0.22);
            arc(cv, cx, by, 6.8, t, col, -std.math.pi * 0.78, -std.math.pi * 0.22);
            arc(cv, cx, by, 3.2, t, col, -std.math.pi * 0.78, -std.math.pi * 0.22);
            dot(cv, cx, by, 1.5, col);
        },
        .ethernet => {
            // monitor with a small stand: wired connection
            const x0: i32 = @intFromFloat(@round(cx - 7));
            const y0: i32 = @intFromFloat(@round(cy - 6));
            cv.strokeRoundedRect(.{ .x = x0, .y = y0, .w = 15, .h = 10 }, 2, 2, col);
            cv.fillRect(.{ .x = x0 + 6, .y = y0 + 10, .w = 3, .h = 2 }, col);
            cv.fillRect(.{ .x = x0 + 3, .y = y0 + 12, .w = 9, .h = 2 }, col);
        },
        .offline => {
            const by = cy + 5.5;
            arc(cv, cx, by, 10.5, t, col, -std.math.pi * 0.78, -std.math.pi * 0.22);
            arc(cv, cx, by, 6.8, t, col, -std.math.pi * 0.78, -std.math.pi * 0.22);
            dot(cv, cx, by, 1.5, col);
            line(cv, cx - 7, cy - 7, cx + 7, cy + 7, t, col);
        },
        .speaker => {
            speakerBody(cv, cx, cy, col);
            arc(cv, cx - 1, cy, 5.0, 1.4, col, -0.9, 0.9);
            arc(cv, cx - 1, cy, 8.0, 1.4, col, -0.8, 0.8);
        },
        .speaker_muted => {
            speakerBody(cv, cx, cy, col);
            line(cv, cx + 3.5, cy - 3, cx + 8.5, cy + 3, 1.5, col);
            line(cv, cx + 8.5, cy - 3, cx + 3.5, cy + 3, 1.5, col);
        },
        .battery => battery(cv, r, col, 100, false, col),
        .search => {
            ring(cv, cx - 1.5, cy - 1.5, 5.0, t, col);
            line(cv, cx + 2.2, cy + 2.2, cx + 6.5, cy + 6.5, 2.0, col);
        },
        .power => {
            arc(cv, cx, cy + 0.8, 6.5, t, col, -std.math.pi * 0.38, std.math.pi * 1.38);
            line(cv, cx, cy - 8, cx, cy - 1, t + 0.2, col);
        },
        .gear, .settings => {
            ring(cv, cx, cy, 4.6, t, col);
            var k: i32 = 0;
            while (k < 8) : (k += 1) {
                const a = @as(f32, @floatFromInt(k)) * std.math.pi / 4.0;
                const c0 = @cos(a);
                const s0 = @sin(a);
                line(cv, cx + c0 * 5.6, cy + s0 * 5.6, cx + c0 * 7.8, cy + s0 * 7.8, 2.2, col);
            }
            dot(cv, cx, cy, 1.6, col);
        },
        .minus => line(cv, cx - 5, cy, cx + 5, cy, 2.0, col),
        .plus => {
            line(cv, cx - 5, cy, cx + 5, cy, 2.0, col);
            line(cv, cx, cy - 5, cx, cy + 5, 2.0, col);
        },
    }
}

fn speakerBody(cv: *Canvas, cx: f32, cy: f32, col: Color) void {
    const x: i32 = @intFromFloat(@round(cx - 8));
    const y: i32 = @intFromFloat(@round(cy - 3));
    cv.fillRect(.{ .x = x, .y = y, .w = 4, .h = 6 }, col);
    // cone
    var i: i32 = 0;
    while (i < 5) : (i += 1) {
        const h = 6 + i * 2;
        cv.fillRect(.{ .x = x + 4 + i, .y = @as(i32, @intFromFloat(@round(cy))) - @divTrunc(h, 2), .w = 1, .h = h }, col);
    }
}

/// Battery outline with a fill proportional to `percent`.
pub fn battery(cv: *Canvas, r: Rect, outline: Color, percent: u8, charging: bool, fill: Color) void {
    const w: i32 = 18;
    const h: i32 = 10;
    const x = r.x + @divTrunc(r.w - w - 2, 2);
    const y = r.y + @divTrunc(r.h - h, 2);
    cv.strokeRoundedRect(.{ .x = x, .y = y, .w = w, .h = h }, 2, 1, outline);
    cv.fillRect(.{ .x = x + w, .y = y + 3, .w = 2, .h = h - 6 }, outline);
    const fw = @divTrunc((w - 4) * @as(i32, @min(percent, 100)), 100);
    if (fw > 0) cv.fillRect(.{ .x = x + 2, .y = y + 2, .w = fw, .h = h - 4 }, fill);
    if (charging) {
        const cx = f(x) + f(w) / 2;
        const cy = f(y) + f(h) / 2;
        line(cv, cx + 1.5, cy - 4, cx - 1.5, cy + 0.5, 1.4, outline);
        line(cv, cx - 1.5, cy + 0.5, cx + 1.5, cy - 0.5, 1.4, outline);
        line(cv, cx + 1.5, cy - 0.5, cx - 1.5, cy + 4, 1.4, outline);
    }
}

test "icons draw without panicking" {
    const alloc = std.testing.allocator;
    const px = try alloc.alloc(Color, 32 * 32);
    defer alloc.free(px);
    var cv = Canvas.init(px, 32, 32);
    const all = [_]Icon{ .launcher, .bell, .sliders, .wifi, .ethernet, .offline, .speaker, .speaker_muted, .battery, .search, .power, .minus, .plus, .gear };
    for (all) |ic| {
        cv.clear(0);
        draw(&cv, ic, .{ .x = 0, .y = 0, .w = 32, .h = 32 }, 0xFFFFFFFF);
        var ink: usize = 0;
        for (px) |p| {
            if (p != 0) ink += 1;
        }
        try std.testing.expect(ink > 8);
    }
}
