//! CPU and memory usage from /proc/stat and /proc/meminfo.
const std = @import("std");
const sys = @import("../sys.zig");

pub const CpuTimes = struct {
    idle: u64 = 0,
    total: u64 = 0,
};

/// Parses the first line of /proc/stat: "cpu  user nice system idle iowait irq softirq steal ...".
pub fn parseCpuStat(text: []const u8) ?CpuTimes {
    var lines = std.mem.splitScalar(u8, text, '\n');
    const line = lines.next() orelse return null;
    if (!std.mem.startsWith(u8, line, "cpu")) return null;
    var it = std.mem.tokenizeAny(u8, line[3..], " \t");
    var vals: [10]u64 = @splat(0);
    var n: usize = 0;
    while (it.next()) |tok| {
        if (n >= vals.len) break;
        vals[n] = std.fmt.parseInt(u64, tok, 10) catch return null;
        n += 1;
    }
    if (n < 4) return null;
    var total: u64 = 0;
    for (vals[0..n]) |v| total += v;
    return .{ .idle = vals[3] + (if (n > 4) vals[4] else 0), .total = total };
}

/// CPU usage percentage between two samples.
pub fn cpuPercent(prev: CpuTimes, cur: CpuTimes) u8 {
    if (cur.total <= prev.total) return 0;
    const dt = cur.total - prev.total;
    const di = if (cur.idle >= prev.idle) cur.idle - prev.idle else 0;
    const busy = if (dt > di) dt - di else 0;
    return @intCast(@min(100, (busy * 100 + dt / 2) / dt));
}

pub const Memory = struct {
    total_kb: u64 = 0,
    avail_kb: u64 = 0,

    pub fn usedPercent(self: Memory) u8 {
        if (self.total_kb == 0) return 0;
        const used = if (self.total_kb > self.avail_kb) self.total_kb - self.avail_kb else 0;
        return @intCast(@min(100, (used * 100 + self.total_kb / 2) / self.total_kb));
    }
};

fn memValue(line: []const u8) ?u64 {
    const colon = std.mem.indexOfScalar(u8, line, ':') orelse return null;
    var rest = std.mem.trim(u8, line[colon + 1 ..], " \t");
    if (std.mem.indexOfScalar(u8, rest, ' ')) |sp| rest = rest[0..sp];
    return std.fmt.parseInt(u64, rest, 10) catch null;
}

pub fn parseMeminfo(text: []const u8) Memory {
    var m = Memory{};
    var free_kb: u64 = 0;
    var lines = std.mem.splitScalar(u8, text, '\n');
    while (lines.next()) |line| {
        if (std.mem.startsWith(u8, line, "MemTotal:")) {
            m.total_kb = memValue(line) orelse 0;
        } else if (std.mem.startsWith(u8, line, "MemAvailable:")) {
            m.avail_kb = memValue(line) orelse 0;
        } else if (std.mem.startsWith(u8, line, "MemFree:")) {
            free_kb = memValue(line) orelse 0;
        }
    }
    if (m.avail_kb == 0) m.avail_kb = free_kb;
    return m;
}

pub const Sampler = struct {
    prev: ?CpuTimes = null,
    cpu: u8 = 0,
    mem: Memory = .{},

    pub fn sample(self: *Sampler, alloc: std.mem.Allocator) void {
        if (sys.readFile(alloc, "/proc/stat", 1 << 16)) |txt| {
            defer alloc.free(txt);
            if (parseCpuStat(txt)) |cur| {
                if (self.prev) |p| self.cpu = cpuPercent(p, cur);
                self.prev = cur;
            }
        } else |_| {}
        if (sys.readFile(alloc, "/proc/meminfo", 1 << 16)) |txt| {
            defer alloc.free(txt);
            self.mem = parseMeminfo(txt);
        } else |_| {}
    }
};
