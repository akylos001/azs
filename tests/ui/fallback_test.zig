const std = @import("std");
const font_mod = @import("../../src/ui/font.zig");
const launcher_mod = @import("../../src/launcher/launcher.zig");
const icons = @import("../../src/launcher/icons.zig");

test "utf-8 chinese strings decode to CJK codepoints" {
    const samples = [_][]const u8{ "设置", "终端", "火狐浏览器" };
    const expect_counts = [_]usize{ 2, 2, 5 };
    for (samples, expect_counts) |s, n| {
        var it = font_mod.Utf8Iterator{ .bytes = s };
        var count: usize = 0;
        while (it.next()) |cp| {
            try std.testing.expect(cp >= 0x4E00 and cp <= 0x9FFF);
            count += 1;
        }
        try std.testing.expectEqual(n, count);
    }
}

test "font fallback renders ASCII and Chinese glyphs" {
    const alloc = std.testing.allocator;
    var font = font_mod.Font.init(alloc, 16, "sans-serif");
    defer font.deinit();
    try std.testing.expect(font.inkOf("AZS Settings") > 0 or !font.hasVectorFont());
    if (font.supportsCjk()) {
        for ([_][]const u8{ "设置", "终端", "火狐浏览器" }) |s| {
            var it = font_mod.Utf8Iterator{ .bytes = s };
            while (it.next()) |cp| try std.testing.expect(font.hasGlyph(cp));
            try std.testing.expect(font.inkOf(s) > 20);
        }
        try std.testing.expect(font.faceCount() >= 1);
    }
}

test "launcher hit-testing, click target and scroll clamping" {
    var l = launcher_mod.Launcher{};
    l.panel = .{ .x = 100, .y = 50, .w = 560, .h = launcher_mod.heightFor(8) };
    l.list.rect = .{ .x = 108, .y = 50 + launcher_mod.header_height, .w = 544, .h = 8 * launcher_mod.row_height };
    l.list.row_height = launcher_mod.row_height;
    const count: usize = 20;
    // fake match count by pointing matches at a stack array
    var matches: [20]@import("../../src/launcher/search.zig").Match = undefined;
    for (&matches, 0..) |*m, i| m.* = .{ .index = i, .score = 0 };
    l.matches = &matches;

    const y0 = l.list.rect.y;
    try std.testing.expectEqual(@as(?usize, 0), l.indexAt(200, y0 + 5));
    try std.testing.expectEqual(@as(?usize, 3), l.indexAt(200, y0 + 3 * launcher_mod.row_height + 5));
    try std.testing.expectEqual(@as(?usize, null), l.indexAt(200, y0 - 5)); // search box
    try std.testing.expectEqual(@as(?usize, null), l.indexAt(10, y0 + 5)); // outside panel
    try std.testing.expect(l.panelContains(120, 60));
    try std.testing.expect(!l.panelContains(20, 20));

    l.scrollBy(3);
    try std.testing.expectEqual(@as(usize, 3), l.list.scroll);
    try std.testing.expectEqual(@as(?usize, 3), l.indexAt(200, y0 + 5));
    l.scrollBy(100);
    try std.testing.expectEqual(count - l.list.visibleRows(), l.list.scroll);
    l.scrollBy(-100);
    try std.testing.expectEqual(@as(usize, 0), l.list.scroll);
    l.wheel(10);
    try std.testing.expectEqual(@as(usize, 2), l.list.scroll);
    l.wheel(-10);
    try std.testing.expectEqual(@as(usize, 0), l.list.scroll);
    // selection is independent of wheel scrolling
    try std.testing.expectEqual(@as(usize, 0), l.list.selected);
    l.matches = &.{};
}

test "png icon decode and scale" {
    const alloc = std.testing.allocator;
    const path = icons.resolve(alloc, "google-chrome") orelse return error.SkipZigTest;
    defer alloc.free(path);
    const src = icons.decodePng(alloc, path) orelse return error.DecodeFailed;
    defer alloc.free(src.rgba);
    const small = try icons.scale(alloc, src, icons.icon_size);
    defer alloc.free(small.rgba);
    try std.testing.expectEqual(icons.icon_size, small.w);
    var opaque_px: usize = 0;
    var i: usize = 3;
    while (i < small.rgba.len) : (i += 4) {
        if (small.rgba[i] > 0) opaque_px += 1;
    }
    try std.testing.expect(opaque_px > 50);
}

test "launcher: wheel scrolls a 48-app list to the bottom and back across redraws" {
    const a = std.testing.allocator;
    const canvas_mod = @import("../../src/ui/canvas.zig");
    const theme_mod = @import("../../src/theme/theme.zig");
    const desktop = @import("../../src/launcher/desktop.zig");
    const search = @import("../../src/launcher/search.zig");

    var apps: [48]desktop.App = undefined;
    for (&apps) |*app| {
        app.* = .{ .id = @constCast("a"), .name = @constCast("App"), .generic_name = @constCast(""), .comment = @constCast(""), .exec = @constCast("true"), .icon = @constCast(""), .categories = @constCast(""), .path = @constCast(""), .file = @constCast("") };
    }
    var matches: [48]search.Match = undefined;
    for (&matches, 0..) |*m, i| m.* = .{ .index = i, .score = 0 };

    var l = launcher_mod.Launcher{};
    l.matches = &matches;
    l.list.selected = 0;

    var font = font_mod.Font.init(a, 14, "sans-serif");
    defer font.deinit();
    const theme = theme_mod.Theme{};
    const W = 1280;
    const H = 800;
    const px = try a.alloc(canvas_mod.Color, W * H);
    defer a.free(px);
    var cv = canvas_mod.Canvas.init(px, W, H);

    l.drawOverlay(a, &cv, &font, &theme, &apps, 560);
    try std.testing.expectEqual(@as(usize, 8), l.list.visibleRows());

    var steps: usize = 0;
    while (l.list.scroll < 40 and steps < 100) : (steps += 1) {
        l.wheel(15);
        l.drawOverlay(a, &cv, &font, &theme, &apps, 560);
    }
    try std.testing.expectEqual(@as(usize, 40), l.list.scroll);
    try std.testing.expectEqual(@as(usize, 0), l.list.selected);

    steps = 0;
    while (l.list.scroll > 0 and steps < 100) : (steps += 1) {
        l.wheel(-15);
        l.drawOverlay(a, &cv, &font, &theme, &apps, 560);
    }
    try std.testing.expectEqual(@as(usize, 0), l.list.scroll);

    var i: usize = 0;
    while (i < 12) : (i += 1) l.move(1);
    try std.testing.expect(l.list.selected >= l.list.scroll and l.list.selected < l.list.scroll + l.list.visibleRows());
    l.matches = &.{};
}
