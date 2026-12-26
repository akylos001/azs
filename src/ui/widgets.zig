//! Basic widgets used by the AZS panel, launcher, notification center and
//! control center: Label, Button, TextInput, Panel, Popup, List, plus
//! CheckBox, Slider, Switch and a scrollable list view.
const std = @import("std");
const canvas_mod = @import("canvas.zig");
const font_mod = @import("font.zig");
const theme_mod = @import("../theme/theme.zig");
const color_mod = @import("color.zig");

pub const Rect = canvas_mod.Rect;
pub const Canvas = canvas_mod.Canvas;
pub const Color = canvas_mod.Color;
pub const Font = font_mod.Font;
pub const Theme = theme_mod.Theme;

pub const Align = enum { start, center, end };

pub const Label = struct {
    text: []const u8,
    color: ?Color = null,
    alignment: Align = .start,

    pub fn draw(self: Label, cv: *Canvas, font: *Font, theme: *const Theme, r: Rect) void {
        const col = self.color orelse theme.foreground;
        switch (self.alignment) {
            .start => _ = font.drawTextCenteredY(cv, r.x, r, self.text, col),
            .center => font.drawTextCentered(cv, r, self.text, col),
            .end => _ = font.drawTextCenteredY(cv, r.x + r.w - font.textWidth(self.text), r, self.text, col),
        }
    }
};

pub const ButtonStyle = enum { normal, accent, ghost, danger };

pub const Button = struct {
    label: []const u8,
    rect: Rect = .{ .x = 0, .y = 0, .w = 0, .h = 0 },
    style: ButtonStyle = .normal,
    hovered: bool = false,
    active: bool = false,
    enabled: bool = true,

    pub fn hit(self: *const Button, x: i32, y: i32) bool {
        return self.enabled and self.rect.contains(x, y);
    }

    pub fn draw(self: *const Button, cv: *Canvas, font: *Font, theme: *const Theme) void {
        var bg: Color = switch (self.style) {
            .normal => theme.surface_alt,
            .accent => theme.accent,
            .ghost => 0x00000000,
            .danger => theme.danger,
        };
        if (self.active and self.style != .accent) bg = theme.accent;
        if (self.hovered) bg = canvas_mod.blend(bg, theme.hover);
        if (!self.enabled) bg = theme.surface;
        cv.fillRoundedRect(self.rect, @min(@divTrunc(self.rect.h, 2), theme.corner_radius_small + 4), bg);
        const fg: Color = if (!self.enabled)
            theme.muted
        else if (self.style == .accent or self.active or self.style == .danger)
            theme.accent_foreground
        else
            theme.foreground;
        font.drawTextCentered(cv, self.rect, self.label, fg);
    }
};

pub const TextInput = struct {
    buf: [256]u8 = undefined,
    len: usize = 0,
    placeholder: []const u8 = "",
    focused: bool = true,

    pub fn text(self: *const TextInput) []const u8 {
        return self.buf[0..self.len];
    }

    pub fn clear(self: *TextInput) void {
        self.len = 0;
    }

    pub fn setText(self: *TextInput, s: []const u8) void {
        const n = @min(s.len, self.buf.len);
        @memcpy(self.buf[0..n], s[0..n]);
        self.len = n;
    }

    /// Appends UTF-8 text, ignoring control characters.
    pub fn insert(self: *TextInput, s: []const u8) void {
        for (s) |ch| {
            if (ch < 0x20 or ch == 0x7f) continue;
            if (self.len >= self.buf.len) return;
            self.buf[self.len] = ch;
            self.len += 1;
        }
    }

    /// Deletes the last UTF-8 codepoint.
    pub fn backspace(self: *TextInput) void {
        if (self.len == 0) return;
        var i = self.len - 1;
        while (i > 0 and (self.buf[i] & 0xC0) == 0x80) i -= 1;
        self.len = i;
    }

    pub fn draw(self: *const TextInput, cv: *Canvas, font: *Font, theme: *const Theme, r: Rect) void {
        cv.fillRoundedRect(r, theme.corner_radius_small, theme.surface_alt);
        if (self.focused) cv.strokeRoundedRect(r, theme.corner_radius_small, 1, theme.accent);
        const pad: i32 = 10;
        const t = self.text();
        if (t.len == 0) {
            _ = font.drawTextCenteredY(cv, r.x + pad, r, self.placeholder, theme.muted);
            if (self.focused) cv.fillRect(.{ .x = r.x + pad, .y = r.y + 6, .w = 1, .h = r.h - 12 }, theme.accent);
        } else {
            var tmp: [300]u8 = undefined;
            font.drawTextEllipsized(cv, r.x + pad, r, r.w - 2 * pad, t, theme.foreground, &tmp);
            if (self.focused) {
                const w = @min(font.textWidth(t), r.w - 2 * pad);
                cv.fillRect(.{ .x = r.x + pad + w + 1, .y = r.y + 6, .w = 1, .h = r.h - 12 }, theme.accent);
            }
        }
    }
};

/// A container surface (rounded, themed background).
pub const Panel = struct {
    rect: Rect,
    background: ?Color = null,
    radius: ?i32 = null,
    border: bool = false,

    pub fn draw(self: Panel, cv: *Canvas, theme: *const Theme) void {
        const radius = self.radius orelse theme.corner_radius;
        cv.fillRoundedRect(self.rect, radius, self.background orelse theme.surface);
        if (self.border) cv.strokeRoundedRect(self.rect, radius, 1, theme.border);
    }
};

/// Floating popup with shadow.
pub const Popup = struct {
    rect: Rect,

    pub fn draw(self: Popup, cv: *Canvas, theme: *const Theme) void {
        // Soft, diffuse layered shadow (wide faint halo + tighter contact shadow).
        cv.shadow(self.rect, theme.corner_radius, 18, color_mod.withAlpha(theme.shadow, 110));
        cv.shadow(.{ .x = self.rect.x, .y = self.rect.y + 2, .w = self.rect.w, .h = self.rect.h }, theme.corner_radius, 6, theme.shadow);
        cv.fillRoundedRect(self.rect, theme.corner_radius, theme.surface);
        cv.strokeRoundedRect(self.rect, theme.corner_radius, 1, color_mod.withAlpha(theme.border, 140));
    }
};

pub const ListItem = struct {
    title: []const u8,
    subtitle: []const u8 = "",
    trailing: []const u8 = "",
};

/// Vertical list with selection and scrolling.
pub const List = struct {
    rect: Rect,
    row_height: i32,
    selected: usize = 0,
    scroll: usize = 0,
    hovered: ?usize = null,

    pub fn visibleRows(self: *const List) usize {
        if (self.row_height <= 0) return 0;
        return @intCast(@max(0, @divTrunc(self.rect.h, self.row_height)));
    }

    pub fn ensureVisible(self: *List, count: usize) void {
        const vis = self.visibleRows();
        if (vis == 0) return;
        if (self.selected < self.scroll) self.scroll = self.selected;
        if (self.selected >= self.scroll + vis) self.scroll = self.selected + 1 - vis;
        if (count <= vis) self.scroll = 0;
    }

    pub fn rowRect(self: *const List, index: usize) ?Rect {
        if (index < self.scroll) return null;
        const row = index - self.scroll;
        if (row >= self.visibleRows()) return null;
        return .{ .x = self.rect.x, .y = self.rect.y + @as(i32, @intCast(row)) * self.row_height, .w = self.rect.w, .h = self.row_height };
    }

    pub fn indexAt(self: *const List, x: i32, y: i32, count: usize) ?usize {
        if (!self.rect.contains(x, y) or self.row_height <= 0) return null;
        const row: usize = @intCast(@divTrunc(y - self.rect.y, self.row_height));
        const idx = self.scroll + row;
        if (idx >= count) return null;
        return idx;
    }

    pub fn draw(self: *const List, cv: *Canvas, font: *Font, theme: *const Theme, items: []const ListItem) void {
        const old_clip = cv.clip;
        cv.clip = old_clip.intersect(self.rect);
        defer cv.clip = old_clip;
        var i = self.scroll;
        while (i < items.len) : (i += 1) {
            const rr = self.rowRect(i) orelse break;
            const inner = Rect{ .x = rr.x + 2, .y = rr.y + 2, .w = rr.w - 4, .h = rr.h - 4 };
            if (i == self.selected) {
                cv.fillRoundedRect(inner, theme.corner_radius_small, theme.accent);
            } else if (self.hovered != null and self.hovered.? == i) {
                cv.fillRoundedRect(inner, theme.corner_radius_small, theme.hover);
            }
            const fg = if (i == self.selected) theme.accent_foreground else theme.foreground;
            const sub = if (i == self.selected) theme.accent_foreground else theme.muted;
            const it = items[i];
            var tmp: [512]u8 = undefined;
            const trail_w = if (it.trailing.len > 0) font.textWidth(it.trailing) + 12 else 0;
            if (it.subtitle.len == 0) {
                font.drawTextEllipsized(cv, rr.x + 12, rr, rr.w - 24 - trail_w, it.title, fg, &tmp);
            } else {
                const top = Rect{ .x = rr.x, .y = rr.y + 2, .w = rr.w, .h = @divTrunc(rr.h, 2) };
                const bot = Rect{ .x = rr.x, .y = rr.y + @divTrunc(rr.h, 2) - 2, .w = rr.w, .h = @divTrunc(rr.h, 2) };
                font.drawTextEllipsized(cv, rr.x + 12, top, rr.w - 24 - trail_w, it.title, fg, &tmp);
                font.drawTextEllipsized(cv, rr.x + 12, bot, rr.w - 24 - trail_w, it.subtitle, sub, &tmp);
            }
            if (it.trailing.len > 0) {
                _ = font.drawTextCenteredY(cv, rr.x + rr.w - 12 - font.textWidth(it.trailing), rr, it.trailing, sub);
            }
        }
    }
};

pub const CheckBox = struct {
    checked: bool,
    label: []const u8,

    pub fn draw(self: CheckBox, cv: *Canvas, font: *Font, theme: *const Theme, r: Rect) void {
        const s: i32 = 16;
        const box = Rect{ .x = r.x, .y = r.y + @divTrunc(r.h - s, 2), .w = s, .h = s };
        if (self.checked) {
            cv.fillRoundedRect(box, 4, theme.accent);
            cv.fillRect(.{ .x = box.x + 4, .y = box.y + 7, .w = 3, .h = 3 }, theme.accent_foreground);
            cv.fillRect(.{ .x = box.x + 7, .y = box.y + 5, .w = 5, .h = 3 }, theme.accent_foreground);
        } else {
            cv.strokeRoundedRect(box, 4, 1, theme.muted);
        }
        _ = font.drawTextCenteredY(cv, r.x + s + 8, r, self.label, theme.foreground);
    }
};

pub const Switch = struct {
    on: bool,

    pub fn draw(self: Switch, cv: *Canvas, theme: *const Theme, r: Rect) void {
        const w: i32 = 36;
        const h: i32 = 20;
        const track = Rect{ .x = r.x + r.w - w, .y = r.y + @divTrunc(r.h - h, 2), .w = w, .h = h };
        cv.fillRoundedRect(track, h / 2, if (self.on) theme.accent else theme.surface_alt);
        const kx = if (self.on) track.x + w - h + 2 else track.x + 2;
        cv.fillCircle(kx + (h - 4) / 2, track.y + h / 2, (h - 4) / 2, if (self.on) theme.accent_foreground else theme.muted);
    }
};

/// Horizontal value bar (0..100).
pub const Slider = struct {
    value: u8,

    pub fn draw(self: Slider, cv: *Canvas, theme: *const Theme, r: Rect) void {
        const h: i32 = 6;
        const track = Rect{ .x = r.x, .y = r.y + @divTrunc(r.h - h, 2), .w = r.w, .h = h };
        cv.fillRoundedRect(track, 3, theme.surface_alt);
        const v: i32 = @min(self.value, 100);
        const fw = @divTrunc(track.w * v, 100);
        if (fw > 0) cv.fillRoundedRect(.{ .x = track.x, .y = track.y, .w = @max(fw, h), .h = h }, 3, theme.accent);
        cv.fillCircle(track.x + fw, track.y + h / 2, 7, theme.foreground);
    }

    /// Maps an x coordinate inside the slider rect to 0..100.
    pub fn valueAt(r: Rect, x: i32) u8 {
        if (r.w <= 0) return 0;
        const rel = std.math.clamp(x - r.x, 0, r.w);
        return @intCast(@divTrunc(rel * 100, r.w));
    }
};
