//! Launching applications from desktop entries without invoking a shell,
//! so desktop file contents can never be interpreted as shell syntax.
const std = @import("std");
const sys = @import("../sys.zig");
const desktop = @import("desktop.zig");

fn findTerminal(alloc: std.mem.Allocator, configured: []const u8) ?[]const u8 {
    if (configured.len > 0) return alloc.dupe(u8, configured) catch null;
    if (sys.getenv("TERMINAL")) |t| return alloc.dupe(u8, t) catch null;
    const candidates = [_][]const u8{ "kitty", "foot", "alacritty", "ghostty", "wezterm" };
    const path = sys.getenv("PATH") orelse "/usr/local/bin:/usr/bin:/bin";
    for (candidates) |cand| {
        var it = std.mem.splitScalar(u8, path, ':');
        while (it.next()) |dir| {
            if (dir.len == 0) continue;
            const full = std.fmt.allocPrint(alloc, "{s}/{s}", .{ dir, cand }) catch continue;
            defer alloc.free(full);
            if (sys.exists(full)) return alloc.dupe(u8, cand) catch null;
        }
    }
    return null;
}

/// Builds the argv used to launch `app` (exposed for tests).
pub fn buildArgv(alloc: std.mem.Allocator, app: *const desktop.App, terminal_cfg: []const u8) ![][:0]u8 {
    const args = try desktop.parseExec(alloc, app.exec, app);
    if (!app.terminal) return args;
    defer desktop.freeArgs(alloc, args);
    const term = findTerminal(alloc, terminal_cfg) orelse return error.NoTerminal;
    defer alloc.free(term);
    var out: std.ArrayList([:0]u8) = .empty;
    errdefer {
        for (out.items) |a| alloc.free(a);
        out.deinit(alloc);
    }
    try out.append(alloc, try alloc.dupeSentinel(u8, term, 0));
    try out.append(alloc, try alloc.dupeSentinel(u8, "-e", 0));
    for (args) |a| try out.append(alloc, try alloc.dupeSentinel(u8, a, 0));
    return out.toOwnedSlice(alloc);
}

pub fn launch(alloc: std.mem.Allocator, app: *const desktop.App, terminal_cfg: []const u8) !void {
    const argv = try buildArgv(alloc, app, terminal_cfg);
    defer desktop.freeArgs(alloc, argv);
    if (argv.len == 0) return error.EmptyCommand;
    // `Path=` is the working directory of the launched app only. Restore our own
    // directory afterwards so later launches are not affected.
    var restore: ?[*:0]u8 = null;
    if (app.path.len > 0) {
        const pz = try alloc.dupeSentinel(u8, app.path, 0);
        defer alloc.free(pz);
        restore = sys.c.get_current_dir_name();
        if (sys.c.chdir(pz.ptr) != 0) {
            if (restore) |r| sys.c.free(r);
            restore = null;
        }
    }
    defer if (restore) |r| {
        _ = sys.c.chdir(r);
        sys.c.free(r);
    };
    try sys.spawnDetached(argv);
}

/// Runs a free-form command typed in the launcher (split on spaces, no shell).
pub fn launchCommand(alloc: std.mem.Allocator, cmdline: []const u8) !void {
    const args = try desktop.parseExec(alloc, cmdline, null);
    defer desktop.freeArgs(alloc, args);
    if (args.len == 0) return error.EmptyCommand;
    try sys.spawnDetached(args);
}

/// Opens a modern Wayland terminal (configured terminal, $TERMINAL, or
/// kitty / foot / alacritty / ghostty / wezterm). Never falls back to legacy terminals.
pub fn launchTerminal(alloc: std.mem.Allocator, terminal_cfg: []const u8) !void {
    const term = findTerminal(alloc, terminal_cfg) orelse return error.NoTerminal;
    defer alloc.free(term);
    const t = try alloc.dupeSentinel(u8, term, 0);
    defer alloc.free(t);
    try sys.spawnDetached(&.{t});
}

/// Candidate list, exposed for tests.
pub const terminal_candidates = [_][]const u8{ "kitty", "foot", "alacritty", "ghostty", "wezterm" };
