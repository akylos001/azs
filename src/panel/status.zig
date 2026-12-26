//! System status readers: clock, battery, network, volume, brightness,
//! power profile and workspaces. All readers are non-root and degrade
//! gracefully when a source is unavailable.
const std = @import("std");
const sys = @import("../sys.zig");

pub const Battery = struct {
    present: bool = false,
    percent: u8 = 0,
    charging: bool = false,
    full: bool = false,
};

pub const Network = struct {
    pub const Kind = enum { offline, ethernet, wifi, other };
    kind: Kind = .offline,
    name: [32]u8 = @splat(0),
    name_len: usize = 0,

    pub fn iface(self: *const Network) []const u8 {
        return self.name[0..self.name_len];
    }
};

pub const Volume = struct {
    available: bool = false,
    percent: u16 = 0,
    muted: bool = false,
    backend: []const u8 = "none",
};

pub const Brightness = struct {
    available: bool = false,
    percent: u8 = 0,
    device: [64]u8 = @splat(0),
    device_len: usize = 0,
};

fn joinPath(buf: []u8, parts: []const []const u8) ?[]const u8 {
    var len: usize = 0;
    for (parts, 0..) |p, i| {
        if (i > 0) {
            if (len >= buf.len) return null;
            buf[len] = '/';
            len += 1;
        }
        if (len + p.len > buf.len) return null;
        @memcpy(buf[len..][0..p.len], p);
        len += p.len;
    }
    return buf[0..len];
}

/// Parses an integer from sysfs content.
pub fn parseInt(text: []const u8) ?i64 {
    return std.fmt.parseInt(i64, std.mem.trim(u8, text, " \t\r\n"), 10) catch null;
}

/// Reads battery info from <root>/sys/class/power_supply.
pub fn readBattery(alloc: std.mem.Allocator, root: []const u8) Battery {
    var b = Battery{};
    var pbuf: [512]u8 = undefined;
    const base = joinPath(&pbuf, &.{ root, "sys/class/power_supply" }) orelse return b;
    const names = sys.listDir(alloc, base) catch return b;
    defer sys.freeList(alloc, names);
    var base_copy: [512]u8 = undefined;
    @memcpy(base_copy[0..base.len], base);
    const base_s = base_copy[0..base.len];
    for (names) |n| {
        var tbuf: [16]u8 = undefined;
        var fbuf: [700]u8 = undefined;
        const tpath = joinPath(&fbuf, &.{ base_s, n, "type" }) orelse continue;
        const typ = sys.readSmall(tpath, &tbuf) orelse continue;
        if (!std.mem.eql(u8, typ, "Battery")) continue;
        var cbuf: [16]u8 = undefined;
        const cpath = joinPath(&fbuf, &.{ base_s, n, "capacity" }) orelse continue;
        if (sys.readSmall(cpath, &cbuf)) |cap| {
            if (parseInt(cap)) |v| {
                b.present = true;
                b.percent = @intCast(std.math.clamp(v, 0, 100));
            }
        } else {
            // Some batteries expose energy_now/energy_full instead.
            var nbuf: [24]u8 = undefined;
            var fbuf2: [24]u8 = undefined;
            const np = joinPath(&fbuf, &.{ base_s, n, "energy_now" }) orelse continue;
            const enow = if (sys.readSmall(np, &nbuf)) |s| parseInt(s) else null;
            var fbuf3: [700]u8 = undefined;
            const fp = joinPath(&fbuf3, &.{ base_s, n, "energy_full" }) orelse continue;
            const full = if (sys.readSmall(fp, &fbuf2)) |s| parseInt(s) else null;
            if (enow != null and full != null and full.? > 0) {
                b.present = true;
                b.percent = @intCast(std.math.clamp(@divTrunc(enow.? * 100, full.?), 0, 100));
            }
        }
        if (!b.present) continue;
        var sbuf: [24]u8 = undefined;
        var fbuf4: [700]u8 = undefined;
        const sp = joinPath(&fbuf4, &.{ base_s, n, "status" }) orelse continue;
        if (sys.readSmall(sp, &sbuf)) |st| {
            b.charging = std.mem.eql(u8, st, "Charging");
            b.full = std.mem.eql(u8, st, "Full");
        }
        return b;
    }
    return b;
}

/// Reads network state from <root>/sys/class/net.
pub fn readNetwork(alloc: std.mem.Allocator, root: []const u8) Network {
    var net = Network{};
    var pbuf: [512]u8 = undefined;
    const base = joinPath(&pbuf, &.{ root, "sys/class/net" }) orelse return net;
    var base_copy: [512]u8 = undefined;
    @memcpy(base_copy[0..base.len], base);
    const base_s = base_copy[0..base.len];
    const names = sys.listDir(alloc, base_s) catch return net;
    defer sys.freeList(alloc, names);
    var best: Network.Kind = .offline;
    for (names) |n| {
        if (std.mem.eql(u8, n, "lo")) continue;
        var sbuf: [24]u8 = undefined;
        var fbuf: [700]u8 = undefined;
        const sp = joinPath(&fbuf, &.{ base_s, n, "operstate" }) orelse continue;
        const st = sys.readSmall(sp, &sbuf) orelse continue;
        if (!std.mem.eql(u8, st, "up")) continue;
        var fbuf2: [700]u8 = undefined;
        const wp = joinPath(&fbuf2, &.{ base_s, n, "wireless" }) orelse continue;
        var fbuf3: [700]u8 = undefined;
        const pp = joinPath(&fbuf3, &.{ base_s, n, "phy80211" }) orelse continue;
        const is_wifi = sys.exists(wp) or sys.exists(pp) or std.mem.startsWith(u8, n, "wl");
        const kind: Network.Kind = if (is_wifi) .wifi else if (std.mem.startsWith(u8, n, "en") or std.mem.startsWith(u8, n, "eth")) .ethernet else .other;
        const better = switch (kind) {
            .ethernet => true,
            .wifi => best != .ethernet,
            .other => best == .offline,
            .offline => false,
        };
        if (better) {
            best = kind;
            net.kind = kind;
            const l = @min(n.len, net.name.len);
            @memcpy(net.name[0..l], n[0..l]);
            net.name_len = l;
        }
    }
    return net;
}

/// Parses `wpctl get-volume @DEFAULT_AUDIO_SINK@` output: "Volume: 0.45" or "Volume: 0.45 [MUTED]".
pub fn parseWpctl(text: []const u8) ?Volume {
    const idx = std.mem.indexOf(u8, text, "Volume:") orelse return null;
    var rest = std.mem.trim(u8, text[idx + "Volume:".len ..], " \t\r\n");
    const muted = std.mem.indexOf(u8, rest, "MUTED") != null;
    if (std.mem.indexOfScalar(u8, rest, ' ')) |sp| rest = rest[0..sp];
    const v = std.fmt.parseFloat(f64, rest) catch return null;
    return .{ .available = true, .percent = @intFromFloat(@round(std.math.clamp(v, 0, 2) * 100)), .muted = muted, .backend = "wpctl" };
}

/// Parses `pactl get-sink-volume` output containing e.g. "/ 45% /".
pub fn parsePactl(text: []const u8) ?Volume {
    const pct = std.mem.indexOfScalar(u8, text, '%') orelse return null;
    var start = pct;
    while (start > 0 and std.ascii.isDigit(text[start - 1])) start -= 1;
    if (start == pct) return null;
    const v = std.fmt.parseInt(u16, text[start..pct], 10) catch return null;
    return .{ .available = true, .percent = v, .muted = false, .backend = "pactl" };
}

/// Parses `amixer get Master` output: "[45%] ... [on]" / "[off]".
pub fn parseAmixer(text: []const u8) ?Volume {
    var v = parsePactl(text) orelse return null;
    v.backend = "amixer";
    v.muted = std.mem.indexOf(u8, text, "[off]") != null;
    return v;
}

pub fn readVolume(alloc: std.mem.Allocator) Volume {
    if (sys.runCapture(alloc, &.{ "wpctl", "get-volume", "@DEFAULT_AUDIO_SINK@" }, 1500)) |out| {
        defer alloc.free(out);
        if (parseWpctl(out)) |v| return v;
    }
    if (sys.runCapture(alloc, &.{ "pactl", "get-sink-volume", "@DEFAULT_SINK@" }, 1500)) |out| {
        defer alloc.free(out);
        if (parsePactl(out)) |v| {
            var vol = v;
            if (sys.runCapture(alloc, &.{ "pactl", "get-sink-mute", "@DEFAULT_SINK@" }, 1500)) |m| {
                defer alloc.free(m);
                vol.muted = std.mem.indexOf(u8, m, "yes") != null;
            }
            return vol;
        }
    }
    if (sys.runCapture(alloc, &.{ "amixer", "get", "Master" }, 1500)) |out| {
        defer alloc.free(out);
        if (parseAmixer(out)) |v| return v;
    }
    return .{};
}

pub fn readBrightness(alloc: std.mem.Allocator, root: []const u8) Brightness {
    var b = Brightness{};
    var pbuf: [512]u8 = undefined;
    const base = joinPath(&pbuf, &.{ root, "sys/class/backlight" }) orelse return b;
    var base_copy: [512]u8 = undefined;
    @memcpy(base_copy[0..base.len], base);
    const base_s = base_copy[0..base.len];
    const names = sys.listDir(alloc, base_s) catch return b;
    defer sys.freeList(alloc, names);
    for (names) |n| {
        var fbuf: [700]u8 = undefined;
        var v1: [24]u8 = undefined;
        var v2: [24]u8 = undefined;
        const bp = joinPath(&fbuf, &.{ base_s, n, "brightness" }) orelse continue;
        const cur = if (sys.readSmall(bp, &v1)) |s| parseInt(s) else null;
        var fbuf2: [700]u8 = undefined;
        var mp = joinPath(&fbuf2, &.{ base_s, n, "max_brightness" }) orelse continue;
        _ = &mp;
        const max = if (sys.readSmall(mp, &v2)) |s| parseInt(s) else null;
        if (cur != null and max != null and max.? > 0) {
            b.available = true;
            b.percent = @intCast(std.math.clamp(@divTrunc(cur.? * 100, max.?), 0, 100));
            const l = @min(n.len, b.device.len);
            @memcpy(b.device[0..l], n[0..l]);
            b.device_len = l;
            return b;
        }
    }
    return b;
}

/// Reads the ACPI platform profile (power mode), e.g. "balanced".
pub fn readPowerProfile(root: []const u8, buf: []u8) ?[]const u8 {
    var pbuf: [512]u8 = undefined;
    const p = joinPath(&pbuf, &.{ root, "sys/firmware/acpi/platform_profile" }) orelse return null;
    return sys.readSmall(p, buf);
}

pub const Clock = struct {
    hour: u8,
    minute: u8,
    second: u8,
    year: i32,
    month: u8,
    day: u8,
    weekday: u8,
};

pub fn now() Clock {
    const tm = sys.nowLocal();
    return .{
        .hour = @intCast(tm.hour),
        .minute = @intCast(tm.min),
        .second = @intCast(tm.sec),
        .year = tm.year + 1900,
        .month = @intCast(tm.mon + 1),
        .day = @intCast(tm.mday),
        .weekday = @intCast(tm.wday),
    };
}

const weekdays_zh = [_][]const u8{ "周日", "周一", "周二", "周三", "周四", "周五", "周六" };

pub fn formatClock(buf: []u8, clk: Clock, seconds: bool, h24: bool, cjk: bool) []const u8 {
    var hour = clk.hour;
    var suffix: []const u8 = "";
    if (!h24) {
        suffix = if (hour < 12) " AM" else " PM";
        hour = hour % 12;
        if (hour == 0) hour = 12;
    }
    const wd = clk.weekday % 7;
    if (seconds) {
        if (cjk) return std.fmt.bufPrint(buf, "{d:0>2}-{d:0>2} {s} {d:0>2}:{d:0>2}:{d:0>2}{s}", .{ clk.month, clk.day, weekdays_zh[wd], hour, clk.minute, clk.second, suffix }) catch "";
        return std.fmt.bufPrint(buf, "{d:0>2}-{d:0>2} {d:0>2}:{d:0>2}:{d:0>2}{s}", .{ clk.month, clk.day, hour, clk.minute, clk.second, suffix }) catch "";
    }
    if (cjk) return std.fmt.bufPrint(buf, "{d:0>2}-{d:0>2} {s} {d:0>2}:{d:0>2}{s}", .{ clk.month, clk.day, weekdays_zh[wd], hour, clk.minute, suffix }) catch "";
    return std.fmt.bufPrint(buf, "{d:0>2}-{d:0>2} {d:0>2}:{d:0>2}{s}", .{ clk.month, clk.day, hour, clk.minute, suffix }) catch "";
}

pub const Workspaces = struct {
    count: u8 = 1,
    active: u8 = 1, // 1-based index
    known: bool = false,
};

/// Parses niri IPC JSON (`{"Ok":{"Workspaces":[...]}}`). Workspaces are
/// counted per output; the focused one gives the active index.
pub fn parseNiriWorkspaces(json: []const u8) ?Workspaces {
    if (std.mem.indexOf(u8, json, "\"Workspaces\"") == null) return null;
    var ws = Workspaces{ .count = 0, .active = 1, .known = true };
    var pos: usize = 0;
    var idx: u8 = 0;
    // Each workspace object contains "idx":N and "is_focused":bool.
    while (std.mem.indexOfPos(u8, json, pos, "\"idx\":")) |p| {
        const next_obj = std.mem.indexOfPos(u8, json, p + 6, "\"idx\":") orelse json.len;
        idx += 1;
        ws.count += 1;
        const seg = json[p..next_obj];
        if (std.mem.indexOf(u8, seg, "\"is_focused\":true") != null or std.mem.indexOf(u8, seg, "\"is_active\":true") != null) {
            const num_start = p + 6;
            var e = num_start;
            while (e < json.len and std.ascii.isDigit(json[e])) e += 1;
            const v = std.fmt.parseInt(u8, json[num_start..e], 10) catch idx;
            ws.active = if (v == 0) idx else v;
        }
        pos = next_obj;
    }
    if (ws.count == 0) return null;
    return ws;
}

/// Queries niri over its IPC socket ($NIRI_SOCKET) if available.
pub fn readNiriWorkspaces(alloc: std.mem.Allocator) ?Workspaces {
    const sock_path = sys.getenv("NIRI_SOCKET") orelse return null;
    const fd = sys.c.socket(1, 1 | 0o2000000, 0); // AF_UNIX, SOCK_STREAM | SOCK_CLOEXEC
    if (fd < 0) return null;
    defer _ = sys.c.close(fd);
    const SockAddrUn = extern struct { family: u16, path: [108]u8 };
    var addr = SockAddrUn{ .family = 1, .path = @splat(0) };
    if (sock_path.len >= 108) return null;
    @memcpy(addr.path[0..sock_path.len], sock_path);
    if (sys.c.connect(fd, &addr, @sizeOf(SockAddrUn)) != 0) return null;
    const req = "\"Workspaces\"\n";
    if (sys.c.write(fd, req.ptr, req.len) < 0) return null;
    var out: std.ArrayList(u8) = .empty;
    defer out.deinit(alloc);
    var chunk: [8192]u8 = undefined;
    while (true) {
        var pfd = [_]sys.PollFd{.{ .fd = fd, .events = sys.POLLIN, .revents = 0 }};
        if (sys.c.poll(&pfd, 1, 500) <= 0) break;
        const n = sys.c.read(fd, &chunk, chunk.len);
        if (n <= 0) break;
        out.appendSlice(alloc, chunk[0..@intCast(n)]) catch break;
        if (std.mem.indexOfScalar(u8, out.items, '\n') != null) break;
        if (out.items.len > 1 << 20) break;
    }
    return parseNiriWorkspaces(out.items);
}
