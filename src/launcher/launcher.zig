//! Application launcher state and drawing.
const std = @import("std");
const canvas_mod = @import("../ui/canvas.zig");
const widgets = @import("../ui/widgets.zig");
const font_mod = @import("../ui/font.zig");
const theme_mod = @import("../theme/theme.zig");
const desktop = @import("desktop.zig");
const app_icons = @import("icons.zig");
const search = @import("search.zig");
const icons = @import("../ui/icons.zig");
const color = @import("../ui/color.zig");

pub const Rect = canvas_mod.Rect;

pub const row_height: i32 = 48;
pub const header_height: i32 = 68;
pub const footer_height: i32 = 30;
pub const placeholder_zh = "搜索应用或输入命令…";
pub const empty_zh = "无匹配应用";

/// Footer hint, always Simplified Chinese.
pub fn footerText(buf: []u8, n: usize) []const u8 {
    return std.fmt.bufPrint(buf, "共 {d} 个应用    ↑↓ 选择    回车启动    Esc 关闭", .{n}) catch "";
}

pub fn heightFor(rows: i32) i32 {
    return header_height + @max(rows, 1) * row_height + footer_height;
}

pub const Launcher = struct {
    input: widgets.TextInput = .{ .placeholder = placeholder_zh },
    matches: []search.Match = &.{},
    list: widgets.List = .{ .rect = .{ .x = 0, .y = 0, .w = 0, .h = 0 }, .row_height = row_height },
    hover: ?usize = null,
    icon_cache: ?*app_icons.Cache = null,
    /// Panel rectangle inside the (possibly fullscreen) launcher surface.
    panel: Rect = .{ .x = 0, .y = 0, .w = 0, .h = 0 },
    scroll_accum: f64 = 0,
    /// Last pointer position over the launcher, in logical surface coordinates.
    pointer: ?[2]i32 = null,

    pub fn deinit(self: *Launcher, alloc: std.mem.Allocator) void {
        if (self.matches.len > 0) alloc.free(self.matches);
        self.matches = &.{};
    }

    pub fn refilter(self: *Launcher, alloc: std.mem.Allocator, apps: []const desktop.App) void {
        if (self.matches.len > 0) alloc.free(self.matches);
        self.matches = search.search(alloc, apps, self.input.text()) catch &.{};
        if (self.list.selected >= self.matches.len) self.list.selected = if (self.matches.len == 0) 0 else self.matches.len - 1;
        self.list.scroll = 0;
        self.list.ensureVisible(self.matches.len);
    }

    pub fn move(self: *Launcher, delta: i32) void {
        if (self.matches.len == 0) return;
        const n: i32 = @intCast(self.matches.len);
        const s: i32 = @intCast(self.list.selected);
        self.list.selected = @intCast(@mod(s + delta + n, n));
        // Wrapping from the last item back to the first (or the reverse) jumps the view.
        if (self.list.selected == 0) self.list.scroll = 0;
        self.list.ensureVisible(self.matches.len);
    }

    /// Draws the launcher panel filling the whole canvas (used by previews).
    pub fn draw(self: *Launcher, alloc: std.mem.Allocator, cv: *canvas_mod.Canvas, font: *font_mod.Font, theme: *const theme_mod.Theme, apps: []const desktop.App) void {
        const bb = cv.bounds();
        self.panel = .{ .x = 0, .y = 0, .w = bb.w, .h = bb.h };
        self.drawPanel(alloc, cv, font, theme, apps);
    }

    /// Draws the launcher centered on a fullscreen transparent backdrop, so a
    /// click outside the panel can close it.
    pub fn drawOverlay(self: *Launcher, alloc: std.mem.Allocator, cv: *canvas_mod.Canvas, font: *font_mod.Font, theme: *const theme_mod.Theme, apps: []const desktop.App, panel_w: i32) void {
        cv.clear(0x00000000);
        const rows: i32 = @intCast(@min(@max(self.matches.len, 1), 8));
        const bb = cv.bounds();
        const pw = @min(panel_w, bb.w - 16);
        const ph = @min(heightFor(rows), bb.h - 16);
        self.panel = .{ .x = @divTrunc(bb.w - pw, 2), .y = @divTrunc(bb.h - ph, 2), .w = pw, .h = ph };
        self.drawPanel(alloc, cv, font, theme, apps);
    }

    pub fn panelContains(self: *const Launcher, x: i32, y: i32) bool {
        return self.panel.contains(x, y);
    }

    /// Index of the app row under surface coordinate (x, y), if any.
    pub fn indexAt(self: *const Launcher, x: i32, y: i32) ?usize {
        return self.list.indexAt(x, y, self.matches.len);
    }

    /// Keeps `scroll` inside `0 .. count - visibleRows` after the list shrinks.
    pub fn clampScroll(self: *Launcher) void {
        const vis = self.list.visibleRows();
        const count = self.matches.len;
        const max_scroll: usize = if (vis > 0 and count > vis) count - vis else 0;
        if (vis == 0) return;
        if (self.list.scroll > max_scroll) self.list.scroll = max_scroll;
    }

    pub fn scrollBy(self: *Launcher, rows: i32) void {
        const vis = self.list.visibleRows();
        const count = self.matches.len;
        const max_scroll: i32 = if (vis > 0 and count > vis) @intCast(count - vis) else 0;
        const cur: i32 = @intCast(self.list.scroll);
        self.list.scroll = @intCast(std.math.clamp(cur + rows, 0, max_scroll));
        self.refreshHover();
    }

    /// After the list moves under a stationary pointer, the hovered row is the
    /// item now under the cursor.
    pub fn refreshHover(self: *Launcher) void {
        const p = self.pointer orelse return;
        self.hover = self.indexAt(p[0], p[1]);
    }

    /// Accumulates wheel deltas (surface units; a notch is about 10–15) into
    /// row steps. One notch moves two rows. Small high-resolution deltas are
    /// kept until they add up to a notch.
    pub fn wheel(self: *Launcher, dy: f64) void {
        if (dy == 0) return;
        // A direction change should not have to unwind the previous remainder.
        if ((dy > 0 and self.scroll_accum < 0) or (dy < 0 and self.scroll_accum > 0)) self.scroll_accum = 0;
        self.scroll_accum += dy;
        const notches: i32 = @intFromFloat(@divTrunc(self.scroll_accum, 10.0));
        if (notches != 0) {
            self.scroll_accum -= @as(f64, @floatFromInt(notches)) * 10.0;
            self.scrollBy(notches * 2);
        }
    }

    fn drawPanel(self: *Launcher, alloc: std.mem.Allocator, cv: *canvas_mod.Canvas, font: *font_mod.Font, theme: *const theme_mod.Theme, apps: []const desktop.App) void {
        const P = self.panel;
        const W = P.w;
        const H = P.h;
        _ = alloc;
        const old_clip = cv.clip;
        cv.clip = old_clip.intersect(P);
        defer cv.clip = old_clip;
        (widgets.Popup{ .rect = P }).draw(cv, theme);

        const input_rect = Rect{ .x = P.x + 14, .y = P.y + 14, .w = W - 28, .h = header_height - 26 };
        self.drawSearch(cv, font, theme, input_rect);

        const list_rect = Rect{ .x = P.x + 8, .y = P.y + header_height, .w = W - 16, .h = H - header_height - footer_height };
        self.list.rect = list_rect;
        // Wheel scrolling moves the view without moving the selection, so do not
        // pull `scroll` back to `selected` here. Only clamp if the list shrank.
        self.clampScroll();
        self.list.hovered = self.hover;

        if (self.matches.len == 0) {
            const q = self.input.text();
            var buf: [320]u8 = undefined;
            const msg = if (q.len > 0)
                std.fmt.bufPrint(&buf, "无匹配应用，按回车运行：{s}", .{q}) catch empty_zh
            else
                empty_zh;
            font.drawTextCentered(cv, list_rect, msg, theme.muted);
        } else {
            self.drawRows(cv, font, theme, apps);
        }
        self.drawFooter(cv, font, theme);
    }

    /// Pill-shaped search field: magnifier icon, text / Chinese placeholder and an Esc badge.
    fn drawSearch(self: *Launcher, cv: *canvas_mod.Canvas, font: *font_mod.Font, theme: *const theme_mod.Theme, r: Rect) void {
        const radius = @divTrunc(r.h, 2);
        cv.fillRoundedRect(r, radius, theme.surface_alt);
        if (self.input.focused) {
            cv.strokeRoundedRect(.{ .x = r.x - 2, .y = r.y - 2, .w = r.w + 4, .h = r.h + 4 }, radius + 2, 2, color.withAlpha(theme.accent, 70));
            cv.strokeRoundedRect(r, radius, 2, theme.accent);
        }
        const isz: i32 = 18;
        icons.draw(cv, .search, .{ .x = r.x + 14, .y = r.y + @divTrunc(r.h - isz, 2), .w = isz, .h = isz }, if (self.input.focused) theme.accent else theme.muted);

        // Esc shortcut badge (pill) on the right.
        const badge_txt = "Esc";
        const bw = font.textWidth(badge_txt) + 18;
        const bh: i32 = @min(24, r.h - 10);
        const badge = Rect{ .x = r.x + r.w - bw - 10, .y = r.y + @divTrunc(r.h - bh, 2), .w = bw, .h = bh };
        cv.fillRoundedRect(badge, @divTrunc(bh, 2), theme.surface);
        cv.strokeRoundedRect(badge, @divTrunc(bh, 2), 1, theme.border);
        font.drawTextCentered(cv, badge, badge_txt, theme.muted);

        const tx = r.x + 14 + isz + 10;
        const max_w = badge.x - 10 - tx;
        const t = self.input.text();
        if (t.len == 0) {
            _ = font.drawTextCenteredY(cv, tx, r, self.input.placeholder, theme.muted);
            if (self.input.focused) cv.fillRoundedRect(.{ .x = tx, .y = r.y + 9, .w = 2, .h = r.h - 18 }, 1, theme.accent);
        } else {
            var tmp: [300]u8 = undefined;
            font.drawTextEllipsized(cv, tx, r, max_w, t, theme.foreground, &tmp);
            if (self.input.focused) {
                const w = @min(font.textWidth(t), max_w);
                cv.fillRoundedRect(.{ .x = tx + w + 2, .y = r.y + 9, .w = 2, .h = r.h - 18 }, 1, theme.accent);
            }
        }
    }

    fn drawRows(self: *Launcher, cv: *canvas_mod.Canvas, font: *font_mod.Font, theme: *const theme_mod.Theme, apps: []const desktop.App) void {
        const list = &self.list;
        var i = list.scroll;
        while (i < self.matches.len) : (i += 1) {
            const rr = list.rowRect(i) orelse break;
            // Padded highlight that stays inside the container instead of bleeding edge to edge.
            const inner = Rect{ .x = rr.x + 2, .y = rr.y + 3, .w = rr.w - 4, .h = rr.h - 6 };
            const selected = i == list.selected;
            const hovered = self.hover != null and self.hover.? == i;
            if (selected) {
                cv.fillRoundedRect(inner, 10, color.withAlpha(theme.accent, if (theme.mode == .light) 36 else 64));
                cv.fillRoundedRect(.{ .x = inner.x + 4, .y = inner.y + 10, .w = 3, .h = inner.h - 20 }, 2, theme.accent);
            } else if (hovered) {
                cv.fillRoundedRect(inner, 10, theme.hover);
            }
            if (selected and hovered) cv.strokeRoundedRect(inner, 10, 1, color.withAlpha(theme.accent, 120));
            const app = apps[self.matches[i].index];
            const isz: i32 = if (self.icon_cache) |cache| cv.toLogical(cache.size) else app_icons.icon_size;
            const ir = Rect{ .x = rr.x + 16, .y = rr.y + @divTrunc(rr.h - isz, 2), .w = isz, .h = isz };
            var img: ?*const app_icons.Image = null;
            if (self.icon_cache) |cache| img = cache.get(app.icon);
            if (img) |im| {
                app_icons.blit(cv, im, ir.x, ir.y);
            } else {
                app_icons.drawBadge(cv, font, ir, app.name);
            }
            const fg = if (selected) theme.accent else theme.foreground;
            const sub = theme.muted;
            const subtxt = if (app.comment.len > 0) app.comment else if (app.generic_name.len > 0) app.generic_name else app.exec;
            const tx = ir.x + isz + 12;
            const max_w = rr.x + rr.w - 14 - tx;
            var tmp: [512]u8 = undefined;
            if (subtxt.len == 0) {
                font.drawTextEllipsized(cv, tx, rr, max_w, app.name, fg, &tmp);
            } else {
                const top = Rect{ .x = rr.x, .y = rr.y + 3, .w = rr.w, .h = @divTrunc(rr.h, 2) };
                const bot = Rect{ .x = rr.x, .y = rr.y + @divTrunc(rr.h, 2) - 2, .w = rr.w, .h = @divTrunc(rr.h, 2) };
                font.drawTextEllipsized(cv, tx, top, max_w, app.name, fg, &tmp);
                font.drawTextEllipsized(cv, tx, bot, max_w, subtxt, sub, &tmp);
            }
        }
    }

    fn drawFooter(self: *Launcher, cv: *canvas_mod.Canvas, font: *font_mod.Font, theme: *const theme_mod.Theme) void {
        const P = self.panel;
        const W = P.w;
        const H = P.h;
        cv.fillRect(.{ .x = P.x + 14, .y = P.y + H - footer_height, .w = W - 28, .h = 1 }, color.withAlpha(theme.border, 120));
        var fbuf: [128]u8 = undefined;
        const footer = footerText(&fbuf, self.matches.len);
        const fr = Rect{ .x = P.x + 16, .y = P.y + H - footer_height, .w = W - 32, .h = footer_height - 2 };
        _ = font.drawTextCenteredY(cv, fr.x, fr, footer, theme.muted);
    }
};

test "launcher strings are Simplified Chinese" {
    var buf: [128]u8 = undefined;
    const f = footerText(&buf, 48);
    try std.testing.expectEqualStrings("共 48 个应用    ↑↓ 选择    回车启动    Esc 关闭", f);
    try std.testing.expectEqualStrings("搜索应用或输入命令…", placeholder_zh);
    try std.testing.expectEqualStrings("无匹配应用", empty_zh);
    const l = Launcher{};
    try std.testing.expectEqualStrings(placeholder_zh, l.input.placeholder);
}
