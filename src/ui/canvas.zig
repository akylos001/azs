//! ARGB8888 software framebuffer renderer with clipping, alpha blending and
//! anti-aliased rounded rectangles.
const std = @import("std");
const color_mod = @import("color.zig");
pub const Color = color_mod.Color;

pub const Rect = struct {
    x: i32,
    y: i32,
    w: i32,
    h: i32,

    pub fn contains(r: Rect, px: i32, py: i32) bool {
        return px >= r.x and py >= r.y and px < r.x + r.w and py < r.y + r.h;
    }

    pub fn inset(r: Rect, d: i32) Rect {
        return .{ .x = r.x + d, .y = r.y + d, .w = @max(0, r.w - 2 * d), .h = @max(0, r.h - 2 * d) };
    }

    pub fn intersect(a: Rect, b: Rect) Rect {
        const x0 = @max(a.x, b.x);
        const y0 = @max(a.y, b.y);
        const x1 = @min(a.x + a.w, b.x + b.w);
        const y1 = @min(a.y + a.h, b.y + b.h);
        return .{ .x = x0, .y = y0, .w = @max(0, x1 - x0), .h = @max(0, y1 - y0) };
    }

    pub fn isEmpty(r: Rect) bool {
        return r.w <= 0 or r.h <= 0;
    }
};

/// Source-over blending of straight-alpha `src` onto straight-alpha `dst`.
pub fn blend(dst: Color, src: Color) Color {
    const sa: u32 = color_mod.alpha(src);
    if (sa == 255) return src;
    if (sa == 0) return dst;
    const da: u32 = color_mod.alpha(dst);
    const inv: u32 = 255 - sa;
    const out_a: u32 = sa + (da * inv + 127) / 255;
    if (out_a == 0) return 0;
    const ch = struct {
        fn f(s: u8, d: u8, sa_: u32, da_: u32, inv_: u32, oa: u32) u32 {
            const sp: u32 = @as(u32, s) * sa_;
            const dp: u32 = (@as(u32, d) * da_ * inv_ + 127) / 255;
            return @min(255, (sp + dp + oa / 2) / oa);
        }
    }.f;
    return color_mod.rgba(
        @intCast(ch(color_mod.red(src), color_mod.red(dst), sa, da, inv, out_a)),
        @intCast(ch(color_mod.green(src), color_mod.green(dst), sa, da, inv, out_a)),
        @intCast(ch(color_mod.blue(src), color_mod.blue(dst), sa, da, inv, out_a)),
        @intCast(out_a),
    );
}

pub const Canvas = struct {
    pixels: []Color,
    width: i32,
    height: i32,
    clip: Rect,
    /// UI scale. Drawing coordinates are logical; the pixel buffer is physical
    /// (logical * scale). `width`/`height` are the physical buffer size.
    scale: f32 = 1,

    pub fn init(pixels: []Color, width: i32, height: i32) Canvas {
        return .{ .pixels = pixels, .width = width, .height = height, .clip = .{ .x = 0, .y = 0, .w = width, .h = height } };
    }

    /// Same as `init`, but drawing coordinates are logical units scaled by `scale`.
    pub fn initScaled(pixels: []Color, width: i32, height: i32, scale: f32) Canvas {
        var cv = init(pixels, width, height);
        cv.scale = if (scale > 0) scale else 1;
        cv.clip = cv.bounds();
        return cv;
    }

    pub fn toPhys(self: *const Canvas, v: i32) i32 {
        if (self.scale == 1) return v;
        return @intFromFloat(@round(@as(f32, @floatFromInt(v)) * self.scale));
    }

    pub fn toPhysF(self: *const Canvas, v: f32) f32 {
        return v * self.scale;
    }

    pub fn toLogical(self: *const Canvas, v: i32) i32 {
        if (self.scale == 1) return v;
        return @intFromFloat(@round(@as(f32, @floatFromInt(v)) / self.scale));
    }

    pub fn mapRect(self: *const Canvas, r: Rect) Rect {
        if (self.scale == 1) return r;
        const x0 = self.toPhys(r.x);
        const y0 = self.toPhys(r.y);
        const x1 = self.toPhys(r.x + r.w);
        const y1 = self.toPhys(r.y + r.h);
        return .{ .x = x0, .y = y0, .w = x1 - x0, .h = y1 - y0 };
    }

    /// Logical bounds.
    pub fn bounds(self: *const Canvas) Rect {
        return .{ .x = 0, .y = 0, .w = self.toLogical(self.width), .h = self.toLogical(self.height) };
    }

    pub fn clear(self: *Canvas, c: Color) void {
        @memset(self.pixels, c);
    }

    /// Writes one physical pixel (no scaling).
    pub fn putPixelPhysical(self: *Canvas, x: i32, y: i32, c: Color) void {
        if (self.scale != 1) {
            const pc = self.mapRect(self.clip);
            if (!pc.contains(x, y)) return;
        } else if (!self.clip.contains(x, y)) return;
        if (x < 0 or y < 0 or x >= self.width or y >= self.height) return;
        const i: usize = @intCast(y * self.width + x);
        self.pixels[i] = blend(self.pixels[i], c);
    }

    pub fn blendCoveragePhysical(self: *Canvas, x: i32, y: i32, c: Color, coverage: u8) void {
        if (coverage == 0) return;
        self.putPixelPhysical(x, y, color_mod.withAlpha(c, coverage));
    }

    /// Logical pixel.
    pub fn putPixel(self: *Canvas, x: i32, y: i32, c: Color) void {
        if (self.scale != 1) {
            const r = self.mapRect(.{ .x = x, .y = y, .w = 1, .h = 1 });
            var yy = r.y;
            while (yy < r.y + @max(r.h, 1)) : (yy += 1) {
                var xx = r.x;
                while (xx < r.x + @max(r.w, 1)) : (xx += 1) self.putPixelPhysical(xx, yy, c);
            }
            return;
        }
        if (!self.clip.contains(x, y)) return;
        if (x < 0 or y < 0 or x >= self.width or y >= self.height) return;
        const i: usize = @intCast(y * self.width + x);
        self.pixels[i] = blend(self.pixels[i], c);
    }

    /// Blends a coverage mask sample (0..255) of color `c`.
    pub fn blendCoverage(self: *Canvas, x: i32, y: i32, c: Color, coverage: u8) void {
        if (coverage == 0) return;
        self.putPixel(x, y, color_mod.withAlpha(c, coverage));
    }

    pub fn fillRect(self: *Canvas, logical: Rect, c: Color) void {
        const r = self.mapRect(logical);
        const rr = r.intersect(self.mapRect(self.clip)).intersect(.{ .x = 0, .y = 0, .w = self.width, .h = self.height });
        if (rr.isEmpty()) return;
        var y = rr.y;
        while (y < rr.y + rr.h) : (y += 1) {
            var x = rr.x;
            while (x < rr.x + rr.w) : (x += 1) {
                const i: usize = @intCast(y * self.width + x);
                self.pixels[i] = blend(self.pixels[i], c);
            }
        }
    }

    pub fn strokeRect(self: *Canvas, r: Rect, thickness: i32, c: Color) void {
        self.fillRect(.{ .x = r.x, .y = r.y, .w = r.w, .h = thickness }, c);
        self.fillRect(.{ .x = r.x, .y = r.y + r.h - thickness, .w = r.w, .h = thickness }, c);
        self.fillRect(.{ .x = r.x, .y = r.y, .w = thickness, .h = r.h }, c);
        self.fillRect(.{ .x = r.x + r.w - thickness, .y = r.y, .w = thickness, .h = r.h }, c);
    }

    /// Coverage (0..255) of pixel (x, y) by a rounded rectangle.
    fn roundedCoverage(r: Rect, radius: i32, x: i32, y: i32) u8 {
        const fx: f32 = @as(f32, @floatFromInt(x)) + 0.5;
        const fy: f32 = @as(f32, @floatFromInt(y)) + 0.5;
        const left: f32 = @floatFromInt(r.x);
        const top: f32 = @floatFromInt(r.y);
        const right: f32 = @floatFromInt(r.x + r.w);
        const bottom: f32 = @floatFromInt(r.y + r.h);
        if (fx < left or fx > right or fy < top or fy > bottom) return 0;
        const rad: f32 = @floatFromInt(@min(radius, @divTrunc(@min(r.w, r.h), 2)));
        if (rad <= 0) return 255;
        var cx: f32 = fx;
        var cy: f32 = fy;
        var in_corner = false;
        if (fx < left + rad) {
            cx = left + rad;
            if (fy < top + rad) {
                cy = top + rad;
                in_corner = true;
            } else if (fy > bottom - rad) {
                cy = bottom - rad;
                in_corner = true;
            }
        } else if (fx > right - rad) {
            cx = right - rad;
            if (fy < top + rad) {
                cy = top + rad;
                in_corner = true;
            } else if (fy > bottom - rad) {
                cy = bottom - rad;
                in_corner = true;
            }
        }
        if (!in_corner) return 255;
        const dx = fx - cx;
        const dy = fy - cy;
        const dist = @sqrt(dx * dx + dy * dy);
        const cov = rad + 0.5 - dist;
        if (cov <= 0) return 0;
        if (cov >= 1) return 255;
        return @intFromFloat(cov * 255.0);
    }

    pub fn fillRoundedRect(self: *Canvas, logical: Rect, radius_l: i32, c: Color) void {
        if (radius_l <= 0) return self.fillRect(logical, c);
        const r = self.mapRect(logical);
        const radius = self.toPhys(radius_l);
        const rr = r.intersect(self.mapRect(self.clip)).intersect(.{ .x = 0, .y = 0, .w = self.width, .h = self.height });
        if (rr.isEmpty()) return;
        var y = rr.y;
        while (y < rr.y + rr.h) : (y += 1) {
            var x = rr.x;
            while (x < rr.x + rr.w) : (x += 1) {
                const cov = roundedCoverage(r, radius, x, y);
                if (cov == 0) continue;
                const i: usize = @intCast(y * self.width + x);
                self.pixels[i] = blend(self.pixels[i], color_mod.withAlpha(c, cov));
            }
        }
    }

    /// Rounded rectangle outline (skips the opaque interior of `inner` for speed).
    pub fn strokeRoundedRect(self: *Canvas, logical: Rect, radius_l: i32, thickness_l: i32, c: Color) void {
        if (logical.w <= 0 or logical.h <= 0) return;
        const r = self.mapRect(logical);
        const radius = self.toPhys(radius_l);
        const thickness = @max(1, self.toPhys(thickness_l));
        const rr = r.intersect(self.mapRect(self.clip)).intersect(.{ .x = 0, .y = 0, .w = self.width, .h = self.height });
        if (rr.isEmpty()) return;
        const inner = r.inset(thickness);
        const in_rad = @max(0, @min(radius - thickness, @divTrunc(@min(inner.w, inner.h), 2)));
        const skip_x0 = inner.x + in_rad + 1;
        const skip_x1 = inner.x + inner.w - in_rad - 1;
        const skip_y0 = inner.y + 1;
        const skip_y1 = inner.y + inner.h - 1;
        const can_skip = !inner.isEmpty() and skip_x0 < skip_x1 and skip_y0 < skip_y1;
        var y = rr.y;
        while (y < rr.y + rr.h) : (y += 1) {
            const in_skip_y = can_skip and y >= skip_y0 and y < skip_y1;
            var x = rr.x;
            while (x < rr.x + rr.w) : (x += 1) {
                if (in_skip_y and x == skip_x0) {
                    x = skip_x1 - 1;
                    continue;
                }
                const outer = roundedCoverage(r, radius, x, y);
                const in = if (inner.isEmpty()) 0 else roundedCoverage(inner, radius - thickness, x, y);
                if (outer <= in) continue;
                const i: usize = @intCast(y * self.width + x);
                self.pixels[i] = blend(self.pixels[i], color_mod.withAlpha(c, outer - in));
            }
        }
    }

    pub fn fillCircle(self: *Canvas, cx: i32, cy: i32, radius: i32, c: Color) void {
        if (radius <= 0) return;
        self.fillRoundedRect(.{ .x = cx - radius, .y = cy - radius, .w = radius * 2, .h = radius * 2 }, radius, c);
    }

    /// Soft drop shadow under a rounded rectangle.
    pub fn shadow(self: *Canvas, r: Rect, radius: i32, spread: i32, c: Color) void {
        if (r.w <= 0 or r.h <= 0 or spread <= 0) return;
        var s = spread;
        while (s > 0) : (s -= 1) {
            const a: u8 = @intCast(@divTrunc(@as(i32, color_mod.alpha(c)), spread + 1));
            self.strokeRoundedRect(.{ .x = r.x - s, .y = r.y - s + 1, .w = r.w + 2 * s, .h = r.h + 2 * s }, radius + s, 1, color_mod.withAlpha(c, a));
        }
    }

    /// Vertical gradient.
    pub fn verticalGradient(self: *Canvas, r: Rect, top: Color, bottom: Color) void {
        if (r.h <= 0) return;
        var y = r.y;
        while (y < r.y + r.h) : (y += 1) {
            const t: u8 = @intCast(@divTrunc((y - r.y) * 255, @max(1, r.h - 1)));
            self.fillRect(.{ .x = r.x, .y = y, .w = r.w, .h = 1 }, color_mod.lerp(top, bottom, t));
        }
    }

    /// Copies to a wl_shm buffer, converting to premultiplied alpha.
    pub fn copyPremultiplied(self: *const Canvas, dst: []u32) void {
        const n = @min(dst.len, self.pixels.len);
        for (0..n) |i| dst[i] = color_mod.premultiply(self.pixels[i]);
    }

    /// Writes a binary PPM (P6) for debugging / previews.
    pub fn writePpm(self: *const Canvas, alloc: std.mem.Allocator, path: []const u8, bg: Color) !void {
        var list: std.ArrayList(u8) = .empty;
        defer list.deinit(alloc);
        var hdr: [64]u8 = undefined;
        const h = try std.fmt.bufPrint(&hdr, "P6\n{d} {d}\n255\n", .{ self.width, self.height });
        try list.appendSlice(alloc, h);
        for (self.pixels) |p| {
            const flat = blend(bg | 0xff00_0000, p);
            try list.appendSlice(alloc, &.{ color_mod.red(flat), color_mod.green(flat), color_mod.blue(flat) });
        }
        try @import("../sys.zig").writeFile(path, list.items);
    }
};
