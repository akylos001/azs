const std = @import("std");
const store_mod = @import("../../src/notification/store.zig");
const view = @import("../../src/notification/view.zig");

test "notifications: queue, ids, newest first" {
    var s = store_mod.Store.init(std.testing.allocator);
    defer s.deinit();
    const a = try s.notify("app", 0, "one", "", .normal, 0, 0);
    const b = try s.notify("app", 0, "two", "", .normal, 0, 0);
    try std.testing.expect(a != b);
    try std.testing.expectEqual(@as(usize, 2), s.items.items.len);
    try std.testing.expectEqualStrings("two", s.items.items[0].summary);
    try std.testing.expectEqual(@as(usize, 2), s.activeCount());
}

test "notifications: replace existing" {
    var s = store_mod.Store.init(std.testing.allocator);
    defer s.deinit();
    const a = try s.notify("app", 0, "one", "body", .low, 0, 0);
    const r = try s.notify("app", a, "updated", "new body", .critical, 0, 10);
    try std.testing.expectEqual(a, r);
    try std.testing.expectEqual(@as(usize, 1), s.items.items.len);
    try std.testing.expectEqualStrings("updated", s.items.items[0].summary);
    try std.testing.expectEqual(store_mod.Urgency.critical, s.items.items[0].urgency);
}

test "notifications: expiry, dismissal and history" {
    var s = store_mod.Store.init(std.testing.allocator);
    defer s.deinit();
    s.default_timeout_ms = 1000;
    const a = try s.notify("app", 0, "expires", "", .normal, 0, 0);
    const crit = try s.notify("app", 0, "critical", "", .critical, 0, 0);
    try std.testing.expect(!s.tick(500));
    try std.testing.expect(s.tick(1000));
    try std.testing.expectEqual(@as(usize, 1), s.activeCount()); // critical stays
    try std.testing.expectEqual(@as(usize, 2), s.items.items.len); // history kept
    try std.testing.expectEqual(store_mod.CloseReason.expired, s.closed.items[0].reason);
    try std.testing.expect(!s.dismiss(a));
    try std.testing.expect(s.dismiss(crit));
    try std.testing.expectEqual(@as(usize, 0), s.activeCount());
    try std.testing.expect(s.remove(a));
    try std.testing.expectEqual(@as(usize, 1), s.items.items.len);
    s.clearAll();
    try std.testing.expectEqual(@as(usize, 0), s.items.items.len);
}

test "notifications: do not disturb suppresses non-critical" {
    var s = store_mod.Store.init(std.testing.allocator);
    defer s.deinit();
    s.dnd = true;
    _ = try s.notify("app", 0, "quiet", "", .normal, 0, 0);
    _ = try s.notify("app", 0, "urgent", "", .critical, 0, 0);
    try std.testing.expectEqual(@as(usize, 1), s.activeCount());
    try std.testing.expectEqual(store_mod.Urgency.critical, s.highestActiveUrgency().?);
}

test "notifications: history limit" {
    var s = store_mod.Store.init(std.testing.allocator);
    defer s.deinit();
    s.history_limit = 5;
    for (0..12) |_| _ = try s.notify("app", 0, "x", "", .low, 0, 0);
    try std.testing.expectEqual(@as(usize, 5), s.items.items.len);
}

test "notifications: markup stripping" {
    var buf: [128]u8 = undefined;
    try std.testing.expectEqualStrings("bold & <i>", view.stripMarkup("<b>bold</b> &amp; &lt;i&gt;", &buf));
}
