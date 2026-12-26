//! Data sources for the System & Device Settings panel. Every reader degrades
//! gracefully when a tool or device is missing.
const std = @import("std");
const sys = @import("../sys.zig");

pub const max_items = 16;

pub const Item = struct {
    a: [96]u8 = @splat(0),
    a_len: usize = 0,
    b: [96]u8 = @splat(0),
    b_len: usize = 0,
    id: [64]u8 = @splat(0),
    id_len: usize = 0,
    flag: bool = false,

    pub fn setA(self: *Item, s: []const u8) void {
        const n = @min(s.len, self.a.len);
        @memcpy(self.a[0..n], s[0..n]);
        self.a_len = n;
    }
    pub fn setB(self: *Item, s: []const u8) void {
        const n = @min(s.len, self.b.len);
        @memcpy(self.b[0..n], s[0..n]);
        self.b_len = n;
    }
    pub fn setId(self: *Item, s: []const u8) void {
        const n = @min(s.len, self.id.len);
        @memcpy(self.id[0..n], s[0..n]);
        self.id_len = n;
    }
    pub fn textA(self: *const Item) []const u8 {
        return self.a[0..self.a_len];
    }
    pub fn textB(self: *const Item) []const u8 {
        return self.b[0..self.b_len];
    }
    pub fn ident(self: *const Item) []const u8 {
        return self.id[0..self.id_len];
    }
};

pub const List = struct {
    items: [max_items]Item = @splat(.{}),
    len: usize = 0,

    pub fn add(self: *List) ?*Item {
        if (self.len >= max_items) return null;
        self.items[self.len] = .{};
        self.len += 1;
        return &self.items[self.len - 1];
    }
    pub fn slice(self: *const List) []const Item {
        return self.items[0..self.len];
    }
};

fn trim(s: []const u8) []const u8 {
    return std.mem.trim(u8, s, " \t\r\n");
}

/// Network interfaces with IPv4 addresses, from `ip -4 -o addr` or /sys/class/net.
pub fn readInterfaces(alloc: std.mem.Allocator, out: *List) void {
    out.len = 0;
    if (sys.runCapture(alloc, &.{ "ip", "-4", "-o", "addr", "show" }, 1500)) |txt| {
        defer alloc.free(txt);
        var lines = std.mem.splitScalar(u8, txt, '\n');
        while (lines.next()) |line| {
            var it = std.mem.tokenizeAny(u8, line, " \t");
            _ = it.next() orelse continue; // index
            const name = it.next() orelse continue;
            var addr: []const u8 = "";
            while (it.next()) |tok| {
                if (std.mem.eql(u8, tok, "inet")) {
                    addr = it.next() orelse "";
                    break;
                }
            }
            if (std.mem.eql(u8, name, "lo")) continue;
            const item = out.add() orelse break;
            item.setA(name);
            item.setB(if (addr.len > 0) addr else "-");
        }
        if (out.len > 0) return;
    }
    const names = sys.listDir(alloc, "/sys/class/net") catch return;
    defer sys.freeList(alloc, names);
    for (names) |n| {
        if (std.mem.eql(u8, n, "lo")) continue;
        const item = out.add() orelse break;
        item.setA(n);
        var buf: [128]u8 = undefined;
        const p = std.fmt.bufPrint(&buf, "/sys/class/net/{s}/operstate", .{n}) catch "";
        var sb: [32]u8 = undefined;
        item.setB(operstateZh(sys.readSmall(p, &sb) orelse "unknown"));
    }
}

pub const Radio = enum { unknown, on, off, unavailable };

pub fn wifiRadio(alloc: std.mem.Allocator) Radio {
    const txt = sys.runCapture(alloc, &.{ "nmcli", "radio", "wifi" }, 1500) orelse return .unavailable;
    defer alloc.free(txt);
    const t = trim(txt);
    if (std.mem.startsWith(u8, t, "enabled")) return .on;
    if (std.mem.startsWith(u8, t, "disabled")) return .off;
    return .unknown;
}

/// `nmcli -t -f IN-USE,SSID,SIGNAL dev wifi list`
pub fn wifiNetworks(alloc: std.mem.Allocator, out: *List) void {
    out.len = 0;
    const txt = sys.runCapture(alloc, &.{ "nmcli", "-t", "-f", "IN-USE,SSID,SIGNAL", "dev", "wifi", "list" }, 4000) orelse return;
    defer alloc.free(txt);
    var lines = std.mem.splitScalar(u8, txt, '\n');
    while (lines.next()) |line| {
        if (line.len == 0) continue;
        var parts = std.mem.splitScalar(u8, line, ':');
        const inuse = parts.next() orelse continue;
        const ssid = parts.next() orelse continue;
        const signal = parts.next() orelse "";
        if (ssid.len == 0) continue;
        var dup = false;
        for (out.slice()) |*e| {
            if (std.mem.eql(u8, e.textA(), ssid)) dup = true;
        }
        if (dup) continue;
        const item = out.add() orelse break;
        item.setA(ssid);
        var b: [32]u8 = undefined;
        item.setB(std.fmt.bufPrint(&b, "{s}%", .{signal}) catch "");
        item.flag = std.mem.eql(u8, trim(inuse), "*");
    }
}

pub fn bluetoothState(alloc: std.mem.Allocator) Radio {
    const txt = sys.runCapture(alloc, &.{ "bluetoothctl", "show" }, 1500) orelse return .unavailable;
    defer alloc.free(txt);
    if (std.mem.indexOf(u8, txt, "Powered: yes") != null) return .on;
    if (std.mem.indexOf(u8, txt, "Powered: no") != null) return .off;
    if (std.mem.indexOf(u8, txt, "No default controller") != null) return .unavailable;
    return .unknown;
}

pub fn bluetoothDevices(alloc: std.mem.Allocator, out: *List) void {
    out.len = 0;
    const txt = sys.runCapture(alloc, &.{ "bluetoothctl", "devices" }, 1500) orelse return;
    defer alloc.free(txt);
    var lines = std.mem.splitScalar(u8, txt, '\n');
    while (lines.next()) |line| {
        if (!std.mem.startsWith(u8, line, "Device ")) continue;
        const rest = line[7..];
        const sp = std.mem.indexOfScalar(u8, rest, ' ') orelse continue;
        const item = out.add() orelse break;
        item.setId(rest[0..sp]);
        item.setA(trim(rest[sp + 1 ..]));
    }
}

pub const Sink = struct {
    item: Item = .{},
};

/// Parses `pactl list short sinks`: "id\tname\tdriver\tformat\tstate".
pub fn parseShortSinks(text: []const u8, out: *List) void {
    var lines = std.mem.splitScalar(u8, text, '\n');
    while (lines.next()) |line| {
        if (trim(line).len == 0) continue;
        var parts = std.mem.splitScalar(u8, line, '\t');
        const id = parts.next() orelse continue;
        const name = parts.next() orelse continue;
        const item = out.add() orelse break;
        item.setId(trim(id));
        item.setA(trim(name));
    }
}

/// Parses `wpctl status` Audio/Sinks section. Lines look like:
/// " │  *   48. Built-in Audio Analog Stereo  [vol: 0.50]"
pub fn parseWpctlSinks(text: []const u8, out: *List) void {
    var in_audio = false;
    var in_sinks = false;
    var lines = std.mem.splitScalar(u8, text, '\n');
    while (lines.next()) |raw| {
        const line = raw;
        if (std.mem.startsWith(u8, line, "Audio")) {
            in_audio = true;
            continue;
        }
        if (line.len > 0 and line[0] != ' ' and !std.mem.startsWith(u8, line, "Audio")) in_audio = false;
        if (!in_audio) continue;
        if (std.mem.indexOf(u8, line, "Sinks:") != null) {
            in_sinks = true;
            continue;
        }
        if (in_sinks and (std.mem.indexOf(u8, line, "Sources:") != null or std.mem.indexOf(u8, line, "Filters:") != null or std.mem.indexOf(u8, line, "Streams:") != null or std.mem.indexOf(u8, line, "Devices:") != null)) {
            in_sinks = false;
            continue;
        }
        if (!in_sinks) continue;
        // find "<id>. "
        var i: usize = 0;
        while (i < line.len and (line[i] < '0' or line[i] > '9')) : (i += 1) {}
        if (i >= line.len) continue;
        const is_default = std.mem.indexOfScalar(u8, line[0..i], '*') != null;
        var j = i;
        while (j < line.len and line[j] >= '0' and line[j] <= '9') : (j += 1) {}
        if (j >= line.len or line[j] != '.') continue;
        var name = trim(line[j + 1 ..]);
        if (std.mem.indexOf(u8, name, "[vol:")) |v| name = trim(name[0..v]);
        const item = out.add() orelse break;
        item.setId(line[i..j]);
        item.setA(name);
        item.flag = is_default;
    }
}

pub const AudioBackend = enum { none, wpctl, pactl };

pub fn readSinks(alloc: std.mem.Allocator, out: *List) AudioBackend {
    out.len = 0;
    if (sys.runCapture(alloc, &.{ "pactl", "list", "short", "sinks" }, 1500)) |txt| {
        defer alloc.free(txt);
        parseShortSinks(txt, out);
        if (out.len > 0) {
            if (sys.runCapture(alloc, &.{ "pactl", "get-default-sink" }, 1500)) |d| {
                defer alloc.free(d);
                const dn = trim(d);
                for (out.items[0..out.len]) |*it| it.flag = std.mem.eql(u8, it.textA(), dn);
            }
            return .pactl;
        }
    }
    if (sys.runCapture(alloc, &.{ "wpctl", "status" }, 1500)) |txt| {
        defer alloc.free(txt);
        parseWpctlSinks(txt, out);
        if (out.len > 0) return .wpctl;
    }
    return .none;
}

pub fn setDefaultSink(alloc: std.mem.Allocator, backend: AudioBackend, item: *const Item) void {
    switch (backend) {
        .pactl => {
            if (sys.runCapture(alloc, &.{ "pactl", "set-default-sink", item.textA() }, 1500)) |o| alloc.free(o);
        },
        .wpctl => {
            if (sys.runCapture(alloc, &.{ "wpctl", "set-default", item.ident() }, 1500)) |o| alloc.free(o);
        },
        .none => {},
    }
}

pub fn defaultSource(alloc: std.mem.Allocator, buf: []u8) []const u8 {
    if (sys.runCapture(alloc, &.{ "pactl", "get-default-source" }, 1500)) |d| {
        defer alloc.free(d);
        const t = trim(d);
        const n = @min(t.len, buf.len);
        @memcpy(buf[0..n], t[0..n]);
        return buf[0..n];
    }
    return "";
}

/// Keyboards and mice from /proc/bus/input/devices.
pub fn parseInputDevices(text: []const u8, out: *List) void {
    var name: []const u8 = "";
    var handlers: []const u8 = "";
    var lines = std.mem.splitScalar(u8, text, '\n');
    while (true) {
        const maybe = lines.next();
        const end = maybe == null;
        const line = maybe orelse "";
        if (end or line.len == 0) {
            if (name.len > 0 and handlers.len > 0) {
                const is_kbd = std.mem.indexOf(u8, handlers, "kbd") != null;
                const is_mouse = std.mem.indexOf(u8, handlers, "mouse") != null;
                if (is_kbd or is_mouse) {
                    if (out.add()) |item| {
                        item.setA(name);
                        item.setB(if (is_kbd and is_mouse) "键盘 + 鼠标" else if (is_kbd) "键盘" else "鼠标");
                    }
                }
            }
            name = "";
            handlers = "";
            if (end) break;
            continue;
        }
        if (std.mem.startsWith(u8, line, "N: Name=")) {
            name = std.mem.trim(u8, line[8..], "\"");
        } else if (std.mem.startsWith(u8, line, "H: Handlers=")) {
            handlers = line[12..];
        }
    }
}

pub fn readInputDevices(alloc: std.mem.Allocator, out: *List) void {
    out.len = 0;
    const txt = sys.readFile(alloc, "/proc/bus/input/devices", 1 << 18) catch return;
    defer alloc.free(txt);
    parseInputDevices(txt, out);
}

pub fn cpuModel(alloc: std.mem.Allocator, buf: []u8) []const u8 {
    const txt = sys.readFile(alloc, "/proc/cpuinfo", 1 << 18) catch return "未知";
    defer alloc.free(txt);
    var lines = std.mem.splitScalar(u8, txt, '\n');
    while (lines.next()) |line| {
        if (std.mem.startsWith(u8, line, "model name") or std.mem.startsWith(u8, line, "Model")) {
            const colon = std.mem.indexOfScalar(u8, line, ':') orelse continue;
            const t = trim(line[colon + 1 ..]);
            const n = @min(t.len, buf.len);
            @memcpy(buf[0..n], t[0..n]);
            return buf[0..n];
        }
    }
    return "未知";
}

fn copyInto(buf: []u8, s: []const u8) []const u8 {
    const n = @min(s.len, buf.len);
    @memcpy(buf[0..n], s[0..n]);
    return buf[0..n];
}

/// GPU name from DRM driver names, falling back to lspci.
pub fn gpuName(alloc: std.mem.Allocator, buf: []u8) []const u8 {
    const names = sys.listDir(alloc, "/sys/class/drm") catch &[_][]u8{};
    defer sys.freeList(alloc, @constCast(names));
    for (names) |n| {
        if (!std.mem.startsWith(u8, n, "card") or std.mem.indexOfScalar(u8, n, '-') != null) continue;
        var p: [128]u8 = undefined;
        const up = std.fmt.bufPrint(&p, "/sys/class/drm/{s}/device/uevent", .{n}) catch continue;
        const txt = sys.readFile(alloc, up, 4096) catch continue;
        defer alloc.free(txt);
        var lines = std.mem.splitScalar(u8, txt, '\n');
        while (lines.next()) |line| {
            if (std.mem.startsWith(u8, line, "DRIVER=")) return copyInto(buf, line[7..]);
        }
    }
    if (sys.runCapture(alloc, &.{"lspci"}, 1500)) |txt| {
        defer alloc.free(txt);
        var lines = std.mem.splitScalar(u8, txt, '\n');
        while (lines.next()) |line| {
            if (std.mem.indexOf(u8, line, "VGA") != null or std.mem.indexOf(u8, line, "Display") != null or std.mem.indexOf(u8, line, "3D controller") != null) {
                const colon = std.mem.lastIndexOfScalar(u8, line, ':') orelse continue;
                return copyInto(buf, trim(line[colon + 1 ..]));
            }
        }
    }
    return "未知";
}

/// statfs via libc.
const Statvfs = extern struct {
    bsize: c_ulong,
    frsize: c_ulong,
    blocks: u64,
    bfree: u64,
    bavail: u64,
    files: u64,
    ffree: u64,
    favail: u64,
    fsid: c_ulong,
    flag: c_ulong,
    namemax: c_ulong,
    spare: [6]c_int,
};
extern "c" fn statvfs(path: [*:0]const u8, buf: *Statvfs) c_int;

pub const Disk = struct { total_kb: u64 = 0, used_kb: u64 = 0 };

pub fn diskRoot() Disk {
    var st: Statvfs = undefined;
    if (statvfs("/", &st) != 0) return .{};
    const unit: u64 = if (st.frsize > 0) st.frsize else st.bsize;
    const total = st.blocks * unit / 1024;
    const free = st.bfree * unit / 1024;
    return .{ .total_kb = total, .used_kb = if (total > free) total - free else 0 };
}

extern "c" fn uname(buf: *Utsname) c_int;
const Utsname = extern struct {
    sysname: [65]u8,
    nodename: [65]u8,
    release: [65]u8,
    version: [65]u8,
    machine: [65]u8,
    domainname: [65]u8,
};

pub fn kernelRelease(buf: []u8) []const u8 {
    var u: Utsname = undefined;
    if (uname(&u) != 0) return "未知";
    return copyInto(buf, std.mem.sliceTo(&u.release, 0));
}

pub fn uptimeSeconds(alloc: std.mem.Allocator) u64 {
    const txt = sys.readFile(alloc, "/proc/uptime", 128) catch return 0;
    defer alloc.free(txt);
    var it = std.mem.tokenizeAny(u8, txt, " \t\n");
    const first = it.next() orelse return 0;
    const f = std.fmt.parseFloat(f64, first) catch return 0;
    return @intFromFloat(@max(0, f));
}

/// Translates /sys/class/net operstate values for display.
pub fn operstateZh(s: []const u8) []const u8 {
    const t = trim(s);
    if (std.mem.eql(u8, t, "up")) return "已连接";
    if (std.mem.eql(u8, t, "down")) return "未连接";
    if (std.mem.eql(u8, t, "dormant")) return "待机";
    if (std.mem.eql(u8, t, "unknown")) return "未知";
    return t;
}

test "operstate translated to Chinese" {
    try std.testing.expectEqualStrings("已连接", operstateZh("up"));
    try std.testing.expectEqualStrings("未连接", operstateZh("down"));
}
