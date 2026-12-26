//! Application launcher state and drawing.
const std = @import("std");
const canvas_mod = @import("../ui/canvas.zig");
const widgets = @import("../ui/widgets.zig");
const font_mod = @import("../ui/font.zig");
const theme_mod = @import("../theme/theme.zig");
const desktop = @import("desktop.zig");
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

    pub fn deinit(self: *Launcher, alloc: std.mem.Allocator) void {
        if (self.matches.len > 0) alloc.free(self.matches);
        self.matches = &.{};
    }

    pub fn refilter(self: *Launcher, alloc: std.mem.Allocator, apps: []const desktop.App) void {
        if (self.matches.len > 0) alloc.free(self.matches);
        self.matches = search.search(alloc, apps, self.input.text()) catch &.{};
        if (self.list.selected >= self.matches.len) self.list.selected = if (self.matches.len == 0) 0 else self.matches.len - 1;
    }

    pub fn move(self: *Launcher, delta: i32) void {
        if (self.matches.len == 0) return;
        const n: i32 = @intCast(self.matches.len);
        const s: i32 = @intCast(self.list.selected);
        self.list.selected = @intCast(@mod(s + delta + n, n));
        self.list.ensureVisible(self.matches.len);
    }

    pub fn draw(self: *Launcher, alloc: std.mem.Allocator, cv: *canvas_mod.Canvas, font: *font_mod.Font, theme: *const theme_mod.Theme, apps: []const desktop.App) void {
        const W = cv.width;
        const H = cv.height;
        cv.clear(0x00000000);
        (widgets.Popup{ .rect = .{ .x = 0, .y = 0, .w = W, .h = H } }).draw(cv, theme);

        const input_rect = Rect{ .x = 12, .y = 12, .w = W - 24, .h = header_height - 24 };
        self.input.draw(cv, font, theme, input_rect);

        const list_rect = Rect{ .x = 8, .y = header_height, .w = W - 16, .h = H - header_height - footer_height };
        self.list.rect = list_rect;
        self.list.hovered = self.hover;
        self.list.ensureVisible(self.matches.len);

        if (self.matches.len == 0) {
            const q = self.input.text();
            var buf: [320]u8 = undefined;
            const msg = if (q.len > 0)
                std.fmt.bufPrint(&buf, "No apps found. Press Enter to run: {s}", .{q}) catch "No apps found"
            else
                "No applications found";
            font.drawTextCentered(cv, list_rect, msg, theme.muted);
        } else {
            var items: std.ArrayList(widgets.ListItem) = .empty;
            defer items.deinit(alloc);
            for (self.matches) |m| {
                const app = apps[m.index];
                const sub = if (app.comment.len > 0) app.comment else if (app.generic_name.len > 0) app.generic_name else app.exec;
                items.append(alloc, .{ .title = app.name, .subtitle = sub }) catch break;
            }
            self.list.draw(cv, font, theme, items.items);
        }

        var fbuf: [96]u8 = undefined;
        const footer = std.fmt.bufPrint(&fbuf, "{d} apps   ↑↓ select   Enter launch   Esc close", .{self.matches.len}) catch "";
        const fr = Rect{ .x = 14, .y = H - footer_height, .w = W - 28, .h = footer_height - 4 };
        _ = font.drawTextCenteredY(cv, fr.x, fr, footer, theme.muted);
    }
};
