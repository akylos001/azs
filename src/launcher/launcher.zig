//! Application launcher state and drawing.
const std = @import("std");
const canvas_mod = @import("../ui/canvas.zig");
const widgets = @import("../ui/widgets.zig");
const font_mod = @import("../ui/font.zig");
const theme_mod = @import("../theme/theme.zig");
const desktop = @import("desktop.zig");
const app_icons = @import("icons.zig");
const search = @import("search.zig");

pub const Rect = canvas_mod.Rect;

pub const row_height: i32 = 44;
pub const header_height: i32 = 64;
pub const footer_height: i32 = 26;

pub fn heightFor(rows: i32) i32 {
    return header_height + @max(rows, 1) * row_height + footer_height;
}

pub const Launcher = struct {
    input: widgets.TextInput = .{ .placeholder = "Search apps or type a command…  搜索应用" },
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

        const input_rect = Rect{ .x = P.x + 12, .y = P.y + 12, .w = W - 24, .h = header_height - 24 };
        self.input.draw(cv, font, theme, input_rect);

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
                std.fmt.bufPrint(&buf, "No apps found. Press Enter to run: {s}", .{q}) catch "No apps found"
            else
                "No applications found";
            font.drawTextCentered(cv, list_rect, msg, theme.muted);
        } else {
            self.drawRows(cv, font, theme, apps);
        }
        self.drawFooter(cv, font, theme);
    }

    fn drawRows(self: *Launcher, cv: *canvas_mod.Canvas, font: *font_mod.Font, theme: *const theme_mod.Theme, apps: []const desktop.App) void {
        const list = &self.list;
        var i = list.scroll;
        while (i < self.matches.len) : (i += 1) {
            const rr = list.rowRect(i) orelse break;
            const inner = Rect{ .x = rr.x + 2, .y = rr.y + 2, .w = rr.w - 4, .h = rr.h - 4 };
            const selected = i == list.selected;
            if (selected) {
                cv.fillRoundedRect(inner, theme.corner_radius_small, theme.accent);
            }
            if (self.hover != null and self.hover.? == i) {
                if (selected) {
                    cv.strokeRoundedRect(inner, theme.corner_radius_small, 2, theme.accent_foreground);
                } else {
                    cv.fillRoundedRect(inner, theme.corner_radius_small, theme.hover);
                }
            }
            const app = apps[self.matches[i].index];
            const isz: i32 = if (self.icon_cache) |cache| cv.toLogical(cache.size) else app_icons.icon_size;
            const ir = Rect{ .x = rr.x + 10, .y = rr.y + @divTrunc(rr.h - isz, 2), .w = isz, .h = isz };
            var img: ?*const app_icons.Image = null;
            if (self.icon_cache) |cache| img = cache.get(app.icon);
            if (img) |im| {
                app_icons.blit(cv, im, ir.x, ir.y);
            } else {
                app_icons.drawBadge(cv, font, ir, app.name);
            }
            const fg = if (selected) theme.accent_foreground else theme.foreground;
            const sub = if (selected) theme.accent_foreground else theme.muted;
            const subtxt = if (app.comment.len > 0) app.comment else if (app.generic_name.len > 0) app.generic_name else app.exec;
            const tx = ir.x + isz + 12;
            const max_w = rr.x + rr.w - 12 - tx;
            var tmp: [512]u8 = undefined;
            if (subtxt.len == 0) {
                font.drawTextEllipsized(cv, tx, rr, max_w, app.name, fg, &tmp);
            } else {
                const top = Rect{ .x = rr.x, .y = rr.y + 2, .w = rr.w, .h = @divTrunc(rr.h, 2) };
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
        var fbuf: [96]u8 = undefined;
        const footer = std.fmt.bufPrint(&fbuf, "{d} apps    Up/Down select    Enter launch    Esc close", .{self.matches.len}) catch "";
        const fr = Rect{ .x = P.x + 14, .y = P.y + H - footer_height, .w = W - 28, .h = footer_height - 4 };
        _ = font.drawTextCenteredY(cv, fr.x, fr, footer, theme.muted);
    }
};
