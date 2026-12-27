const std = @import("std");
const shell_mod = @import("../../src/shell.zig");
const panel = @import("../../src/panel/panel.zig");

test "notifications: stays open right after the bell click, before the pointer enters it" {
    var p = shell_mod.NotifPointer{};
    p.on_panel = true;
    p.on_bell = true;
    try std.testing.expect(!p.tick(10_000));
    try std.testing.expect(!p.pending());
}

test "notifications: crossing the gap from the bell to the panel keeps it open" {
    var p = shell_mod.NotifPointer{};
    p.panelMotion(true, 0);
    p.panelLeave(100); // left the bar into the gap
    try std.testing.expect(p.pending());
    try std.testing.expect(!p.tick(200));
    p.popupEnter(); // arrived on the notification panel
    try std.testing.expect(!p.pending());
    try std.testing.expect(!p.tick(5000));
}

test "notifications: leaving the notification panel closes it after the grace period" {
    var p = shell_mod.NotifPointer{};
    p.popupEnter();
    try std.testing.expect(!p.popupLeave(1000));
    try std.testing.expect(!p.tick(1000 + shell_mod.notif_grace_ms - 1));
    try std.testing.expect(p.tick(1000 + shell_mod.notif_grace_ms));
}

test "notifications: moving from the panel back onto the bell keeps it open" {
    var p = shell_mod.NotifPointer{};
    p.popupEnter();
    _ = p.popupLeave(1000);
    p.panelMotion(true, 1010);
    try std.testing.expect(!p.pending());
    try std.testing.expect(!p.tick(9000));
}

test "notifications: leaving the bell without entering the panel closes it" {
    var p = shell_mod.NotifPointer{};
    p.panelMotion(true, 0);
    p.panelMotion(false, 100); // moved along the bar away from the bell
    try std.testing.expect(!p.tick(100 + shell_mod.notif_grace_ms - 1));
    try std.testing.expect(p.tick(100 + shell_mod.notif_grace_ms));
}

test "bar placement: flush to the top on AZC and on Niri" {
    const azc = shell_mod.Shell.panelPlacement(34, false);
    // AZC offsets exclusive layers by their own reserved strip (zone + margin),
    // so y = (zone + margin) + margin must be 0 and the reserved strip must be 34.
    try std.testing.expectEqual(@as(i32, 0), azc.exclusive_zone + 2 * azc.margin_top);
    try std.testing.expectEqual(@as(i32, 34), azc.exclusive_zone + azc.margin_top);
    const niri = shell_mod.Shell.panelPlacement(34, true);
    try std.testing.expectEqual(@as(i32, 0), niri.margin_top);
    try std.testing.expectEqual(@as(i32, 34), niri.exclusive_zone);
    const scaled = shell_mod.Shell.panelPlacement(68, false);
    try std.testing.expectEqual(@as(i32, 0), scaled.exclusive_zone + 2 * scaled.margin_top);
    try std.testing.expectEqual(@as(i32, 68), scaled.exclusive_zone + scaled.margin_top);
}

test "center button x is centered" {
    try std.testing.expectEqual(@as(i32, 606), panel.centerButtonX(1280, 68));
}
