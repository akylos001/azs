//! AZS configuration loaded from ~/.config/azs/config (key = value lines).
const std = @import("std");
const sys = @import("../sys.zig");
const theme_mod = @import("../theme/theme.zig");
const color = @import("../ui/color.zig");

pub const Config = struct {
    theme: theme_mod.Mode = .dark,
    accent: ?color.Color = null,
    font_family: [64]u8 = @splat(0),
    font_family_len: usize = 0,
    font_size: u32 = 14,
    bar_height: i32 = 34,
    corner_radius: i32 = 12,
    show_seconds: bool = false,
    clock_24h: bool = true,
    wallpaper: bool = true,
    workspace_count: u8 = 5,
    terminal: [64]u8 = @splat(0),
    terminal_len: usize = 0,
    launcher_width: i32 = 560,
    notification_timeout_ms: i64 = 6000,

    pub fn fontFamily(self: *const Config) []const u8 {
        if (self.font_family_len == 0) return "sans-serif";
        return self.font_family[0..self.font_family_len];
    }

    pub fn terminalCmd(self: *const Config) []const u8 {
        if (self.terminal_len == 0) return "";
        return self.terminal[0..self.terminal_len];
    }

    fn setFontFamily(self: *Config, s: []const u8) void {
        const n = @min(s.len, self.font_family.len);
        @memcpy(self.font_family[0..n], s[0..n]);
        self.font_family_len = n;
    }

    fn setTerminal(self: *Config, s: []const u8) void {
        const n = @min(s.len, self.terminal.len);
        @memcpy(self.terminal[0..n], s[0..n]);
        self.terminal_len = n;
    }

    pub fn clampValues(self: *Config) void {
        self.font_size = std.math.clamp(self.font_size, 8, 40);
        self.bar_height = std.math.clamp(self.bar_height, 20, 96);
        self.corner_radius = std.math.clamp(self.corner_radius, 0, 32);
        self.workspace_count = std.math.clamp(self.workspace_count, 1, 10);
        self.launcher_width = std.math.clamp(self.launcher_width, 320, 1200);
    }
};

pub const ParseReport = struct {
    unknown_keys: usize = 0,
    bad_values: usize = 0,
};

fn parseBool(v: []const u8) ?bool {
    if (std.ascii.eqlIgnoreCase(v, "true") or std.mem.eql(u8, v, "1") or std.ascii.eqlIgnoreCase(v, "yes") or std.ascii.eqlIgnoreCase(v, "on")) return true;
    if (std.ascii.eqlIgnoreCase(v, "false") or std.mem.eql(u8, v, "0") or std.ascii.eqlIgnoreCase(v, "no") or std.ascii.eqlIgnoreCase(v, "off")) return false;
    return null;
}

/// Parses config text. Unknown keys and invalid values are counted and ignored.
pub fn parse(text: []const u8, cfg: *Config) ParseReport {
    var rep = ParseReport{};
    var lines = std.mem.splitScalar(u8, text, '\n');
    while (lines.next()) |raw| {
        var line = std.mem.trim(u8, raw, " \t\r");
        if (line.len == 0 or line[0] == '#' or line[0] == ';') continue;
        if (line[0] == '[') continue; // section headers are accepted and ignored
        const eq = std.mem.indexOfScalar(u8, line, '=') orelse {
            rep.bad_values += 1;
            continue;
        };
        const key = std.mem.trim(u8, line[0..eq], " \t");
        var val = std.mem.trim(u8, line[eq + 1 ..], " \t");
        if (val.len >= 2 and ((val[0] == '"' and val[val.len - 1] == '"') or (val[0] == '\'' and val[val.len - 1] == '\''))) {
            val = val[1 .. val.len - 1];
        }
        line = line;
        if (std.mem.eql(u8, key, "theme")) {
            if (theme_mod.Mode.parse(val)) |m| cfg.theme = m else rep.bad_values += 1;
        } else if (std.mem.eql(u8, key, "accent")) {
            if (color.parse(val)) |a| cfg.accent = a else rep.bad_values += 1;
        } else if (std.mem.eql(u8, key, "font_family") or std.mem.eql(u8, key, "font")) {
            cfg.setFontFamily(val);
        } else if (std.mem.eql(u8, key, "font_size")) {
            cfg.font_size = std.fmt.parseInt(u32, val, 10) catch blk: {
                rep.bad_values += 1;
                break :blk cfg.font_size;
            };
        } else if (std.mem.eql(u8, key, "bar_height")) {
            cfg.bar_height = std.fmt.parseInt(i32, val, 10) catch blk: {
                rep.bad_values += 1;
                break :blk cfg.bar_height;
            };
        } else if (std.mem.eql(u8, key, "corner_radius")) {
            cfg.corner_radius = std.fmt.parseInt(i32, val, 10) catch blk: {
                rep.bad_values += 1;
                break :blk cfg.corner_radius;
            };
        } else if (std.mem.eql(u8, key, "show_seconds")) {
            if (parseBool(val)) |b| cfg.show_seconds = b else rep.bad_values += 1;
        } else if (std.mem.eql(u8, key, "clock_24h")) {
            if (parseBool(val)) |b| cfg.clock_24h = b else rep.bad_values += 1;
        } else if (std.mem.eql(u8, key, "wallpaper")) {
            if (parseBool(val)) |b| cfg.wallpaper = b else rep.bad_values += 1;
        } else if (std.mem.eql(u8, key, "workspaces")) {
            cfg.workspace_count = std.fmt.parseInt(u8, val, 10) catch blk: {
                rep.bad_values += 1;
                break :blk cfg.workspace_count;
            };
        } else if (std.mem.eql(u8, key, "terminal")) {
            cfg.setTerminal(val);
        } else if (std.mem.eql(u8, key, "launcher_width")) {
            cfg.launcher_width = std.fmt.parseInt(i32, val, 10) catch blk: {
                rep.bad_values += 1;
                break :blk cfg.launcher_width;
            };
        } else if (std.mem.eql(u8, key, "notification_timeout")) {
            const secs = std.fmt.parseInt(i64, val, 10) catch blk: {
                rep.bad_values += 1;
                break :blk @divTrunc(cfg.notification_timeout_ms, 1000);
            };
            cfg.notification_timeout_ms = std.math.clamp(secs, 1, 120) * 1000;
        } else {
            rep.unknown_keys += 1;
        }
    }
    cfg.clampValues();
    return rep;
}

/// Default config path: $XDG_CONFIG_HOME/azs/config or ~/.config/azs/config.
pub fn defaultPath(buf: []u8) ?[]const u8 {
    if (sys.getenv("XDG_CONFIG_HOME")) |x| {
        return std.fmt.bufPrint(buf, "{s}/azs/config", .{x}) catch null;
    }
    const home = sys.getenv("HOME") orelse return null;
    return std.fmt.bufPrint(buf, "{s}/.config/azs/config", .{home}) catch null;
}

pub const LoadResult = struct {
    loaded: bool,
    report: ParseReport = .{},
};

/// Loads config from `path`. A missing file is not an error (defaults are used).
pub fn load(alloc: std.mem.Allocator, path: []const u8, cfg: *Config) !LoadResult {
    const data = sys.readFile(alloc, path, 1 << 20) catch |e| switch (e) {
        error.FileNotFound => return .{ .loaded = false },
        else => return e,
    };
    defer alloc.free(data);
    return .{ .loaded = true, .report = parse(data, cfg) };
}

pub const default_config_text =
    \\## AZS configuration (~/.config/azs/config)
    \\# theme: dark | light | auto
    \\theme = dark
    \\# accent = #7aa2f7
    \\font_family = sans-serif
    \\font_size = 14
    \\bar_height = 34
    \\corner_radius = 12
    \\show_seconds = false
    \\clock_24h = true
    \\wallpaper = true
    \\workspaces = 5
    \\launcher_width = 560
    \\notification_timeout = 6
    \\# terminal used for apps with Terminal=true (auto-detected if empty)
    \\# terminal = foot
    \\
;
