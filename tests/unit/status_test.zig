const std = @import("std");
const status = @import("../../src/panel/status.zig");
const sys = @import("../../src/sys.zig");

fn mk(path: []const u8, data: []const u8) !void {
    // create parent dirs
    const parent = std.fs.path.dirname(path).?;
    sys.mkdirP(parent);
    try sys.writeFile(path, data);
}

test "status: battery from sysfs" {
    const a = std.testing.allocator;
    const root = "/tmp/azs-sysfs-bat";
    try mk(root ++ "/sys/class/power_supply/AC/type", "Mains\n");
    try mk(root ++ "/sys/class/power_supply/BAT0/type", "Battery\n");
    try mk(root ++ "/sys/class/power_supply/BAT0/capacity", "73\n");
    try mk(root ++ "/sys/class/power_supply/BAT0/status", "Charging\n");
    const b = status.readBattery(a, root);
    try std.testing.expect(b.present);
    try std.testing.expectEqual(@as(u8, 73), b.percent);
    try std.testing.expect(b.charging);

    const none = status.readBattery(a, "/tmp/azs-sysfs-empty");
    try std.testing.expect(!none.present);
}

test "status: network from sysfs" {
    const a = std.testing.allocator;
    const root = "/tmp/azs-sysfs-net";
    try mk(root ++ "/sys/class/net/lo/operstate", "unknown\n");
    try mk(root ++ "/sys/class/net/wlan0/operstate", "up\n");
    try mk(root ++ "/sys/class/net/eth0/operstate", "down\n");
    var n = status.readNetwork(a, root);
    try std.testing.expectEqual(status.Network.Kind.wifi, n.kind);
    try std.testing.expectEqualStrings("wlan0", n.iface());

    try mk(root ++ "/sys/class/net/eth0/operstate", "up\n");
    n = status.readNetwork(a, root);
    try std.testing.expectEqual(status.Network.Kind.ethernet, n.kind);

    try mk(root ++ "/sys/class/net/wlan0/operstate", "down\n");
    try mk(root ++ "/sys/class/net/eth0/operstate", "down\n");
    n = status.readNetwork(a, root);
    try std.testing.expectEqual(status.Network.Kind.offline, n.kind);
}

test "status: brightness from sysfs" {
    const a = std.testing.allocator;
    const root = "/tmp/azs-sysfs-bl";
    try mk(root ++ "/sys/class/backlight/intel_backlight/brightness", "480\n");
    try mk(root ++ "/sys/class/backlight/intel_backlight/max_brightness", "960\n");
    const b = status.readBrightness(a, root);
    try std.testing.expect(b.available);
    try std.testing.expectEqual(@as(u8, 50), b.percent);
    try std.testing.expectEqualStrings("intel_backlight", b.device[0..b.device_len]);
}

test "status: volume parsers" {
    const w = status.parseWpctl("Volume: 0.45\n").?;
    try std.testing.expectEqual(@as(u16, 45), w.percent);
    try std.testing.expect(!w.muted);
    const m = status.parseWpctl("Volume: 1.00 [MUTED]\n").?;
    try std.testing.expectEqual(@as(u16, 100), m.percent);
    try std.testing.expect(m.muted);
    try std.testing.expect(status.parseWpctl("garbage") == null);

    const p = status.parsePactl("Volume: front-left: 29491 /  45% / -20.79 dB, front-right: 29491 /  45% / -20.79 dB\n").?;
    try std.testing.expectEqual(@as(u16, 45), p.percent);
    const am = status.parseAmixer("  Front Left: Playback 32768 [50%] [off]\n").?;
    try std.testing.expectEqual(@as(u16, 50), am.percent);
    try std.testing.expect(am.muted);
}

test "status: clock formatting" {
    var buf: [64]u8 = undefined;
    const clk = status.Clock{ .hour = 23, .minute = 5, .second = 9, .year = 2026, .month = 12, .day = 25, .weekday = 5 };
    try std.testing.expectEqualStrings("12-25 周五 23:05", status.formatClock(&buf, clk, false, true, false));
    try std.testing.expectEqualStrings("12-25 周五 23:05:09", status.formatClock(&buf, clk, true, true, true));
    var c2 = clk;
    c2.hour = 0;
    try std.testing.expectEqualStrings("12-25 周五 上午 12:05", status.formatClock(&buf, c2, false, false, false));
}

test "status: niri workspaces json" {
    const json =
        \\{"Ok":{"Workspaces":[{"id":1,"idx":1,"is_active":true,"is_focused":false},{"id":2,"idx":2,"is_active":false,"is_focused":true},{"id":3,"idx":3,"is_active":false,"is_focused":false}]}}
    ;
    const ws = status.parseNiriWorkspaces(json).?;
    try std.testing.expectEqual(@as(u8, 3), ws.count);
    try std.testing.expectEqual(@as(u8, 2), ws.active);
    try std.testing.expect(status.parseNiriWorkspaces("{\"Err\":\"x\"}") == null);
}
