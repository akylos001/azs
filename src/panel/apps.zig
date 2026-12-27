//! Open applications shown on the left of the status bar.
//!
//! AZC has no window-list protocol, so open apps are found from /proc: a
//! process counts when it has WAYLAND_DISPLAY in its environment (it is a
//! client of this session) and its program name matches the Exec binary or
//! desktop id of an installed application.
const std = @import("std");
const sys = @import("../sys.zig");
const desktop = @import("../launcher/desktop.zig");

pub const max_open: usize = 24;

pub const OpenApps = struct {
    /// Indices into the shell's app list, in launch (pid) order.
    items: [max_open]usize = @splat(0),
    len: usize = 0,

    pub fn slice(self: *const OpenApps) []const usize {
        return self.items[0..self.len];
    }

    pub fn contains(self: *const OpenApps, idx: usize) bool {
        for (self.slice()) |i| if (i == idx) return true;
        return false;
    }

    pub fn add(self: *OpenApps, idx: usize) void {
        if (self.len >= max_open or self.contains(idx)) return;
        self.items[self.len] = idx;
        self.len += 1;
    }

    pub fn eql(a: *const OpenApps, b: *const OpenApps) bool {
        return std.mem.eql(usize, a.slice(), b.slice());
    }
};

pub fn baseName(p: []const u8) []const u8 {
    if (std.mem.lastIndexOfScalar(u8, p, '/')) |i| return p[i + 1 ..];
    return p;
}

/// Program name of a desktop entry's Exec line (skips env prefixes and field codes).
pub fn execProgram(exec: []const u8) []const u8 {
    var it = std.mem.tokenizeAny(u8, exec, " \t\"'");
    var skip_env = false;
    while (it.next()) |tok| {
        if (skip_env and std.mem.indexOfScalar(u8, tok, '=') != null) continue;
        skip_env = false;
        const b = baseName(tok);
        if (std.mem.eql(u8, b, "env")) {
            skip_env = true;
            continue;
        }
        if (tok.len > 0 and tok[0] == '%') continue;
        return b;
    }
    return "";
}

fn stripDesktop(id: []const u8) []const u8 {
    if (std.mem.endsWith(u8, id, ".desktop")) return id[0 .. id.len - ".desktop".len];
    return id;
}

/// True when a process program name belongs to the application.
pub fn matches(app: *const desktop.App, proc_name: []const u8) bool {
    if (proc_name.len == 0) return false;
    const prog = execProgram(app.exec);
    if (prog.len > 0 and std.ascii.eqlIgnoreCase(prog, proc_name)) return true;
    const id = stripDesktop(baseName(app.id));
    if (id.len > 0 and std.ascii.eqlIgnoreCase(id, proc_name)) return true;
    if (std.mem.lastIndexOfScalar(u8, id, '.')) |d| {
        if (std.ascii.eqlIgnoreCase(id[d + 1 ..], proc_name)) return true;
    }
    return false;
}

fn isPid(name: []const u8) bool {
    if (name.len == 0) return false;
    for (name) |ch| if (!std.ascii.isDigit(ch)) return false;
    return true;
}

/// True when a NUL-separated environ block has WAYLAND_DISPLAY (matching ours if known).
pub fn environHasWayland(env: []const u8, display: ?[]const u8) bool {
    var it = std.mem.splitScalar(u8, env, 0);
    while (it.next()) |kv| {
        if (std.mem.startsWith(u8, kv, "WAYLAND_DISPLAY=")) {
            const v = kv["WAYLAND_DISPLAY=".len..];
            if (v.len == 0) return false;
            if (display) |d| {
                if (d.len == 0) return true;
                return std.mem.eql(u8, v, d) or std.mem.eql(u8, baseName(v), baseName(d));
            }
            return true;
        }
    }
    return false;
}

const Proc = struct { pid: u32, app: usize };

fn lessProc(_: void, a: Proc, b: Proc) bool {
    return a.pid < b.pid;
}

/// Scans /proc for running applications. apps is the shell's desktop list.
pub fn scan(alloc: std.mem.Allocator, apps: []const desktop.App) OpenApps {
    var out = OpenApps{};
    const display = sys.getenv("WAYLAND_DISPLAY");
    const names = sys.listDir(alloc, "/proc") catch return out;
    defer sys.freeList(alloc, names);
    var found: std.ArrayList(Proc) = .empty;
    defer found.deinit(alloc);
    const self_pid: u32 = @intCast(std.os.linux.getpid());
    for (names) |n| {
        if (!isPid(n)) continue;
        const pid = std.fmt.parseInt(u32, n, 10) catch continue;
        if (pid == self_pid) continue;
        var pbuf: [64]u8 = undefined;
        const env = sys.readFile(alloc, std.fmt.bufPrint(&pbuf, "/proc/{d}/environ", .{pid}) catch continue, 64 * 1024) catch continue;
        defer alloc.free(env);
        if (!environHasWayland(env, display)) continue;
        const cmd = sys.readFile(alloc, std.fmt.bufPrint(&pbuf, "/proc/{d}/cmdline", .{pid}) catch continue, 8192) catch continue;
        defer alloc.free(cmd);
        if (cmd.len == 0) continue;
        const argv0 = std.mem.sliceTo(cmd, 0);
        const prog = baseName(argv0);
        if (prog.len == 0) continue;
        // Renderer/helper processes of Chromium/Electron apps carry --type=.
        if (std.mem.indexOf(u8, cmd, "--type=") != null) continue;
        for (apps, 0..) |*app, i| {
            if (app.exec.len == 0) continue; // built-in settings entry
            if (matches(app, prog)) {
                found.append(alloc, .{ .pid = pid, .app = i }) catch {};
                break;
            }
        }
    }
    std.mem.sort(Proc, found.items, {}, lessProc);
    for (found.items) |p| out.add(p.app);
    return out;
}

test "open apps: exec program parsing" {
    try std.testing.expectEqualStrings("kitty", execProgram("kitty"));
    try std.testing.expectEqualStrings("firefox", execProgram("/usr/bin/firefox %u"));
    try std.testing.expectEqualStrings("code", execProgram("env BAMF=1 code --new-window %F"));
    try std.testing.expectEqualStrings("", execProgram(""));
}

test "open apps: matching and dedupe" {
    const app = desktop.App{
        .id = @constCast("org.gnome.Nautilus.desktop"),
        .name = @constCast("files"),
        .generic_name = @constCast(""),
        .comment = @constCast(""),
        .exec = @constCast("nautilus --new-window %U"),
        .icon = @constCast(""),
        .categories = @constCast(""),
        .path = @constCast(""),
        .file = @constCast(""),
    };
    try std.testing.expect(matches(&app, "nautilus"));
    try std.testing.expect(matches(&app, "Nautilus"));
    try std.testing.expect(!matches(&app, "kitty"));
    var o = OpenApps{};
    o.add(3);
    o.add(3);
    o.add(1);
    try std.testing.expectEqual(@as(usize, 2), o.len);
    try std.testing.expectEqual(@as(usize, 3), o.slice()[0]);
}

test "open apps: wayland environment detection" {
    try std.testing.expect(environHasWayland("HOME=/home/a\x00WAYLAND_DISPLAY=wayland-1\x00", "wayland-1"));
    try std.testing.expect(!environHasWayland("HOME=/home/a\x00", null));
    try std.testing.expect(!environHasWayland("WAYLAND_DISPLAY=wayland-2\x00", "wayland-1"));
}
