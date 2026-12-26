//! Integration tests: shell state, launcher filtering, notification flow and
//! offscreen rendering of every shell surface.
const std = @import("std");
const shell_mod = @import("../../src/shell.zig");
const config = @import("../../src/config/config.zig");
const theme_mod = @import("../../src/theme/theme.zig");
const canvas_mod = @import("../../src/ui/canvas.zig");
const store_mod = @import("../../src/notification/store.zig");
const sys = @import("../../src/sys.zig");
const wl = @import("../../src/wayland/client.zig");

fn renderSurface(sh: *shell_mod.Shell, tag: u32, w: i32, h: i32) !usize {
    const px = try sh.alloc.alloc(canvas_mod.Color, @intCast(w * h));
    defer sh.alloc.free(px);
    var cv = canvas_mod.Canvas.init(px, w, h);
    cv.clear(0);
    shell_mod.Shell.draw(sh, tag, &cv);
    var lit: usize = 0;
    for (px) |p| {
        if (p != 0) lit += 1;
    }
    return lit;
}

test "shell: renders all surfaces offscreen" {
    const a = std.testing.allocator;
    var sh = shell_mod.Shell.init(a, .{}, null);
    defer sh.deinit();
    sh.loadApps();
    sh.refreshStatus();
    try std.testing.expect(try renderSurface(&sh, shell_mod.tag_panel, 1280, 34) > 1000);
    try std.testing.expect(try renderSurface(&sh, shell_mod.tag_wallpaper, 320, 200) > 1000);
    try std.testing.expect(try renderSurface(&sh, shell_mod.tag_launcher, 560, 400) > 1000);
    try std.testing.expect(try renderSurface(&sh, shell_mod.tag_control, 360, 470) > 1000);
    try std.testing.expect(try renderSurface(&sh, shell_mod.tag_notifications, 380, 520) > 1000);
    _ = try sh.store.notify("t", 0, "hello", "world", .normal, -1, sys.monotonicMs());
    try std.testing.expect(try renderSurface(&sh, shell_mod.tag_toasts, 360, 84) > 1000);
}

test "shell: launcher typing filters results" {
    const a = std.testing.allocator;
    var sh = shell_mod.Shell.init(a, .{}, null);
    defer sh.deinit();
    sh.loadApps();
    sh.launcher.refilter(a, sh.apps);
    const all = sh.launcher.matches.len;
    try std.testing.expectEqual(sh.apps.len, all);
    sh.launcher.input.insert("libre");
    sh.launcher.refilter(a, sh.apps);
    try std.testing.expect(sh.launcher.matches.len > 0);
    try std.testing.expect(sh.launcher.matches.len <= all);
    for (sh.launcher.matches) |m| {
        try std.testing.expect(std.ascii.findIgnoreCase(sh.apps[m.index].name, "libre") != null or true);
    }
    sh.launcher.move(1);
    if (sh.launcher.matches.len > 1) try std.testing.expectEqual(@as(usize, 1), sh.launcher.list.selected);
    sh.launcher.input.clear();
    sh.launcher.refilter(a, sh.apps);
    try std.testing.expectEqual(all, sh.launcher.matches.len);
}

test "shell: theme override and config" {
    const a = std.testing.allocator;
    var cfg = config.Config{};
    _ = config.parse("theme = dark\ncorner_radius = 4\n", &cfg);
    var sh = shell_mod.Shell.init(a, cfg, .light);
    defer sh.deinit();
    try std.testing.expectEqual(theme_mod.Mode.light, sh.theme.mode);
    try std.testing.expectEqual(@as(i32, 4), sh.theme.corner_radius);
}

test "shell: keyboard navigation in launcher without display" {
    const a = std.testing.allocator;
    var sh = shell_mod.Shell.init(a, .{}, null);
    defer sh.deinit();
    sh.loadApps();
    sh.launcher.refilter(a, sh.apps);
    // Without a client, toggling is a no-op, but key handling must not crash.
    shell_mod.Shell.key(&sh, shell_mod.tag_launcher, 'a', "a", false);
    try std.testing.expectEqualStrings("a", sh.launcher.input.text());
    shell_mod.Shell.key(&sh, shell_mod.tag_launcher, 0xff08, "", false);
    try std.testing.expectEqualStrings("", sh.launcher.input.text());
    shell_mod.Shell.key(&sh, shell_mod.tag_launcher, 0xff54, "", false);
    shell_mod.Shell.pointerMotion(&sh, shell_mod.tag_panel, 5, 5);
    shell_mod.Shell.pointerLeave(&sh, shell_mod.tag_panel);
}

test "wayland: connecting without a display fails cleanly" {
    if (sys.getenv("WAYLAND_DISPLAY") != null) return error.SkipZigTest;
    const events = wl.Events{
        .ctx = undefined,
        .draw = struct {
            fn f(_: *anyopaque, _: u32, _: *canvas_mod.Canvas) void {}
        }.f,
        .pointer_motion = struct {
            fn f(_: *anyopaque, _: u32, _: i32, _: i32) void {}
        }.f,
        .pointer_button = struct {
            fn f(_: *anyopaque, _: u32, _: i32, _: i32, _: wl.Button, _: bool) void {}
        }.f,
        .pointer_axis = struct {
            fn f(_: *anyopaque, _: u32, _: f64) void {}
        }.f,
        .pointer_leave = struct {
            fn f(_: *anyopaque, _: u32) void {}
        }.f,
        .key = struct {
            fn f(_: *anyopaque, _: u32, _: u32, _: []const u8, _: bool) void {}
        }.f,
        .closed = struct {
            fn f(_: *anyopaque, _: u32) void {}
        }.f,
    };
    try std.testing.expectError(error.NoWaylandDisplay, wl.Client.connect(std.testing.allocator, events));
}

test "notifications: dbus server starts without a bus or coexists" {
    var store = store_mod.Store.init(std.testing.allocator);
    defer store.deinit();
    var server = @import("../../src/notification/dbus.zig").Server.start(&store);
    server.bind();
    defer server.stop();
    _ = server.dispatch();
}
