//! Notification toasts and the notification center UI.
const std = @import("std");
const canvas_mod = @import("../ui/canvas.zig");
const widgets = @import("../ui/widgets.zig");
const font_mod = @import("../ui/font.zig");
const theme_mod = @import("../theme/theme.zig");
const store_mod = @import("store.zig");

pub const Rect = canvas_mod.Rect;
pub const Canvas = canvas_mod.Canvas;

pub const toast_width: i32 = 360;
pub const toast_height: i32 = 84;
pub const max_toasts: usize = 4;
pub const center_width: i32 = 380;
pub const center_height: i32 = 520;

pub const ToastHits = struct {
    ids: [max_toasts]u32 = @splat(0),
    rects: [max_toasts]Rect = @splat(.{ .x = 0, .y = 0, .w = 0, .h = 0 }),
    closes: [max_toasts]Rect = @splat(.{ .x = 0, .y = 0, .w = 0, .h = 0 }),
    count: usize = 0,

    pub fn closeAt(self: *const ToastHits, x: i32, y: i32) ?u32 {
        for (0..self.count) |i| if (self.closes[i].contains(x, y)) return self.ids[i];
        return null;
    }

    pub fn toastAt(self: *const ToastHits, x: i32, y: i32) ?u32 {
        for (0..self.count) |i| if (self.rects[i].contains(x, y)) return self.ids[i];
        return null;
    }
};

fn urgencyColor(theme: *const theme_mod.Theme, u: store_mod.Urgency) canvas_mod.Color {
    return switch (u) {
        .low => theme.muted,
        .normal => theme.accent,
        .critical => theme.danger,
    };
}

fn drawClose(cv: *Canvas, r: Rect, col: canvas_mod.Color) void {
    const cx = r.x + @divTrunc(r.w, 2);
    const cy = r.y + @divTrunc(r.h, 2);
    var d: i32 = -4;
    while (d <= 4) : (d += 1) {
        cv.fillRect(.{ .x = cx + d, .y = cy + d, .w = 2, .h = 2 }, col);
        cv.fillRect(.{ .x = cx + d, .y = cy - d, .w = 2, .h = 2 }, col);
    }
}

fn drawCard(cv: *Canvas, font: *font_mod.Font, theme: *const theme_mod.Theme, r: Rect, n: *const store_mod.Notification, dimmed: bool) Rect {
    _ = dimmed;
    cv.fillRoundedRect(r, theme.corner_radius, theme.surface);
    cv.strokeRoundedRect(r, theme.corner_radius, 1, if (n.urgency == .critical) theme.danger else theme.border);
    cv.fillRoundedRect(.{ .x = r.x + 8, .y = r.y + 12, .w = 4, .h = r.h - 24 }, 2, urgencyColor(theme, n.urgency));
    var tmp: [512]u8 = undefined;
    const text_x = r.x + 22;
    const text_w = r.w - 22 - 34;
    const title_row = Rect{ .x = text_x, .y = r.y + 8, .w = text_w, .h = 24 };
    font.drawTextEllipsized(cv, text_x, title_row, text_w, n.summary, theme.foreground, &tmp);
    if (n.body.len > 0) {
        // strip simple markup tags for display
        var clean: [512]u8 = undefined;
        const body = stripMarkup(n.body, &clean);
        const body_row = Rect{ .x = text_x, .y = r.y + 32, .w = text_w, .h = 22 };
        font.drawTextEllipsized(cv, text_x, body_row, text_w, body, theme.muted, &tmp);
    }
    if (n.app_name.len > 0 and r.h > 70) {
        const app_row = Rect{ .x = text_x, .y = r.y + r.h - 26, .w = text_w, .h = 20 };
        font.drawTextEllipsized(cv, text_x, app_row, text_w, n.app_name, theme.muted, &tmp);
    }
    return .{ .x = r.x + r.w - 30, .y = r.y + 6, .w = 24, .h = 24 };
}

pub fn stripMarkup(s: []const u8, buf: []u8) []const u8 {
    var n: usize = 0;
    var in_tag = false;
    var i: usize = 0;
    while (i < s.len and n < buf.len) : (i += 1) {
        const ch = s[i];
        if (ch == '<') {
            in_tag = true;
            continue;
        }
        if (in_tag) {
            if (ch == '>') in_tag = false;
            continue;
        }
        if (ch == '\n') {
            buf[n] = ' ';
            n += 1;
            continue;
        }
        if (ch == '&') {
            const rest = s[i..];
            const ents = [_]struct { e: []const u8, r: u8 }{ .{ .e = "&amp;", .r = '&' }, .{ .e = "&lt;", .r = '<' }, .{ .e = "&gt;", .r = '>' }, .{ .e = "&quot;", .r = '"' }, .{ .e = "&apos;", .r = '\'' } };
            var matched = false;
            for (ents) |en| {
                if (std.mem.startsWith(u8, rest, en.e)) {
                    buf[n] = en.r;
                    n += 1;
                    i += en.e.len - 1;
                    matched = true;
                    break;
                }
            }
            if (matched) continue;
        }
        buf[n] = ch;
        n += 1;
    }
    return buf[0..n];
}

pub fn drawToasts(cv: *Canvas, font: *font_mod.Font, theme: *const theme_mod.Theme, store: *const store_mod.Store) ToastHits {
    var hits = ToastHits{};
    cv.clear(0x00000000);
    var y: i32 = 0;
    // Show active notifications, highest priority first, newest first within priority.
    var shown: usize = 0;
    var level: i32 = 2;
    while (level >= 0 and shown < max_toasts) : (level -= 1) {
        for (store.items.items) |*n| {
            if (shown >= max_toasts) break;
            if (!n.active or @backingInt(n.urgency) != level) continue;
            const r = Rect{ .x = 0, .y = y, .w = cv.width, .h = toast_height };
            const close = drawCard(cv, font, theme, r, n, false);
            drawClose(cv, close, theme.muted);
            hits.ids[shown] = n.id;
            hits.rects[shown] = r;
            hits.closes[shown] = close;
            shown += 1;
            y += toast_height + 8;
        }
    }
    hits.count = shown;
    return hits;
}

pub const Target = union(enum) {
    none,
    clear_all,
    dnd,
    close: u32,
    item: u32,
};

const RowHit = struct { id: u32, rect: Rect, close: Rect };

pub const Hits = struct {
    clear_all: Rect = .{ .x = 0, .y = 0, .w = 0, .h = 0 },
    dnd: Rect = .{ .x = 0, .y = 0, .w = 0, .h = 0 },
    rows: [16]RowHit = @splat(.{ .id = 0, .rect = .{ .x = 0, .y = 0, .w = 0, .h = 0 }, .close = .{ .x = 0, .y = 0, .w = 0, .h = 0 } }),
    count: usize = 0,

    pub fn hit(self: *const Hits, x: i32, y: i32) Target {
        if (self.clear_all.contains(x, y)) return .clear_all;
        if (self.dnd.contains(x, y)) return .dnd;
        for (self.rows[0..self.count]) |r| {
            if (r.close.contains(x, y)) return .{ .close = r.id };
            if (r.rect.contains(x, y)) return .{ .item = r.id };
        }
        return .none;
    }
};

/// Groups notifications by app: items are stored newest first; within the
/// center we simply list them newest first and show the app name per card.
pub fn drawCenter(cv: *Canvas, font: *font_mod.Font, theme: *const theme_mod.Theme, store: *const store_mod.Store, scroll: usize, hover: Target, cjk: bool) Hits {
    var hits = Hits{};
    cv.clear(0x00000000);
    const W = cv.width;
    const H = cv.height;
    (widgets.Popup{ .rect = .{ .x = 0, .y = 0, .w = W, .h = H } }).draw(cv, theme);

    const title: []const u8 = if (cjk) "通知中心" else "Notifications";
    _ = font.drawTextCenteredY(cv, 16, .{ .x = 0, .y = 10, .w = W, .h = 32 }, title, theme.foreground);

    var clear_btn = widgets.Button{ .label = if (cjk) "全部清除" else "Clear all", .style = .normal };
    const cw = font.textWidth(clear_btn.label) + 20;
    clear_btn.rect = .{ .x = W - cw - 12, .y = 12, .w = cw, .h = 28 };
    clear_btn.hovered = hover == .clear_all;
    clear_btn.draw(cv, font, theme);
    hits.clear_all = clear_btn.rect;

    var dnd_btn = widgets.Button{ .label = if (store.dnd) "DND: on" else "DND: off", .style = if (store.dnd) .accent else .normal };
    const dw = font.textWidth(dnd_btn.label) + 20;
    dnd_btn.rect = .{ .x = clear_btn.rect.x - dw - 8, .y = 12, .w = dw, .h = 28 };
    dnd_btn.hovered = hover == .dnd;
    dnd_btn.draw(cv, font, theme);
    hits.dnd = dnd_btn.rect;

    const items = store.items.items;
    if (items.len == 0) {
        font.drawTextCentered(cv, .{ .x = 0, .y = 52, .w = W, .h = H - 52 }, if (cjk) "暂无通知" else "No notifications", theme.muted);
        return hits;
    }
    var y: i32 = 52;
    const card_h: i32 = 84;
    var idx = scroll;
    while (idx < items.len and hits.count < hits.rows.len) : (idx += 1) {
        if (y + card_h > H - 8) break;
        const n = &items[idx];
        const r = Rect{ .x = 12, .y = y, .w = W - 24, .h = card_h };
        const bg = if (n.active) theme.surface_alt else theme.background;
        cv.fillRoundedRect(r, theme.corner_radius_small, bg);
        if (std.meta.eql(hover, Target{ .item = n.id })) cv.fillRoundedRect(r, theme.corner_radius_small, theme.hover);
        cv.fillRoundedRect(.{ .x = r.x + 8, .y = r.y + 12, .w = 4, .h = r.h - 24 }, 2, urgencyColor(theme, n.urgency));
        var tmp: [512]u8 = undefined;
        const text_x = r.x + 22;
        const text_w = r.w - 22 - 34;
        font.drawTextEllipsized(cv, text_x, .{ .x = text_x, .y = r.y + 6, .w = text_w, .h = 24 }, text_w, n.summary, if (n.read) theme.muted else theme.foreground, &tmp);
        var clean: [512]u8 = undefined;
        font.drawTextEllipsized(cv, text_x, .{ .x = text_x, .y = r.y + 30, .w = text_w, .h = 22 }, text_w, stripMarkup(n.body, &clean), theme.muted, &tmp);
        var abuf: [160]u8 = undefined;
        const meta = std.fmt.bufPrint(&abuf, "{s}{s}{s}", .{ n.app_name, if (n.app_name.len > 0) " · " else "", n.urgency.label() }) catch n.app_name;
        font.drawTextEllipsized(cv, text_x, .{ .x = text_x, .y = r.y + 54, .w = text_w, .h = 22 }, text_w, meta, theme.muted, &tmp);
        const close = Rect{ .x = r.x + r.w - 30, .y = r.y + 6, .w = 24, .h = 24 };
        drawClose(cv, close, if (std.meta.eql(hover, Target{ .close = n.id })) theme.danger else theme.muted);
        hits.rows[hits.count] = .{ .id = n.id, .rect = r, .close = close };
        hits.count += 1;
        y += card_h + 8;
    }
    return hits;
}
