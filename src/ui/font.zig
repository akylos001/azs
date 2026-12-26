//! Text rendering: Fontconfig finds a sans-serif font (preferring one that
//! covers Simplified Chinese) plus a CJK fallback face; FreeType rasterizes
//! glyphs into a small cache. If no font can be found at all, a built-in 5x7
//! bitmap font is used for ASCII so the shell still shows readable text.
const std = @import("std");
const c = @import("c");
const canvas_mod = @import("canvas.zig");
const Canvas = canvas_mod.Canvas;
const Color = canvas_mod.Color;

const Glyph = struct {
    w: i32,
    h: i32,
    left: i32,
    top: i32,
    advance: i32,
    bitmap: []u8, // coverage, w*h
    face: u8,
};

const Face = struct {
    face: c.FT_Face,
    path: []u8,
};

pub const Font = struct {
    alloc: std.mem.Allocator,
    lib: c.FT_Library = null,
    faces: [2]?Face = .{ null, null },
    size_px: u32,
    cache: std.AutoHashMap(u32, Glyph),
    family: []u8,

    pub fn init(alloc: std.mem.Allocator, size_px: u32, preferred_family: []const u8) Font {
        var f = Font{
            .alloc = alloc,
            .size_px = @max(6, size_px),
            .cache = std.AutoHashMap(u32, Glyph).init(alloc),
            .family = alloc.dupe(u8, "bitmap") catch @constCast("bitmap"),
        };
        if (c.FT_Init_FreeType(&f.lib) != 0) {
            f.lib = null;
            return f;
        }
        if (discover(alloc, preferred_family, false)) |p| {
            f.loadFace(0, p);
            alloc.free(p);
        }
        if (discover(alloc, "sans-serif", true)) |p| {
            if (f.faces[0] == null or !std.mem.eql(u8, f.faces[0].?.path, p)) f.loadFace(1, p);
            alloc.free(p);
        }
        if (f.faces[0] == null and f.faces[1] != null) {
            f.faces[0] = f.faces[1];
            f.faces[1] = null;
        }
        if (f.faces[0]) |fc| {
            alloc.free(f.family);
            f.family = alloc.dupe(u8, if (fc.face.*.family_name) |fn_| std.mem.span(@as([*:0]const u8, @ptrCast(fn_))) else "unknown") catch @constCast("unknown");
        }
        return f;
    }

    fn loadFace(self: *Font, idx: usize, path: []const u8) void {
        const pz = self.alloc.dupeSentinel(u8, path, 0) catch return;
        defer self.alloc.free(pz);
        var face: c.FT_Face = null;
        if (c.FT_New_Face(self.lib, pz.ptr, 0, &face) != 0) return;
        _ = c.FT_Set_Pixel_Sizes(face, 0, self.size_px);
        const copy = self.alloc.dupe(u8, path) catch {
            _ = c.FT_Done_Face(face);
            return;
        };
        self.faces[idx] = .{ .face = face, .path = copy };
    }

    pub fn deinit(self: *Font) void {
        var it = self.cache.valueIterator();
        while (it.next()) |g| self.alloc.free(g.bitmap);
        self.cache.deinit();
        for (&self.faces) |*f| {
            if (f.*) |fc| {
                _ = c.FT_Done_Face(fc.face);
                self.alloc.free(fc.path);
            }
            f.* = null;
        }
        if (self.lib != null) _ = c.FT_Done_FreeType(self.lib);
        self.alloc.free(self.family);
    }

    pub fn setSize(self: *Font, size_px: u32) void {
        const s = @max(6, size_px);
        if (s == self.size_px) return;
        self.size_px = s;
        var it = self.cache.valueIterator();
        while (it.next()) |g| self.alloc.free(g.bitmap);
        self.cache.clearRetainingCapacity();
        for (self.faces) |f| if (f) |fc| {
            _ = c.FT_Set_Pixel_Sizes(fc.face, 0, s);
        };
    }

    pub fn hasVectorFont(self: *const Font) bool {
        return self.faces[0] != null;
    }

    pub fn primaryPath(self: *const Font) []const u8 {
        if (self.faces[0]) |f| return f.path;
        return "(built-in bitmap font)";
    }

    pub fn fallbackPath(self: *const Font) []const u8 {
        if (self.faces[1]) |f| return f.path;
        return "(none)";
    }

    pub fn supportsCjk(self: *const Font) bool {
        for (self.faces) |f| if (f) |fc| {
            if (c.FT_Get_Char_Index(fc.face, 0x4E2D) != 0) return true; // 中
        };
        return false;
    }

    pub fn lineHeight(self: *const Font) i32 {
        if (self.faces[0]) |f| {
            const m = f.face.*.size.*.metrics;
            const h: i32 = @intCast(m.height >> 6);
            if (h > 0) return h;
        }
        return @intCast(self.size_px + 4);
    }

    pub fn ascent(self: *const Font) i32 {
        if (self.faces[0]) |f| {
            const a: i32 = @intCast(f.face.*.size.*.metrics.ascender >> 6);
            if (a > 0) return a;
        }
        return @intCast(self.size_px);
    }

    fn glyph(self: *Font, cp: u21) ?*const Glyph {
        if (self.cache.getPtr(cp)) |g| return g;
        if (self.faces[0] == null) return null;
        var chosen: u8 = 0;
        var index: c.FT_UInt = 0;
        for (self.faces, 0..) |f, i| {
            if (f) |fc| {
                const gi = c.FT_Get_Char_Index(fc.face, cp);
                if (gi != 0) {
                    index = gi;
                    chosen = @intCast(i);
                    break;
                }
            }
        }
        const face = (self.faces[chosen] orelse self.faces[0].?).face;
        if (index == 0) index = c.FT_Get_Char_Index(face, cp);
        if (c.FT_Load_Glyph(face, index, c.FT_LOAD_RENDER) != 0) return null;
        const g = face.*.glyph;
        const bm = g.*.bitmap;
        const w: i32 = @intCast(bm.width);
        const h: i32 = @intCast(bm.rows);
        const data = self.alloc.alloc(u8, @intCast(w * h)) catch return null;
        if (bm.buffer != null and w > 0 and h > 0) {
            const pitch: i32 = bm.pitch;
            var y: i32 = 0;
            while (y < h) : (y += 1) {
                const src_row: usize = @intCast(if (pitch >= 0) y * pitch else (h - 1 - y) * -pitch);
                var x: i32 = 0;
                while (x < w) : (x += 1) {
                    const di: usize = @intCast(y * w + x);
                    if (bm.pixel_mode == c.FT_PIXEL_MODE_MONO) {
                        const byte = bm.buffer[src_row + @as(usize, @intCast(x >> 3))];
                        const bit: u3 = @intCast(7 - @mod(x, 8));
                        data[di] = if ((byte >> bit) & 1 == 1) 255 else 0;
                    } else {
                        data[di] = bm.buffer[src_row + @as(usize, @intCast(x))];
                    }
                }
            }
        }
        const gl = Glyph{
            .w = w,
            .h = h,
            .left = g.*.bitmap_left,
            .top = g.*.bitmap_top,
            .advance = @intCast(g.*.advance.x >> 6),
            .bitmap = data,
            .face = chosen,
        };
        self.cache.put(cp, gl) catch {
            self.alloc.free(data);
            return null;
        };
        return self.cache.getPtr(cp);
    }

    fn bitmapScale(self: *const Font) i32 {
        return @max(1, @as(i32, @intCast(self.size_px / 8)));
    }

    pub fn advanceOf(self: *Font, cp: u21) i32 {
        if (self.faces[0] == null) return 6 * self.bitmapScale();
        const g = self.glyph(cp) orelse return 6 * self.bitmapScale();
        return g.advance;
    }

    pub fn textWidth(self: *Font, text: []const u8) i32 {
        var w: i32 = 0;
        var it = Utf8Iterator{ .bytes = text };
        while (it.next()) |cp| w += self.advanceOf(cp);
        return w;
    }

    /// Draws text with the baseline at `baseline_y`. Returns the advance width.
    pub fn drawText(self: *Font, cv: *Canvas, x: i32, baseline_y: i32, text: []const u8, col: Color) i32 {
        var pen = x;
        var it = Utf8Iterator{ .bytes = text };
        while (it.next()) |cp| {
            if (self.faces[0] == null) {
                pen += self.drawBitmapGlyph(cv, pen, baseline_y, cp, col);
                continue;
            }
            const g = self.glyph(cp) orelse {
                pen += self.drawBitmapGlyph(cv, pen, baseline_y, cp, col);
                continue;
            };
            var gy: i32 = 0;
            while (gy < g.h) : (gy += 1) {
                var gx: i32 = 0;
                while (gx < g.w) : (gx += 1) {
                    const cov = g.bitmap[@intCast(gy * g.w + gx)];
                    cv.blendCoverage(pen + g.left + gx, baseline_y - g.top + gy, col, cov);
                }
            }
            pen += g.advance;
        }
        return pen - x;
    }

    /// Draws text vertically centered in a rectangle.
    pub fn drawTextCenteredY(self: *Font, cv: *Canvas, x: i32, r: canvas_mod.Rect, text: []const u8, col: Color) i32 {
        const baseline = r.y + @divTrunc(r.h + self.ascent() - @divTrunc(self.ascent(), 4), 2);
        return self.drawText(cv, x, baseline, text, col);
    }

    /// Draws text centered horizontally and vertically in a rectangle.
    pub fn drawTextCentered(self: *Font, cv: *Canvas, r: canvas_mod.Rect, text: []const u8, col: Color) void {
        const w = self.textWidth(text);
        _ = self.drawTextCenteredY(cv, r.x + @divTrunc(r.w - w, 2), r, text, col);
    }

    /// Draws text, truncating with an ellipsis if it exceeds `max_w`.
    pub fn drawTextEllipsized(self: *Font, cv: *Canvas, x: i32, r: canvas_mod.Rect, max_w: i32, text: []const u8, col: Color, buf: []u8) void {
        if (self.textWidth(text) <= max_w) {
            _ = self.drawTextCenteredY(cv, x, r, text, col);
            return;
        }
        const ell = "…";
        const ell_w = self.textWidth(ell);
        var len: usize = 0;
        var w: i32 = 0;
        var it = Utf8Iterator{ .bytes = text };
        while (it.next()) |cp| {
            const adv = self.advanceOf(cp);
            if (w + adv + ell_w > max_w) break;
            w += adv;
            len = it.i;
        }
        if (len + ell.len <= buf.len) {
            @memcpy(buf[0..len], text[0..len]);
            @memcpy(buf[len..][0..ell.len], ell);
            _ = self.drawTextCenteredY(cv, x, r, buf[0 .. len + ell.len], col);
        }
    }

    fn drawBitmapGlyph(self: *Font, cv: *Canvas, x: i32, baseline_y: i32, cp: u21, col: Color) i32 {
        const s = self.bitmapScale();
        const rows = bitmapRows(cp);
        for (rows, 0..) |row, ry| {
            var rx: u3 = 0;
            while (true) : (rx += 1) {
                if ((row >> (4 - rx)) & 1 == 1) {
                    var dy: i32 = 0;
                    while (dy < s) : (dy += 1) {
                        var dx: i32 = 0;
                        while (dx < s) : (dx += 1) {
                            cv.putPixel(x + @as(i32, rx) * s + dx, baseline_y - 7 * s + @as(i32, @intCast(ry)) * s + dy, col);
                        }
                    }
                }
                if (rx == 4) break;
            }
        }
        return 6 * s;
    }
};

pub const Utf8Iterator = struct {
    bytes: []const u8,
    i: usize = 0,

    pub fn next(self: *Utf8Iterator) ?u21 {
        if (self.i >= self.bytes.len) return null;
        const len = std.unicode.utf8ByteSequenceLength(self.bytes[self.i]) catch {
            self.i += 1;
            return 0xFFFD;
        };
        if (self.i + len > self.bytes.len) {
            self.i = self.bytes.len;
            return 0xFFFD;
        }
        const cp = std.unicode.utf8Decode(self.bytes[self.i..][0..len]) catch {
            self.i += 1;
            return 0xFFFD;
        };
        self.i += len;
        return cp;
    }
};

/// Uses Fontconfig to find a font file. `cjk` requests Simplified Chinese coverage.
pub fn discover(alloc: std.mem.Allocator, family: []const u8, cjk: bool) ?[]u8 {
    _ = c.FcInit();
    const fam = alloc.dupeSentinel(u8, if (family.len == 0) "sans-serif" else family, 0) catch return null;
    defer alloc.free(fam);
    const pat = c.FcNameParse(fam.ptr) orelse return null;
    defer c.FcPatternDestroy(pat);
    if (cjk) {
        _ = c.FcPatternAddString(pat, "lang", "zh-cn");
    }
    _ = c.FcPatternAddInteger(pat, "slant", c.FC_SLANT_ROMAN);
    _ = c.FcConfigSubstitute(null, pat, c.FcMatchPattern);
    c.FcDefaultSubstitute(pat);
    var result: c.FcResult = undefined;
    const m = c.FcFontMatch(null, pat, &result) orelse return null;
    defer c.FcPatternDestroy(m);
    var file: [*c]c.FcChar8 = null;
    if (c.FcPatternGetString(m, "file", 0, &file) != c.FcResultMatch or file == null) return null;
    const path = std.mem.span(@as([*:0]const u8, @ptrCast(file)));
    return alloc.dupe(u8, path) catch null;
}

// 5x7 bitmap font for ASCII 32..126 (fallback only).
const bitmap_font = [95][7]u8{
    .{ 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00 }, // space
    .{ 0x04, 0x04, 0x04, 0x04, 0x04, 0x00, 0x04 }, // !
    .{ 0x0A, 0x0A, 0x0A, 0x00, 0x00, 0x00, 0x00 }, // "
    .{ 0x0A, 0x0A, 0x1F, 0x0A, 0x1F, 0x0A, 0x0A }, // #
    .{ 0x04, 0x0F, 0x14, 0x0E, 0x05, 0x1E, 0x04 }, // $
    .{ 0x18, 0x19, 0x02, 0x04, 0x08, 0x13, 0x03 }, // %
    .{ 0x0C, 0x12, 0x14, 0x08, 0x15, 0x12, 0x0D }, // &
    .{ 0x04, 0x04, 0x08, 0x00, 0x00, 0x00, 0x00 }, // '
    .{ 0x02, 0x04, 0x08, 0x08, 0x08, 0x04, 0x02 }, // (
    .{ 0x08, 0x04, 0x02, 0x02, 0x02, 0x04, 0x08 }, // )
    .{ 0x00, 0x04, 0x15, 0x0E, 0x15, 0x04, 0x00 }, // *
    .{ 0x00, 0x04, 0x04, 0x1F, 0x04, 0x04, 0x00 }, // +
    .{ 0x00, 0x00, 0x00, 0x00, 0x0C, 0x04, 0x08 }, // ,
    .{ 0x00, 0x00, 0x00, 0x1F, 0x00, 0x00, 0x00 }, // -
    .{ 0x00, 0x00, 0x00, 0x00, 0x00, 0x0C, 0x0C }, // .
    .{ 0x00, 0x01, 0x02, 0x04, 0x08, 0x10, 0x00 }, // /
    .{ 0x0E, 0x11, 0x13, 0x15, 0x19, 0x11, 0x0E }, // 0
    .{ 0x04, 0x0C, 0x04, 0x04, 0x04, 0x04, 0x0E }, // 1
    .{ 0x0E, 0x11, 0x01, 0x02, 0x04, 0x08, 0x1F }, // 2
    .{ 0x1F, 0x02, 0x04, 0x02, 0x01, 0x11, 0x0E }, // 3
    .{ 0x02, 0x06, 0x0A, 0x12, 0x1F, 0x02, 0x02 }, // 4
    .{ 0x1F, 0x10, 0x1E, 0x01, 0x01, 0x11, 0x0E }, // 5
    .{ 0x06, 0x08, 0x10, 0x1E, 0x11, 0x11, 0x0E }, // 6
    .{ 0x1F, 0x01, 0x02, 0x04, 0x08, 0x08, 0x08 }, // 7
    .{ 0x0E, 0x11, 0x11, 0x0E, 0x11, 0x11, 0x0E }, // 8
    .{ 0x0E, 0x11, 0x11, 0x0F, 0x01, 0x02, 0x0C }, // 9
    .{ 0x00, 0x0C, 0x0C, 0x00, 0x0C, 0x0C, 0x00 }, // :
    .{ 0x00, 0x0C, 0x0C, 0x00, 0x0C, 0x04, 0x08 }, // ;
    .{ 0x02, 0x04, 0x08, 0x10, 0x08, 0x04, 0x02 }, // <
    .{ 0x00, 0x00, 0x1F, 0x00, 0x1F, 0x00, 0x00 }, // =
    .{ 0x08, 0x04, 0x02, 0x01, 0x02, 0x04, 0x08 }, // >
    .{ 0x0E, 0x11, 0x01, 0x02, 0x04, 0x00, 0x04 }, // ?
    .{ 0x0E, 0x11, 0x17, 0x15, 0x17, 0x10, 0x0E }, // @
    .{ 0x0E, 0x11, 0x11, 0x1F, 0x11, 0x11, 0x11 }, // A
    .{ 0x1E, 0x11, 0x11, 0x1E, 0x11, 0x11, 0x1E }, // B
    .{ 0x0E, 0x11, 0x10, 0x10, 0x10, 0x11, 0x0E }, // C
    .{ 0x1C, 0x12, 0x11, 0x11, 0x11, 0x12, 0x1C }, // D
    .{ 0x1F, 0x10, 0x10, 0x1E, 0x10, 0x10, 0x1F }, // E
    .{ 0x1F, 0x10, 0x10, 0x1E, 0x10, 0x10, 0x10 }, // F
    .{ 0x0E, 0x11, 0x10, 0x17, 0x11, 0x11, 0x0F }, // G
    .{ 0x11, 0x11, 0x11, 0x1F, 0x11, 0x11, 0x11 }, // H
    .{ 0x0E, 0x04, 0x04, 0x04, 0x04, 0x04, 0x0E }, // I
    .{ 0x07, 0x02, 0x02, 0x02, 0x02, 0x12, 0x0C }, // J
    .{ 0x11, 0x12, 0x14, 0x18, 0x14, 0x12, 0x11 }, // K
    .{ 0x10, 0x10, 0x10, 0x10, 0x10, 0x10, 0x1F }, // L
    .{ 0x11, 0x1B, 0x15, 0x15, 0x11, 0x11, 0x11 }, // M
    .{ 0x11, 0x11, 0x19, 0x15, 0x13, 0x11, 0x11 }, // N
    .{ 0x0E, 0x11, 0x11, 0x11, 0x11, 0x11, 0x0E }, // O
    .{ 0x1E, 0x11, 0x11, 0x1E, 0x10, 0x10, 0x10 }, // P
    .{ 0x0E, 0x11, 0x11, 0x11, 0x15, 0x12, 0x0D }, // Q
    .{ 0x1E, 0x11, 0x11, 0x1E, 0x14, 0x12, 0x11 }, // R
    .{ 0x0F, 0x10, 0x10, 0x0E, 0x01, 0x01, 0x1E }, // S
    .{ 0x1F, 0x04, 0x04, 0x04, 0x04, 0x04, 0x04 }, // T
    .{ 0x11, 0x11, 0x11, 0x11, 0x11, 0x11, 0x0E }, // U
    .{ 0x11, 0x11, 0x11, 0x11, 0x11, 0x0A, 0x04 }, // V
    .{ 0x11, 0x11, 0x11, 0x15, 0x15, 0x1B, 0x11 }, // W
    .{ 0x11, 0x11, 0x0A, 0x04, 0x0A, 0x11, 0x11 }, // X
    .{ 0x11, 0x11, 0x0A, 0x04, 0x04, 0x04, 0x04 }, // Y
    .{ 0x1F, 0x01, 0x02, 0x04, 0x08, 0x10, 0x1F }, // Z
    .{ 0x0E, 0x08, 0x08, 0x08, 0x08, 0x08, 0x0E }, // [
    .{ 0x00, 0x10, 0x08, 0x04, 0x02, 0x01, 0x00 }, // backslash
    .{ 0x0E, 0x02, 0x02, 0x02, 0x02, 0x02, 0x0E }, // ]
    .{ 0x04, 0x0A, 0x11, 0x00, 0x00, 0x00, 0x00 }, // ^
    .{ 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x1F }, // _
    .{ 0x08, 0x04, 0x02, 0x00, 0x00, 0x00, 0x00 }, // `
    .{ 0x00, 0x00, 0x0E, 0x01, 0x0F, 0x11, 0x0F }, // a
    .{ 0x10, 0x10, 0x16, 0x19, 0x11, 0x11, 0x1E }, // b
    .{ 0x00, 0x00, 0x0E, 0x10, 0x10, 0x11, 0x0E }, // c
    .{ 0x01, 0x01, 0x0D, 0x13, 0x11, 0x11, 0x0F }, // d
    .{ 0x00, 0x00, 0x0E, 0x11, 0x1F, 0x10, 0x0E }, // e
    .{ 0x06, 0x09, 0x08, 0x1C, 0x08, 0x08, 0x08 }, // f
    .{ 0x00, 0x0F, 0x11, 0x11, 0x0F, 0x01, 0x0E }, // g
    .{ 0x10, 0x10, 0x16, 0x19, 0x11, 0x11, 0x11 }, // h
    .{ 0x04, 0x00, 0x0C, 0x04, 0x04, 0x04, 0x0E }, // i
    .{ 0x02, 0x00, 0x06, 0x02, 0x02, 0x12, 0x0C }, // j
    .{ 0x10, 0x10, 0x12, 0x14, 0x18, 0x14, 0x12 }, // k
    .{ 0x0C, 0x04, 0x04, 0x04, 0x04, 0x04, 0x0E }, // l
    .{ 0x00, 0x00, 0x1A, 0x15, 0x15, 0x11, 0x11 }, // m
    .{ 0x00, 0x00, 0x16, 0x19, 0x11, 0x11, 0x11 }, // n
    .{ 0x00, 0x00, 0x0E, 0x11, 0x11, 0x11, 0x0E }, // o
    .{ 0x00, 0x00, 0x1E, 0x11, 0x1E, 0x10, 0x10 }, // p
    .{ 0x00, 0x00, 0x0D, 0x13, 0x0F, 0x01, 0x01 }, // q
    .{ 0x00, 0x00, 0x16, 0x19, 0x10, 0x10, 0x10 }, // r
    .{ 0x00, 0x00, 0x0E, 0x10, 0x0E, 0x01, 0x1E }, // s
    .{ 0x08, 0x08, 0x1C, 0x08, 0x08, 0x09, 0x06 }, // t
    .{ 0x00, 0x00, 0x11, 0x11, 0x11, 0x13, 0x0D }, // u
    .{ 0x00, 0x00, 0x11, 0x11, 0x11, 0x0A, 0x04 }, // v
    .{ 0x00, 0x00, 0x11, 0x11, 0x15, 0x15, 0x0A }, // w
    .{ 0x00, 0x00, 0x11, 0x0A, 0x04, 0x0A, 0x11 }, // x
    .{ 0x00, 0x00, 0x11, 0x11, 0x0F, 0x01, 0x0E }, // y
    .{ 0x00, 0x00, 0x1F, 0x02, 0x04, 0x08, 0x1F }, // z
    .{ 0x02, 0x04, 0x04, 0x08, 0x04, 0x04, 0x02 }, // {
    .{ 0x04, 0x04, 0x04, 0x04, 0x04, 0x04, 0x04 }, // |
    .{ 0x08, 0x04, 0x04, 0x02, 0x04, 0x04, 0x08 }, // }
    .{ 0x00, 0x00, 0x08, 0x15, 0x02, 0x00, 0x00 }, // ~
};

fn bitmapRows(cp: u21) [7]u8 {
    if (cp >= 32 and cp <= 126) return bitmap_font[cp - 32];
    return .{ 0x1F, 0x11, 0x11, 0x11, 0x11, 0x11, 0x1F }; // box for unknown
}
