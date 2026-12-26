//! Notification queue, history, priorities and dismissal.
const std = @import("std");

pub const Urgency = enum(u8) {
    low = 0,
    normal = 1,
    critical = 2,

    pub fn label(self: Urgency) []const u8 {
        return switch (self) {
            .low => "low",
            .normal => "normal",
            .critical => "critical",
        };
    }
};

pub const CloseReason = enum(u32) { expired = 1, dismissed = 2, closed_by_call = 3, undefined_reason = 4 };

pub const Notification = struct {
    id: u32,
    app_name: []u8,
    summary: []u8,
    body: []u8,
    urgency: Urgency = .normal,
    created_ms: i64 = 0,
    timeout_ms: i64 = 6000, // -1 = never expires (critical by default)
    active: bool = true, // shown as toast / not dismissed
    read: bool = false,

    pub fn deinit(self: *Notification, alloc: std.mem.Allocator) void {
        alloc.free(self.app_name);
        alloc.free(self.summary);
        alloc.free(self.body);
    }
};

pub const Store = struct {
    alloc: std.mem.Allocator,
    items: std.ArrayList(Notification) = .empty, // newest first
    next_id: u32 = 1,
    history_limit: usize = 100,
    default_timeout_ms: i64 = 6000,
    dnd: bool = false,
    closed: std.ArrayList(struct { id: u32, reason: CloseReason }) = .empty,

    pub fn init(alloc: std.mem.Allocator) Store {
        return .{ .alloc = alloc };
    }

    pub fn deinit(self: *Store) void {
        for (self.items.items) |*n| n.deinit(self.alloc);
        self.items.deinit(self.alloc);
        self.closed.deinit(self.alloc);
    }

    fn find(self: *Store, id: u32) ?usize {
        for (self.items.items, 0..) |n, i| if (n.id == id) return i;
        return null;
    }

    /// Adds or replaces (when replaces_id matches) a notification. Returns its id.
    pub fn notify(self: *Store, app_name: []const u8, replaces_id: u32, summary: []const u8, body: []const u8, urgency: Urgency, timeout_ms: i64, now_ms: i64) !u32 {
        const timeout: i64 = if (timeout_ms == 0) (if (urgency == .critical) -1 else self.default_timeout_ms) else timeout_ms;
        if (replaces_id != 0) {
            if (self.find(replaces_id)) |idx| {
                var n = &self.items.items[idx];
                self.alloc.free(n.app_name);
                self.alloc.free(n.summary);
                self.alloc.free(n.body);
                n.app_name = try self.alloc.dupe(u8, app_name);
                n.summary = try self.alloc.dupe(u8, summary);
                n.body = try self.alloc.dupe(u8, body);
                n.urgency = urgency;
                n.created_ms = now_ms;
                n.timeout_ms = timeout;
                n.active = !self.dnd or urgency == .critical;
                n.read = false;
                const copy = n.*;
                _ = self.items.orderedRemove(idx);
                try self.items.insert(self.alloc, 0, copy);
                return replaces_id;
            }
        }
        const id = self.next_id;
        self.next_id +%= 1;
        if (self.next_id == 0) self.next_id = 1;
        const n = Notification{
            .id = id,
            .app_name = try self.alloc.dupe(u8, app_name),
            .summary = try self.alloc.dupe(u8, summary),
            .body = try self.alloc.dupe(u8, body),
            .urgency = urgency,
            .created_ms = now_ms,
            .timeout_ms = timeout,
            .active = !self.dnd or urgency == .critical,
        };
        try self.items.insert(self.alloc, 0, n);
        while (self.items.items.len > self.history_limit) {
            var old = self.items.pop().?;
            old.deinit(self.alloc);
        }
        return id;
    }

    pub fn close(self: *Store, id: u32, reason: CloseReason) bool {
        const idx = self.find(id) orelse return false;
        if (!self.items.items[idx].active) return false;
        self.items.items[idx].active = false;
        self.closed.append(self.alloc, .{ .id = id, .reason = reason }) catch {};
        return true;
    }

    pub fn dismiss(self: *Store, id: u32) bool {
        return self.close(id, .dismissed);
    }

    /// Removes a notification from history entirely.
    pub fn remove(self: *Store, id: u32) bool {
        const idx = self.find(id) orelse return false;
        if (self.items.items[idx].active) self.closed.append(self.alloc, .{ .id = id, .reason = .dismissed }) catch {};
        var n = self.items.orderedRemove(idx);
        n.deinit(self.alloc);
        return true;
    }

    pub fn clearAll(self: *Store) void {
        for (self.items.items) |n| {
            if (n.active) self.closed.append(self.alloc, .{ .id = n.id, .reason = .dismissed }) catch {};
        }
        for (self.items.items) |*n| n.deinit(self.alloc);
        self.items.clearRetainingCapacity();
    }

    pub fn markAllRead(self: *Store) void {
        for (self.items.items) |*n| n.read = true;
    }

    /// Expires toasts whose timeout elapsed. Returns true if anything changed.
    pub fn tick(self: *Store, now_ms: i64) bool {
        var changed = false;
        for (self.items.items) |*n| {
            if (n.active and n.timeout_ms > 0 and now_ms - n.created_ms >= n.timeout_ms) {
                n.active = false;
                self.closed.append(self.alloc, .{ .id = n.id, .reason = .expired }) catch {};
                changed = true;
            }
        }
        return changed;
    }

    pub fn activeCount(self: *const Store) usize {
        var c: usize = 0;
        for (self.items.items) |n| {
            if (n.active) c += 1;
        }
        return c;
    }

    pub fn unreadCount(self: *const Store) usize {
        var c: usize = 0;
        for (self.items.items) |n| {
            if (!n.read) c += 1;
        }
        return c;
    }

    /// Highest urgency among active notifications.
    pub fn highestActiveUrgency(self: *const Store) ?Urgency {
        var best: ?Urgency = null;
        for (self.items.items) |n| {
            if (!n.active) continue;
            if (best == null or @backingInt(n.urgency) > @backingInt(best.?)) best = n.urgency;
        }
        return best;
    }

    /// Milliseconds until the next toast expiry, or null if none pending.
    pub fn nextExpiryIn(self: *const Store, now_ms: i64) ?i64 {
        var best: ?i64 = null;
        for (self.items.items) |n| {
            if (!n.active or n.timeout_ms <= 0) continue;
            const left = @max(0, n.timeout_ms - (now_ms - n.created_ms));
            if (best == null or left < best.?) best = left;
        }
        return best;
    }
};
