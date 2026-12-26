//! number-flow style rolling numbers: when a numeric readout changes, digits
//! that differ roll vertically (old digit slides up and out, new digit slides
//! in from below) with an ease-out curve. Idle readouts cost nothing: the
//! animation only runs for `duration_ms` after a change.
const std = @import("std");
const canvas_mod = @import("canvas.zig");
const font_mod = @import("font.zig");

pub const duration_ms: i64 = 320;
pub const max_len: usize = 96;

/// Truncate `text` to at most `max_bytes` without splitting a multi-byte UTF-8 sequence.
fn utf8Truncate(text: []const u8, max_bytes: usize) []const u8 {
    if (text.len <= max_bytes) return text;
    var end: usize = max_bytes;
    while (end > 0 and (text[end] & 0xC0) == 0x80) end -= 1;
    return text[0..end];
}

pub const Roll = struct {
    cur: [max_len]u8 = @splat(0),
    cur_len: usize = 0,
    prev: [max_len]u8 = @splat(0),
    prev_len: usize = 0,
    started_ms: i64 = 0,
    initialized: bool = false,

    pub fn current(self: *const Roll) []const u8 {
        return self.cur[0..self.cur_len];
    }

    pub fn previous(self: *const Roll) []const u8 {
        return self.prev[0..self.prev_len];
    }

    /// Records a new value. Returns true when the value changed (and an
    /// animation started). The first value is shown without animation.
    pub fn set(self: *Roll, text: []const u8, now_ms: i64) bool {
        const t = utf8Truncate(text, max_len);
        if (self.initialized and std.mem.eql(u8, self.current(), t)) return false;
        const was_init = self.initialized;
        if (was_init) {
            @memcpy(self.prev[0..self.cur_len], self.cur[0..self.cur_len]);
            self.prev_len = self.cur_len;
            self.started_ms = now_ms;
        }
        @memcpy(self.cur[0..t.len], t);
        self.cur_len = t.len;
        self.initialized = true;
        return was_init and self.prev_len > 0;
    }

    pub fn animating(self: *const Roll, now_ms: i64) bool {
        if (self.prev_len == 0 or now_ms < self.started_ms) return false;
        const dt = std.math.sub(i64, now_ms, self.started_ms) catch return false;
        return dt < duration_ms;
    }

    /// Eased progress 0..1 (ease-out cubic).
    pub fn progress(self: *const Roll, now_ms: i64) f32 {
        if (self.prev_len == 0) return 1;
        if (now_ms <= self.started_ms) return 0;
        const dt = std.math.sub(i64, now_ms, self.started_ms) catch return 1;
        if (dt >= duration_ms) return 1;
        const x: f32 = @as(f32, @floatFromInt(dt)) / @as(f32, @floatFromInt(duration_ms));
        const u = 1 - x;
        return 1 - u * u * u;
    }
};

fn isDigit(cp: u21) bool {
    return cp >= '0' and cp <= '9';
}

fn countCodepoints(s: []const u8) usize {
    var it = font_mod.Utf8Iterator{ .bytes = s };
    var n: usize = 0;
    while (it.next()) |_| n += 1;
    return n;
}

/// Draws `roll` vertically centered in `r`, starting at x. Returns the width.
pub fn draw(cv: *canvas_mod.Canvas, font: *font_mod.Font, x: i32, r: canvas_mod.Rect, roll: *const Roll, now_ms: i64, col: canvas_mod.Color) i32 {
    if (r.w <= 0 or r.h <= 0) return 0;
    const cur = roll.current();
    if (cur.len == 0) return 0;
    const t = roll.progress(now_ms);
    const prev = roll.previous();
    if (t >= 1 or prev.len == 0 or countCodepoints(prev) != countCodepoints(cur)) {
        return font.drawTextCenteredY(cv, x, r, cur, col);
    }
    const baseline = r.y + @divTrunc(r.h + font.ascent() - @divTrunc(font.ascent(), 4), 2);
    const lh = @max(font.lineHeight(), 8);
    const shift: i32 = @intFromFloat(@round(t * @as(f32, @floatFromInt(lh))));
    var pen = x;
    var a = font_mod.Utf8Iterator{ .bytes = cur };
    var b = font_mod.Utf8Iterator{ .bytes = prev };
    var buf_a: [4]u8 = undefined;
    var buf_b: [4]u8 = undefined;
    const old_clip = cv.clip;
    while (a.next()) |cp| {
        const old = b.next() orelse cp;
        const na = std.unicode.utf8Encode(cp, &buf_a) catch 0;
        const sa = buf_a[0..na];
        const w = font.textWidth(sa);
        if (cp != old and isDigit(cp) and isDigit(old)) {
            const nb = std.unicode.utf8Encode(old, &buf_b) catch 0;
            const sb = buf_b[0..nb];
            cv.clip = old_clip.intersect(.{ .x = pen - 1, .y = r.y, .w = w + 2, .h = r.h });
            _ = font.drawText(cv, pen, baseline - shift, sb, col);
            _ = font.drawText(cv, pen, baseline + lh - shift, sa, col);
            cv.clip = old_clip;
        } else {
            _ = font.drawText(cv, pen, baseline, sa, col);
        }
        pen += w;
    }
    cv.clip = old_clip;
    return pen - x;
}

/// Width of the current value.
pub fn width(font: *font_mod.Font, roll: *const Roll) i32 {
    return font.textWidth(roll.current());
}

test "roll: first value snaps, later changes animate then settle" {
    var r = Roll{};
    try std.testing.expect(!r.set("45%", 1000));
    try std.testing.expect(!r.animating(1000));
    try std.testing.expect(r.set("46%", 2000));
    try std.testing.expect(r.animating(2000));
    try std.testing.expect(r.animating(2000 + duration_ms - 1));
    try std.testing.expect(!r.animating(2000 + duration_ms));
    try std.testing.expectEqual(@as(f32, 0), r.progress(2000));
    try std.testing.expectEqual(@as(f32, 1), r.progress(5000));
    try std.testing.expect(r.progress(2100) > 0.5); // ease-out is fast at the start
    try std.testing.expect(!r.set("46%", 2100));
    try std.testing.expectEqualStrings("45%", r.previous());
    try std.testing.expectEqualStrings("46%", r.current());
}

test "roll: handles negative time delta, extreme overflow, and UTF-8 truncation safely" {
    var r = Roll{};
    _ = r.set("内存 42%", 1000);
    _ = r.set("内存 48%", 2000);
    try std.testing.expect(!r.animating(1500));
    try std.testing.expectEqual(@as(f32, 0), r.progress(1500));
    try std.testing.expect(!r.animating(std.math.minInt(i64)));
    try std.testing.expectEqual(@as(f32, 0), r.progress(std.math.minInt(i64)));
    try std.testing.expect(!r.animating(std.math.maxInt(i64)));
    try std.testing.expectEqual(@as(f32, 1), r.progress(std.math.maxInt(i64)));

    // Long Chinese string (> max_len bytes) must remain valid UTF-8.
    const long_zh = "周六十二月二十六日系统状态监控信息超长文本测试一二三四五六七八九十甲乙丙丁戊己庚辛壬癸子丑寅卯辰巳午未申酉戌亥";
    _ = r.set(long_zh, 3000);
    try std.testing.expect(std.unicode.utf8ValidateSlice(r.current()));
}
