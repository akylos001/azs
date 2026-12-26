const std = @import("std");
const config = @import("../../src/config/config.zig");
const metrics = @import("../../src/panel/metrics.zig");
const view = @import("../../src/settings/view.zig");
const model = @import("../../src/settings/model.zig");
const sys = @import("../../src/sys.zig");

test "ui_scale auto calculation" {
    try std.testing.expectEqual(@as(f32, 1.0), config.effectiveScale(0, 1920, 1));
    try std.testing.expectEqual(@as(f32, 1.5), config.effectiveScale(0, 2560, 1));
    try std.testing.expectEqual(@as(f32, 2.0), config.effectiveScale(0, 3840, 1));
    try std.testing.expectEqual(@as(f32, 1.25), config.effectiveScale(1.25, 1920, 1));
    try std.testing.expectEqual(@as(f32, 2.0), config.effectiveScale(2.0, 1920, 1));
}

test "ui_scale config parsing" {
    var cfg = config.Config{};
    _ = config.parse("ui_scale = 1.5\n", &cfg);
    try std.testing.expectEqual(@as(f32, 1.5), cfg.ui_scale);
    _ = config.parse("ui_scale = auto\n", &cfg);
    try std.testing.expectEqual(@as(f32, 0), cfg.ui_scale);
}

test "proc stat and meminfo parsing" {
    const st = metrics.parseCpuStat("cpu  100 0 50 800 50 0 0 0 0 0\ncpu0 1 2 3 4\n").?;
    try std.testing.expectEqual(@as(u64, 850), st.idle);
    try std.testing.expectEqual(@as(u64, 1000), st.total);
    const next = metrics.CpuTimes{ .idle = 900, .total = 1200 };
    // busy 150 of 200
    try std.testing.expectEqual(@as(u8, 75), metrics.cpuPercent(st, next));
    const m = metrics.parseMeminfo("MemTotal:       1000 kB\nMemFree:         100 kB\nMemAvailable:    750 kB\n");
    try std.testing.expectEqual(@as(u64, 1000), m.total_kb);
    try std.testing.expectEqual(@as(u8, 25), m.usedPercent());
}

test "settings tab hit testing" {
    const panel = view.Rect{ .x = 100, .y = 50, .w = view.panel_width, .h = view.panel_height };
    const r0 = view.tabRect(panel, 0);
    try std.testing.expectEqual(view.Tab.display, view.tabAt(panel, r0.x + 5, r0.y + 5).?);
    const r4 = view.tabRect(panel, 4);
    try std.testing.expectEqual(view.Tab.power, view.tabAt(panel, r4.x + 5, r4.y + 5).?);
    try std.testing.expect(view.tabAt(panel, panel.x + 400, panel.y + 10) == null);
    try std.testing.expect(view.tabAt(panel, 10, 10) == null);
}

test "config persistence updates keys and keeps others" {
    const alloc = std.testing.allocator;
    const path = "/tmp/azs-scale-test.conf";
    try sys.writeFile(path, "# comment\ntheme = dark\nui_scale = auto\n");
    try config.saveKey(alloc, path, "ui_scale", "2.0");
    try config.saveKey(alloc, path, "bar_height", "44");
    const data = try sys.readFile(alloc, path, 4096);
    defer alloc.free(data);
    var cfg = config.Config{};
    _ = config.parse(data, &cfg);
    try std.testing.expectEqual(@as(f32, 2.0), cfg.ui_scale);
    try std.testing.expectEqual(@as(i32, 44), cfg.bar_height);
    try std.testing.expect(cfg.theme == .dark);
    try std.testing.expect(std.mem.indexOf(u8, data, "# comment") != null);
}

test "input device parsing" {
    const text =
        "I: Bus=0011\nN: Name=\"AT Keyboard\"\nH: Handlers=sysrq kbd event0\n\n" ++
        "N: Name=\"USB Mouse\"\nH: Handlers=mouse0 event2\n\n" ++
        "N: Name=\"Power Button\"\nH: Handlers=kbd event1\n\n";
    var list = model.List{};
    model.parseInputDevices(text, &list);
    try std.testing.expectEqual(@as(usize, 3), list.len);
    try std.testing.expectEqualStrings("AT Keyboard", list.items[0].textA());
    try std.testing.expectEqualStrings("mouse", list.items[1].textB());
}
