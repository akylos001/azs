//! Notification toasts and the notification center UI.
const std = @import("std");
const canvas_mod = @import("../ui/canvas.zig");
const widgets = @import("../ui/widgets.zig");
const font_mod = @import("../ui/font.zig");
const theme_mod = @import("../theme/theme.zig");
const store_mod = @import("store.zig");
const color = @import("../ui/color.zig");

pub const Rect = canvas_mod.Rect;
pub const Canvas = canvas_mod.Canvas;

pub const toast_width: i32 = 360;
/// Transparent padding around the stack so the soft shadow is visible.
pub const toast_pad: i32 = 14;
/// How far each older toast peeks out below the newer one in front of it.
pub const stack_peek: i32 = 12;
pub const slide_ms: i64 = 280;
pub const stack_radius: i32 = 16;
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

fn badgeColor(theme: *const theme_mod.Theme, u: store_mod.Urgency) canvas_mod.Color {
    return switch (u) {
        .low => theme.muted,
        .normal => theme.accent,
        .critical => theme.danger,
    };
}

fn drawBadgeIcon(cv: *Canvas, r: Rect, col: canvas_mod.Color, u: store_mod.Urgency) void {
    cv.fillRoundedRect(r, @max(6, @divTrunc(r.w, 4)), col);
    const cx = r.x + @divTrunc(r.w, 2);
    const cy = r.y + @divTrunc(r.h, 2);
    const fg: canvas_mod.Color = 0xffffffff;
    if (u == .critical) {
        cv.fillRoundedRect(.{ .x = cx - 1, .y = cy - 8, .w = 3, .h = 10 }, 1, fg);
        cv.fillCircle(cx, cy + 6, 2, fg);
    } else {
        // bell glyph
        cv.fillRoundedRect(.{ .x = cx - 6, .y = cy - 7, .w = 12, .h = 10 }, 5, fg);
        cv.fillRoundedRect(.{ .x = cx - 8, .y = cy + 3, .w = 16, .h = 2 }, 1, fg);
        cv.fillCircle(cx, cy + 7, 2, fg);
    }
}

/// Draws one toast card. opacity (0..255) fades cards stacked behind.
fn drawCard(cv: *Canvas, font: *font_mod.Font, theme: *const theme_mod.Theme, r: Rect, n: *const store_mod.Notification, opacity: u8) Rect {
    const fade = struct {
        fn f(c: canvas_mod.Color, o: u8) canvas_mod.Color {
            return if (o == 255) c else color.withAlpha(c, o);
        }
    }.f;
    // Soft diffuse layered shadow.
    cv.shadow(r, stack_radius, 12, fade(color.withAlpha(theme.shadow, 120), opacity));
    cv.shadow(.{ .x = r.x, .y = r.y + 2, .w = r.w, .h = r.h }, stack_radius, 4, fade(theme.shadow, opacity));
    var bg = theme.surface;
    bg = (bg & 0x00ff_ffff) | 0xff00_0000;
    cv.fillRoundedRect(r, stack_radius, fade(bg, opacity));
    cv.strokeRoundedRect(r, stack_radius, 1, fade(if (n.urgency == .critical) color.withAlpha(theme.danger, 160) else color.withAlpha(theme.border, 150), opacity));
    const bs: i32 = 36;
    const badge = Rect{ .x = r.x + 14, .y = r.y + @divTrunc(r.h - bs, 2), .w = bs, .h = bs };
    drawBadgeIcon(cv, badge, fade(badgeColor(theme, n.urgency), opacity), n.urgency);
    var tmp: [512]u8 = undefined;
    const text_x = badge.x + bs + 12;
    const text_w = r.x + r.w - 36 - text_x;
    const has_body = n.body.len > 0;
    const title_row = Rect{ .x = text_x, .y = r.y + (if (has_body) @as(i32, 8) else @as(i32, 18)), .w = text_w, .h = 24 };
    font.drawTextEllipsized(cv, text_x, title_row, text_w, n.summary, fade(theme.foreground, opacity), &tmp);
    if (has_body) {
        var clean: [512]u8 = undefined;
        const body = stripMarkup(n.body, &clean);
        const body_row = Rect{ .x = text_x, .y = r.y + 32, .w = text_w, .h = 22 };
        font.drawTextEllipsized(cv, text_x, body_row, text_w, body, fade(theme.muted, opacity), &tmp);
    }
    if (n.app_name.len > 0 and r.h > 70) {
        const app_row = Rect{ .x = text_x, .y = r.y + r.h - 26, .w = text_w, .h = 20 };
        font.drawTextEllipsized(cv, text_x, app_row, text_w, n.app_name, fade(theme.muted, opacity), &tmp);
    }
    return .{ .x = r.x + r.w - 30, .y = r.y + 6, .w = 24, .h = 24 };
}

/// Surface size (logical) needed for n stacked toasts.
pub fn stackSize(n: usize) struct { w: i32, h: i32 } {
    const count: i32 = @intCast(@min(n, max_toasts));
    return .{ .w = toast_width + 2 * toast_pad, .h = if (count == 0) 0 else 2 * toast_pad + toast_height + (count - 1) * stack_peek };
}

pub const StackLayer = struct { rect: Rect, opacity: u8, scale_pct: i32 };

/// Geometry of the toast at stack depth (0 = newest, in front).
/// Older toasts sit slightly lower and are scaled to 95%, 90%, ... width.
pub fn stackLayer(surface_w: i32, depth: usize, slide_dx: i32) StackLayer {
    const front_w = surface_w - 2 * toast_pad;
    const pct: i32 = @max(80, 100 - 5 * @as(i32, @intCast(depth)));
    const w = @divTrunc(front_w * pct, 100);
    const x = toast_pad + @divTrunc(front_w - w, 2) + slide_dx;
    const y = toast_pad + @as(i32, @intCast(depth)) * stack_peek;
    const opacity: u8 = switch (depth) {
        0 => 255,
        1 => 215,
        2 => 175,
        else => 140,
    };
    return .{ .rect = .{ .x = x, .y = y, .w = w, .h = toast_height }, .opacity = opacity, .scale_pct = pct };
}

/// Ease-out slide offset for a toast created at created_ms.
pub fn slideOffset(created_ms: i64, now_ms: i64) i32 {
    const dt = now_ms - created_ms;
    if (dt >= slide_ms or dt < 0) return 0;
    const x: f32 = @as(f32, @floatFromInt(dt)) / @as(f32, @floatFromInt(slide_ms));
    const u = 1 - x;
    const eased = 1 - u * u * u;
    return @intFromFloat(@round((1 - eased) * 36.0));
}

pub fn slideAnimating(store: *const store_mod.Store, now_ms: i64) bool {
    for (store.items.items) |n| {
        if (n.active and now_ms - n.created_ms < slide_ms and now_ms >= n.created_ms) return true;
    }
    return false;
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

/// Collects active notifications in display order: highest urgency first,
/// newest first within the same urgency.
pub fn collectActive(store: *const store_mod.Store, out: *[max_toasts]*const store_mod.Notification) usize {
    var shown: usize = 0;
    var level: i32 = 2;
    while (level >= 0 and shown < max_toasts) : (level -= 1) {
        for (store.items.items) |*n| {
            if (shown >= max_toasts) break;
            if (!n.active or @backingInt(n.urgency) != level) continue;
            out[shown] = n;
            shown += 1;
        }
    }
    return shown;
}

/// Sonner-style stacked toasts: the newest card is in front, older cards are
/// drawn behind it, shifted down and slightly narrower.
pub fn drawToasts(cv: *Canvas, font: *font_mod.Font, theme: *const theme_mod.Theme, store: *const store_mod.Store, now_ms: i64) ToastHits {
    var hits = ToastHits{};
    cv.clear(0x00000000);
    var list: [max_toasts]*const store_mod.Notification = undefined;
    const shown = collectActive(store, &list);
    const b = cv.bounds();
    var depth = shown;
    while (depth > 0) {
        depth -= 1;
        const n = list[depth];
        const slide = if (depth == 0) slideOffset(n.created_ms, now_ms) else 0;
        const layer = stackLayer(b.w, depth, slide);
        const close = drawCard(cv, font, theme, layer.rect, n, layer.opacity);
        if (depth == 0) drawClose(cv, close, theme.muted);
    }
    // Hit testing checks the front card first.
    for (0..shown) |d| {
        const layer = stackLayer(b.w, d, 0);
        hits.ids[d] = list[d].id;
        hits.rects[d] = layer.rect;
        hits.closes[d] = if (d == 0) .{ .x = layer.rect.x + layer.rect.w - 30, .y = layer.rect.y + 6, .w = 24, .h = 24 } else .{ .x = 0, .y = 0, .w = 0, .h = 0 };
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
    _ = cjk;
    var hits = Hits{};
    cv.clear(0x00000000);
    const b = cv.bounds();
    const W = b.w;
    const H = b.h;
    (widgets.Popup{ .rect = .{ .x = 0, .y = 0, .w = W, .h = H } }).draw(cv, theme);

    const title: []const u8 = "通知中心";
    _ = font.drawTextCenteredY(cv, 16, .{ .x = 0, .y = 10, .w = W, .h = 32 }, title, theme.foreground);

    var clear_btn = widgets.Button{ .label = "全部清除", .style = .normal };
    const cw = font.textWidth(clear_btn.label) + 20;
    clear_btn.rect = .{ .x = W - cw - 12, .y = 12, .w = cw, .h = 28 };
    clear_btn.hovered = hover == .clear_all;
    clear_btn.draw(cv, font, theme);
    hits.clear_all = clear_btn.rect;

    var dnd_btn = widgets.Button{ .label = if (store.dnd) "勿扰：开" else "勿扰：关", .style = if (store.dnd) .accent else .normal };
    const dw = font.textWidth(dnd_btn.label) + 20;
    dnd_btn.rect = .{ .x = clear_btn.rect.x - dw - 8, .y = 12, .w = dw, .h = 28 };
    dnd_btn.hovered = hover == .dnd;
    dnd_btn.draw(cv, font, theme);
    hits.dnd = dnd_btn.rect;

    const items = store.items.items;
    if (items.len == 0) {
        font.drawTextCentered(cv, .{ .x = 0, .y = 52, .w = W, .h = H - 52 }, "暂无通知", theme.muted);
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

test "toast stack: older toasts sit lower, narrower and fainter" {
    const front = stackLayer(toast_width + 2 * toast_pad, 0, 0);
    const second = stackLayer(toast_width + 2 * toast_pad, 1, 0);
    const third = stackLayer(toast_width + 2 * toast_pad, 2, 0);
    try std.testing.expectEqual(@as(i32, 100), front.scale_pct);
    try std.testing.expectEqual(@as(i32, 95), second.scale_pct);
    try std.testing.expectEqual(@as(i32, 90), third.scale_pct);
    try std.testing.expect(second.rect.y > front.rect.y and third.rect.y > second.rect.y);
    try std.testing.expect(second.rect.w < front.rect.w and third.rect.w < second.rect.w);
    try std.testing.expect(second.opacity < front.opacity and third.opacity < second.opacity);
    try std.testing.expectEqual(front.rect.x + @divTrunc(front.rect.w, 2), second.rect.x + @divTrunc(second.rect.w, 2));
    const sz = stackSize(3);
    try std.testing.expect(sz.h >= third.rect.y + third.rect.h);
}

test "toast slide: ease-out from the right" {
    try std.testing.expectEqual(@as(i32, 36), slideOffset(1000, 1000));
    try std.testing.expect(slideOffset(1000, 1100) < 18);
    try std.testing.expectEqual(@as(i32, 0), slideOffset(1000, 1000 + slide_ms));
}
