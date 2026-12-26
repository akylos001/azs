//! Simple linear layout containers (row / column) with padding, spacing and
//! fixed or flexible children.
const std = @import("std");
const canvas_mod = @import("canvas.zig");
pub const Rect = canvas_mod.Rect;

pub const Direction = enum { row, column };

pub const Item = union(enum) {
    fixed: i32,
    flex: u16,
};

pub const Linear = struct {
    area: Rect,
    dir: Direction,
    padding: i32 = 0,
    spacing: i32 = 0,
    cursor: i32 = 0,
    flex_total: u16 = 0,
    fixed_total: i32 = 0,
    count: usize = 0,

    pub fn init(area: Rect, dir: Direction, padding: i32, spacing: i32) Linear {
        return .{ .area = area, .dir = dir, .padding = padding, .spacing = spacing };
    }

    fn mainLen(self: *const Linear) i32 {
        return (if (self.dir == .row) self.area.w else self.area.h) - 2 * self.padding;
    }

    /// Computes rectangles for all items in order.
    pub fn arrange(self: *const Linear, items: []const Item, out: []Rect) void {
        var flex_total: u32 = 0;
        var fixed_total: i32 = 0;
        for (items) |it| switch (it) {
            .fixed => |v| fixed_total += v,
            .flex => |f| flex_total += f,
        };
        const spacing_total: i32 = if (items.len > 1) self.spacing * @as(i32, @intCast(items.len - 1)) else 0;
        const remaining = @max(0, self.mainLen() - fixed_total - spacing_total);
        var pos: i32 = (if (self.dir == .row) self.area.x else self.area.y) + self.padding;
        const cross_start: i32 = (if (self.dir == .row) self.area.y else self.area.x) + self.padding;
        const cross_len: i32 = @max(0, (if (self.dir == .row) self.area.h else self.area.w) - 2 * self.padding);
        for (items, 0..) |it, i| {
            if (i >= out.len) break;
            const len: i32 = switch (it) {
                .fixed => |v| v,
                .flex => |f| if (flex_total == 0) 0 else @intCast(@divTrunc(@as(i64, remaining) * f, flex_total)),
            };
            out[i] = if (self.dir == .row)
                .{ .x = pos, .y = cross_start, .w = len, .h = cross_len }
            else
                .{ .x = cross_start, .y = pos, .w = cross_len, .h = len };
            pos += len + self.spacing;
        }
    }

    /// Sequentially takes a fixed-size slot from the start.
    pub fn take(self: *Linear, len: i32) Rect {
        if (self.count > 0) self.cursor += self.spacing;
        self.count += 1;
        const start = (if (self.dir == .row) self.area.x else self.area.y) + self.padding + self.cursor;
        self.cursor += len;
        const cross_start: i32 = (if (self.dir == .row) self.area.y else self.area.x) + self.padding;
        const cross_len: i32 = @max(0, (if (self.dir == .row) self.area.h else self.area.w) - 2 * self.padding);
        return if (self.dir == .row)
            .{ .x = start, .y = cross_start, .w = len, .h = cross_len }
        else
            .{ .x = cross_start, .y = start, .w = cross_len, .h = len };
    }

    /// Sequentially takes a fixed-size slot from the end (for right-aligned rows).
    pub fn takeEnd(self: *Linear, len: i32) Rect {
        const end = (if (self.dir == .row) self.area.x + self.area.w else self.area.y + self.area.h) - self.padding - self.fixed_total;
        if (self.flex_total > 0) self.fixed_total += self.spacing;
        self.flex_total += 1;
        self.fixed_total += len;
        const start = end - len - (if (self.flex_total > 1) @as(i32, 0) else 0);
        const cross_start: i32 = (if (self.dir == .row) self.area.y else self.area.x) + self.padding;
        const cross_len: i32 = @max(0, (if (self.dir == .row) self.area.h else self.area.w) - 2 * self.padding);
        _ = start;
        const s = end - len;
        return if (self.dir == .row)
            .{ .x = s, .y = cross_start, .w = len, .h = cross_len }
        else
            .{ .x = cross_start, .y = s, .w = cross_len, .h = len };
    }
};
