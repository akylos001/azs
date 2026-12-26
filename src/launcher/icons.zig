//! Application icon loading: resolves the `Icon=` key of a .desktop file to a
//! PNG file in the freedesktop icon directories, decodes it with libpng and
//! caches a smoothly scaled RGBA image for the launcher.
const std = @import("std");
const c = @import("c");
const sys = @import("../sys.zig");
const canvas_mod = @import("../ui/canvas.zig");
const Canvas = canvas_mod.Canvas;
const Rect = canvas_mod.Rect;
const font_mod = @import("../ui/font.zig");

pub const icon_size: i32 = 32;

pub const Image = struct {
    w: i32,
    h: i32,
    /// straight (non-premultiplied) RGBA, 4 bytes per pixel
    rgba: []u8,
};

pub const Cache = struct {
    alloc: std.mem.Allocator,
    map: std.StringHashMap(?Image),
    size: i32 = icon_size,

    pub fn init(alloc: std.mem.Allocator) Cache {
        return .{ .alloc = alloc, .map = std.StringHashMap(?Image).init(alloc) };
    }

    pub fn deinit(self: *Cache) void {
        var it = self.map.iterator();
        while (it.next()) |e| {
            self.alloc.free(e.key_ptr.*);
            if (e.value_ptr.*) |img| self.alloc.free(img.rgba);
        }
        self.map.deinit();
    }

    pub fn clear(self: *Cache) void {
        var it = self.map.iterator();
        while (it.next()) |e| {
            self.alloc.free(e.key_ptr.*);
            if (e.value_ptr.*) |img| self.alloc.free(img.rgba);
        }
        self.map.clearRetainingCapacity();
    }

    /// Changes the decoded icon size (physical pixels); clears the cache.
    pub fn setSize(self: *Cache, size: i32) void {
        if (size == self.size) return;
        self.clear();
        self.size = size;
    }

    /// Returns a scaled icon for the desktop `Icon=` value, or null when no PNG exists.
    pub fn get(self: *Cache, icon: []const u8) ?*const Image {
        if (icon.len == 0) return null;
        if (self.map.getPtr(icon)) |v| {
            if (v.*) |*img| return img;
            return null;
        }
        var loaded: ?Image = null;
        if (resolve(self.alloc, icon)) |path| {
            defer self.alloc.free(path);
            if (decodePng(self.alloc, path)) |src| {
                defer self.alloc.free(src.rgba);
                loaded = scale(self.alloc, src, self.size) catch null;
            }
        }
        const key = self.alloc.dupe(u8, icon) catch return null;
        self.map.put(key, loaded) catch {
            self.alloc.free(key);
            if (loaded) |img| self.alloc.free(img.rgba);
            return null;
        };
        if (self.map.getPtr(icon)) |v| {
            if (v.*) |*img| return img;
        }
        return null;
    }
};

fn exists(path: []const u8) bool {
    var buf: [std.fs.max_path_bytes]u8 = undefined;
    if (path.len >= buf.len) return false;
    @memcpy(buf[0..path.len], path);
    buf[path.len] = 0;
    return sys.c.access(@ptrCast(&buf), 4) == 0;
}

fn isPng(path: []const u8) bool {
    return path.len > 4 and std.ascii.eqlIgnoreCase(path[path.len - 4 ..], ".png");
}

/// Finds a PNG file for an icon name or absolute path. Caller frees.
pub fn resolve(alloc: std.mem.Allocator, icon_in: []const u8) ?[]u8 {
    var icon = icon_in;
    if (icon.len == 0) return null;
    if (icon[0] == '/') {
        if (isPng(icon) and exists(icon)) return alloc.dupe(u8, icon) catch null;
        return null;
    }
    // "firefox.png" -> "firefox"
    for ([_][]const u8{ ".png", ".svg", ".xpm" }) |ext| {
        if (icon.len > ext.len and std.ascii.eqlIgnoreCase(icon[icon.len - ext.len ..], ext)) {
            icon = icon[0 .. icon.len - ext.len];
            break;
        }
    }
    var buf: [std.fs.max_path_bytes]u8 = undefined;
    const home = sys.getenv("HOME");

    const sizes = [_][]const u8{ "48x48", "64x64", "32x32", "128x128", "256x256", "96x96", "72x72", "512x512", "24x24", "22x22", "16x16" };
    const themes = [_][]const u8{ "hicolor", "Papirus", "Papirus-Dark", "Adwaita", "breeze", "Breeze", "Tela", "Tela-circle", "breeze-dark", "Yaru" };

    // user icons first
    if (home) |h| {
        for (themes) |theme| {
            for (sizes) |sz| {
                const p = std.fmt.bufPrint(&buf, "{s}/.local/share/icons/{s}/{s}/apps/{s}.png", .{ h, theme, sz, icon }) catch continue;
                if (exists(p)) return alloc.dupe(u8, p) catch null;
            }
        }
        for (sizes) |sz| {
            const p = std.fmt.bufPrint(&buf, "{s}/.icons/{s}/apps/{s}.png", .{ h, sz, icon }) catch continue;
            if (exists(p)) return alloc.dupe(u8, p) catch null;
        }
    }
    for (themes) |theme| {
        for (sizes) |sz| {
            const p = std.fmt.bufPrint(&buf, "/usr/share/icons/{s}/{s}/apps/{s}.png", .{ theme, sz, icon }) catch continue;
            if (exists(p)) return alloc.dupe(u8, p) catch null;
        }
    }
    // any other installed theme
    if (sys.c.opendir("/usr/share/icons")) |dir| {
        defer _ = sys.c.closedir(dir);
        while (sys.c.readdir(dir)) |ent| {
            const name = std.mem.sliceTo(&ent.name, 0);
            if (name.len == 0 or name[0] == '.') continue;
            for (sizes) |sz| {
                const p = std.fmt.bufPrint(&buf, "/usr/share/icons/{s}/{s}/apps/{s}.png", .{ name, sz, icon }) catch continue;
                if (exists(p)) return alloc.dupe(u8, p) catch null;
            }
        }
    }
    const p = std.fmt.bufPrint(&buf, "/usr/share/pixmaps/{s}.png", .{icon}) catch return null;
    if (exists(p)) return alloc.dupe(u8, p) catch null;
    if (home) |h| {
        const p2 = std.fmt.bufPrint(&buf, "{s}/.local/share/pixmaps/{s}.png", .{ h, icon }) catch return null;
        if (exists(p2)) return alloc.dupe(u8, p2) catch null;
    }
    return null;
}

/// Decodes a PNG into RGBA. Caller frees `rgba`.
pub fn decodePng(alloc: std.mem.Allocator, path: []const u8) ?Image {
    const pz = alloc.dupeSentinel(u8, path, 0) catch return null;
    defer alloc.free(pz);
    var image: c.png_image = std.mem.zeroes(c.png_image);
    image.version = c.PNG_IMAGE_VERSION;
    if (c.png_image_begin_read_from_file(&image, pz.ptr) == 0) return null;
    image.format = c.PNG_FORMAT_RGBA;
    const w: i32 = @intCast(image.width);
    const h: i32 = @intCast(image.height);
    if (w <= 0 or h <= 0 or w > 4096 or h > 4096) {
        c.png_image_free(&image);
        return null;
    }
    const size: usize = @intCast(w * h * 4);
    const buf = alloc.alloc(u8, size) catch {
        c.png_image_free(&image);
        return null;
    };
    if (c.png_image_finish_read(&image, null, buf.ptr, 0, null) == 0) {
        alloc.free(buf);
        c.png_image_free(&image);
        return null;
    }
    return .{ .w = w, .h = h, .rgba = buf };
}

/// Bilinear downscale (or upscale) into a `size` x `size` box, keeping aspect ratio.
pub fn scale(alloc: std.mem.Allocator, src: Image, size: i32) !Image {
    const out = try alloc.alloc(u8, @intCast(size * size * 4));
    @memset(out, 0);
    const sw: f32 = @floatFromInt(src.w);
    const sh: f32 = @floatFromInt(src.h);
    const factor = @min(@as(f32, @floatFromInt(size)) / sw, @as(f32, @floatFromInt(size)) / sh);
    const dw: i32 = @max(1, @as(i32, @intFromFloat(@round(sw * factor))));
    const dh: i32 = @max(1, @as(i32, @intFromFloat(@round(sh * factor))));
    const ox = @divTrunc(size - dw, 2);
    const oy = @divTrunc(size - dh, 2);
    var y: i32 = 0;
    while (y < dh) : (y += 1) {
        const fy = (@as(f32, @floatFromInt(y)) + 0.5) * sh / @as(f32, @floatFromInt(dh)) - 0.5;
        const y0f = @floor(fy);
        const ty = fy - y0f;
        const y0 = std.math.clamp(@as(i32, @intFromFloat(y0f)), 0, src.h - 1);
        const y1 = std.math.clamp(y0 + 1, 0, src.h - 1);
        var x: i32 = 0;
        while (x < dw) : (x += 1) {
            const fx = (@as(f32, @floatFromInt(x)) + 0.5) * sw / @as(f32, @floatFromInt(dw)) - 0.5;
            const x0f = @floor(fx);
            const tx = fx - x0f;
            const x0 = std.math.clamp(@as(i32, @intFromFloat(x0f)), 0, src.w - 1);
            const x1 = std.math.clamp(x0 + 1, 0, src.w - 1);
            var acc: [4]f32 = @splat(0);
            const pts = [_][3]f32{
                .{ @floatFromInt((y0 * src.w + x0) * 4), (1 - tx) * (1 - ty), 0 },
                .{ @floatFromInt((y0 * src.w + x1) * 4), tx * (1 - ty), 0 },
                .{ @floatFromInt((y1 * src.w + x0) * 4), (1 - tx) * ty, 0 },
                .{ @floatFromInt((y1 * src.w + x1) * 4), tx * ty, 0 },
            };
            // premultiply while filtering so transparent pixels do not bleed color
            var alpha: f32 = 0;
            for (pts) |pt| {
                const i: usize = @intFromFloat(pt[0]);
                const a: f32 = @floatFromInt(src.rgba[i + 3]);
                alpha += a * pt[1];
                var k: usize = 0;
                while (k < 3) : (k += 1) acc[k] += @as(f32, @floatFromInt(src.rgba[i + k])) * a * pt[1];
            }
            const di: usize = @intCast(((y + oy) * size + (x + ox)) * 4);
            var k: usize = 0;
            while (k < 3) : (k += 1) {
                const v = if (alpha > 0.5) acc[k] / alpha else 0;
                out[di + k] = @intFromFloat(std.math.clamp(v, 0, 255));
            }
            out[di + 3] = @intFromFloat(std.math.clamp(alpha, 0, 255));
        }
    }
    return .{ .w = size, .h = size, .rgba = out };
}

/// Alpha-blends an RGBA image onto the canvas at (x, y).
pub fn blit(cv: *Canvas, img: *const Image, x: i32, y: i32) void {
    var iy: i32 = 0;
    while (iy < img.h) : (iy += 1) {
        var ix: i32 = 0;
        while (ix < img.w) : (ix += 1) {
            const i: usize = @intCast((iy * img.w + ix) * 4);
            const a = img.rgba[i + 3];
            if (a == 0) continue;
            const col: canvas_mod.Color = (@as(u32, a) << 24) | (@as(u32, img.rgba[i]) << 16) | (@as(u32, img.rgba[i + 1]) << 8) | @as(u32, img.rgba[i + 2]);
            cv.blendCoveragePhysical(cv.toPhys(x) + ix, cv.toPhys(y) + iy, col, a);
        }
    }
}

const badge_colors = [_]u32{
    0xFF5B7FD6, 0xFF3E9B6E, 0xFFC26A3D, 0xFF9A5BC4, 0xFFC2506A, 0xFF3C8FA8, 0xFFB08A2E, 0xFF5E6A85,
};

/// Colored rounded-square badge with the app's first letter, used when no PNG icon exists.
pub fn drawBadge(cv: *Canvas, font: *font_mod.Font, r: Rect, name: []const u8) void {
    var hash: u32 = 2166136261;
    for (name) |b| {
        hash ^= b;
        hash *%= 16777619;
    }
    const bg = badge_colors[hash % badge_colors.len];
    cv.fillRoundedRect(r, @max(4, @divTrunc(r.w, 4)), bg);
    var it = font_mod.Utf8Iterator{ .bytes = name };
    const cp = it.next() orelse return;
    var buf: [4]u8 = undefined;
    const n = std.unicode.utf8Encode(cp, &buf) catch return;
    var letter = buf[0..n];
    var up: [4]u8 = undefined;
    if (cp < 128) {
        up[0] = std.ascii.toUpper(@intCast(cp));
        letter = up[0..1];
    }
    font.drawTextCentered(cv, r, letter, 0xFFFFFFFF);
}

test "resolve finds installed png icons and rejects missing ones" {
    const alloc = std.testing.allocator;
    if (resolve(alloc, "definitely-not-an-icon-xyz")) |p| {
        alloc.free(p);
        return error.UnexpectedIcon;
    }
    if (resolve(alloc, "/nonexistent/icon.png")) |p| {
        alloc.free(p);
        return error.UnexpectedIcon;
    }
}
