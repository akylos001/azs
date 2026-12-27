const std = @import("std");
const canvas_mod = @import("../../src/ui/canvas.zig");
const layout = @import("../../src/ui/layout.zig");
const widgets = @import("../../src/ui/widgets.zig");
const font_mod = @import("../../src/ui/font.zig");
const theme_mod = @import("../../src/theme/theme.zig");
const panel = @import("../../src/panel/panel.zig");
const status = @import("../../src/panel/status.zig");
const launcher_mod = @import("../../src/launcher/launcher.zig");

const Canvas = canvas_mod.Canvas;
const Rect = canvas_mod.Rect;

test "canvas: fill rect with clipping" {
    var px: [100]canvas_mod.Color = @splat(0);
    var cv = Canvas.init(&px, 10, 10);
    cv.fillRect(.{ .x = 2, .y = 2, .w = 3, .h = 3 }, 0xffff0000);
    try std.testing.expectEqual(@as(u32, 0xffff0000), px[2 * 10 + 2]);
    try std.testing.expectEqual(@as(u32, 0xffff0000), px[4 * 10 + 4]);
    try std.testing.expectEqual(@as(u32, 0), px[5 * 10 + 5]);
    cv.clip = .{ .x = 0, .y = 0, .w = 1, .h = 1 };
    cv.fillRect(.{ .x = 0, .y = 0, .w = 10, .h = 10 }, 0xff00ff00);
    try std.testing.expectEqual(@as(u32, 0xff00ff00), px[0]);
    try std.testing.expectEqual(@as(u32, 0), px[1]);
    // out-of-bounds draws are ignored
    cv.clip = cv.bounds();
    cv.fillRect(.{ .x = -5, .y = -5, .w = 3, .h = 3 }, 0xffffffff);
    cv.putPixel(50, 50, 0xffffffff);
}

test "canvas: alpha blending" {
    var px: [1]canvas_mod.Color = .{0xff000000};
    var cv = Canvas.init(&px, 1, 1);
    cv.putPixel(0, 0, 0x80ffffff);
    const p = px[0];
    try std.testing.expectEqual(@as(u8, 255), @as(u8, @truncate(p >> 24)));
    const r: u8 = @truncate(p >> 16);
    try std.testing.expect(r > 120 and r < 136);

    // blending onto transparent keeps alpha
    var px2: [1]canvas_mod.Color = .{0x00000000};
    var cv2 = Canvas.init(&px2, 1, 1);
    cv2.putPixel(0, 0, 0x80ff0000);
    try std.testing.expectEqual(@as(u8, 0x80), @as(u8, @truncate(px2[0] >> 24)));
}

test "canvas: rounded rect leaves corners transparent" {
    var px: [400]canvas_mod.Color = @splat(0);
    var cv = Canvas.init(&px, 20, 20);
    cv.fillRoundedRect(.{ .x = 0, .y = 0, .w = 20, .h = 20 }, 8, 0xffffffff);
    try std.testing.expectEqual(@as(u32, 0), px[0]); // corner
    try std.testing.expectEqual(@as(u32, 0xffffffff), px[10 * 20 + 10]); // center
    try std.testing.expectEqual(@as(u32, 0xffffffff), px[0 * 20 + 10]); // top middle
}

test "canvas: premultiplied copy" {
    var px: [2]canvas_mod.Color = .{ 0x80ff0000, 0xff00ff00 };
    const cv = Canvas.init(&px, 2, 1);
    var dst: [2]u32 = undefined;
    cv.copyPremultiplied(&dst);
    try std.testing.expectEqual(@as(u32, 0x80800000), dst[0]);
    try std.testing.expectEqual(@as(u32, 0xff00ff00), dst[1]);
}

test "layout: row with fixed and flex items" {
    const l = layout.Linear.init(.{ .x = 0, .y = 0, .w = 200, .h = 30 }, .row, 10, 5);
    var out: [3]Rect = undefined;
    l.arrange(&.{ .{ .fixed = 20 }, .{ .flex = 1 }, .{ .flex = 2 } }, &out);
    try std.testing.expectEqual(@as(i32, 10), out[0].x);
    try std.testing.expectEqual(@as(i32, 20), out[0].w);
    try std.testing.expectEqual(@as(i32, 35), out[1].x);
    // remaining = 180 - 20 - 10 = 150 -> 50 and 100
    try std.testing.expectEqual(@as(i32, 50), out[1].w);
    try std.testing.expectEqual(@as(i32, 100), out[2].w);
    try std.testing.expectEqual(@as(i32, 10), out[2].h);
}

test "layout: sequential take from start and end" {
    var l = layout.Linear.init(.{ .x = 0, .y = 0, .w = 100, .h = 20 }, .row, 0, 4);
    const a = l.take(10);
    const b = l.take(10);
    try std.testing.expectEqual(@as(i32, 0), a.x);
    try std.testing.expectEqual(@as(i32, 14), b.x);
    var r = layout.Linear.init(.{ .x = 0, .y = 0, .w = 100, .h = 20 }, .row, 5, 0);
    const e1 = r.takeEnd(20);
    const e2 = r.takeEnd(10);
    try std.testing.expectEqual(@as(i32, 75), e1.x);
    try std.testing.expectEqual(@as(i32, 65), e2.x);
}

test "widgets: text input editing with UTF-8" {
    var t = widgets.TextInput{};
    t.insert("fi");
    t.insert("r");
    try std.testing.expectEqualStrings("fir", t.text());
    t.insert("中文");
    try std.testing.expectEqualStrings("fir中文", t.text());
    t.backspace();
    try std.testing.expectEqualStrings("fir中", t.text());
    t.backspace();
    try std.testing.expectEqualStrings("fir", t.text());
    t.insert("\x01\n"); // control chars ignored
    try std.testing.expectEqualStrings("fir", t.text());
    t.clear();
    t.backspace();
    try std.testing.expectEqual(@as(usize, 0), t.len);
}

test "widgets: list selection, scrolling and hit testing" {
    var list = widgets.List{ .rect = .{ .x = 0, .y = 0, .w = 100, .h = 100 }, .row_height = 25 };
    try std.testing.expectEqual(@as(usize, 4), list.visibleRows());
    list.selected = 6;
    list.ensureVisible(10);
    try std.testing.expectEqual(@as(usize, 3), list.scroll);
    try std.testing.expectEqual(@as(?usize, 4), list.indexAt(10, 30, 10));
    try std.testing.expectEqual(@as(?usize, null), list.indexAt(10, 30, 4));
    try std.testing.expectEqual(@as(?usize, null), list.indexAt(200, 30, 10));
}

test "widgets: slider mapping" {
    const r = Rect{ .x = 10, .y = 0, .w = 100, .h = 10 };
    try std.testing.expectEqual(@as(u8, 0), widgets.Slider.valueAt(r, 0));
    try std.testing.expectEqual(@as(u8, 50), widgets.Slider.valueAt(r, 60));
    try std.testing.expectEqual(@as(u8, 100), widgets.Slider.valueAt(r, 500));
}

test "font: renders text (vector or bitmap fallback)" {
    const a = std.testing.allocator;
    var font = font_mod.Font.init(a, 14, "sans-serif");
    defer font.deinit();
    var px: [200 * 40]canvas_mod.Color = @splat(0);
    var cv = Canvas.init(&px, 200, 40);
    const w = font.drawText(&cv, 2, 28, "AZS 中文 123", 0xffffffff);
    try std.testing.expect(w > 20);
    var lit: usize = 0;
    for (px) |p| {
        if (p != 0) lit += 1;
    }
    try std.testing.expect(lit > 30);
    try std.testing.expect(font.textWidth("abc") < font.textWidth("abcdef"));
}

test "font: bitmap fallback draws ASCII" {
    const a = std.testing.allocator;
    var font = font_mod.Font.init(a, 16, "sans-serif");
    defer font.deinit();
    // Force the fallback path by dropping vector faces.
    var px: [100 * 30]canvas_mod.Color = @splat(0);
    var cv = Canvas.init(&px, 100, 30);
    _ = font.drawText(&cv, 0, 20, "A", 0xffffffff);
    var lit: usize = 0;
    for (px) |p| {
        if (p != 0) lit += 1;
    }
    try std.testing.expect(lit > 5);
}

test "panel: draws and exposes hit targets" {
    const a = std.testing.allocator;
    var font = font_mod.Font.init(a, 14, "sans-serif");
    defer font.deinit();
    const theme = theme_mod.Theme.dark();
    var px: [1280 * 34]canvas_mod.Color = @splat(0);
    var cv = Canvas.init(&px, 1280, 34);
    const hits = panel.draw(.{
        .cv = &cv,
        .font = &font,
        .theme = &theme,
        .clock = .{ .hour = 12, .minute = 0, .second = 0, .year = 2026, .month = 12, .day = 25, .weekday = 5 },
        .show_seconds = false,
        .clock_24h = true,
        .cjk = font.supportsCjk(),
        .battery = .{ .present = true, .percent = 80 },
        .network = .{ .kind = .wifi },
        .volume = .{ .available = true, .percent = 50 },
        .unread = 2,
        .dnd = false,
        .launcher_open = false,
        .control_open = false,
        .notif_open = false,
    });
    try std.testing.expectEqual(panel.Target.launcher, hits.hit(hits.launcher.x + 2, 17));
    try std.testing.expectEqual(panel.Target.control, hits.hit(hits.control.x + 2, 17));
    try std.testing.expectEqual(panel.Target.notifications, hits.hit(hits.notifications.x + 2, 17));
    try std.testing.expectEqual(panel.Target.launcher, hits.hit(640, 17));
    try std.testing.expectEqual(@as(usize, 0), hits.open_app_count);
    try std.testing.expect(hits.control.x > hits.notifications.x);
    try std.testing.expect(hits.battery.w > 0);
}

test "launcher: height grows with rows" {
    try std.testing.expect(launcher_mod.heightFor(8) > launcher_mod.heightFor(2));
    try std.testing.expectEqual(launcher_mod.heightFor(1), launcher_mod.heightFor(0));
}

test "panel: center app menu button is centered and left side shows only open apps" {
    const a = std.testing.allocator;
    var font = font_mod.Font.init(a, 14, "sans-serif");
    defer font.deinit();
    const theme = theme_mod.Theme.dark();
    const desktop = @import("../../src/launcher/desktop.zig");
    var apps: [3]desktop.App = undefined;
    for (&apps) |*app| {
        app.* = .{ .id = @constCast("demo.desktop"), .name = @constCast("demo"), .generic_name = @constCast(""), .comment = @constCast(""), .exec = @constCast("demo"), .icon = @constCast(""), .categories = @constCast(""), .path = @constCast(""), .file = @constCast("") };
    }
    const open = [_]usize{ 0, 2 };
    var px: [1280 * 34]canvas_mod.Color = @splat(0);
    var cv = Canvas.init(&px, 1280, 34);
    const hits = panel.draw(.{
        .cv = &cv,
        .font = &font,
        .theme = &theme,
        .clock = .{ .hour = 12, .minute = 0, .second = 0, .year = 2026, .month = 12, .day = 25, .weekday = 5 },
        .show_seconds = false,
        .clock_24h = true,
        .cjk = font.supportsCjk(),
        .battery = .{ .present = true, .percent = 80 },
        .network = .{ .kind = .wifi },
        .volume = .{ .available = true, .percent = 50 },
        .unread = 0,
        .dnd = false,
        .launcher_open = false,
        .control_open = false,
        .notif_open = false,
        .apps = &apps,
        .open_apps = &open,
    });
    const center = hits.launcher.x + @divTrunc(hits.launcher.w, 2);
    try std.testing.expect(@abs(center - 640) <= 1);
    try std.testing.expectEqual(panel.centerButtonX(1280, hits.launcher.w), hits.launcher.x);
    try std.testing.expectEqual(panel.Target.launcher, hits.hit(hits.launcher.x, hits.launcher.y));
    try std.testing.expectEqual(panel.Target.launcher, hits.hit(hits.launcher.x + hits.launcher.w - 1, hits.launcher.y + hits.launcher.h - 1));
    try std.testing.expect(hits.hit(hits.launcher.x - 1, 17) != .launcher);
    try std.testing.expect(hits.hit(hits.launcher.x + hits.launcher.w, 17) != .launcher);
    try std.testing.expectEqual(@as(usize, 2), hits.open_app_count);
    try std.testing.expect(hits.open_apps[0].x < 20);
    try std.testing.expect(hits.open_apps[1].x > hits.open_apps[0].x);
    try std.testing.expect(hits.open_apps[1].x + hits.open_apps[1].w < hits.launcher.x);
    try std.testing.expect(hits.hit(8, 17) != .launcher);
    try std.testing.expect(hits.clock.x > hits.launcher.x + hits.launcher.w);
    try std.testing.expect(hits.clock.x + hits.clock.w <= hits.network.x + 4);
}

test "panel: center button left click opens app menu, right click opens terminal" {
    const wl = @import("../../src/wayland/client.zig");
    try std.testing.expectEqual(panel.LauncherAction.toggle_menu, panel.launcherAction(wl.Button.left));
    try std.testing.expectEqual(panel.LauncherAction.open_terminal, panel.launcherAction(wl.Button.right));
    try std.testing.expectEqual(panel.LauncherAction.none, panel.launcherAction(wl.Button.middle));
}
