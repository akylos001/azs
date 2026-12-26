//! freedesktop.org Desktop Entry parsing and application discovery.
const std = @import("std");
const sys = @import("../sys.zig");

pub const App = struct {
    id: []u8, // desktop file id, e.g. "org.gnome.Nautilus.desktop"
    name: []u8,
    generic_name: []u8,
    comment: []u8,
    exec: []u8,
    icon: []u8,
    categories: []u8,
    path: []u8, // working directory (Path=)
    terminal: bool = false,
    file: []u8,

    pub fn deinit(self: *App, alloc: std.mem.Allocator) void {
        alloc.free(self.id);
        alloc.free(self.name);
        alloc.free(self.generic_name);
        alloc.free(self.comment);
        alloc.free(self.exec);
        alloc.free(self.icon);
        alloc.free(self.categories);
        alloc.free(self.path);
        alloc.free(self.file);
    }
};

fn unescape(alloc: std.mem.Allocator, v: []const u8) ![]u8 {
    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(alloc);
    var i: usize = 0;
    while (i < v.len) : (i += 1) {
        if (v[i] == '\\' and i + 1 < v.len) {
            i += 1;
            switch (v[i]) {
                's' => try out.append(alloc, ' '),
                'n' => try out.append(alloc, '\n'),
                't' => try out.append(alloc, '\t'),
                'r' => try out.append(alloc, '\r'),
                '\\' => try out.append(alloc, '\\'),
                else => |ch| {
                    try out.append(alloc, '\\');
                    try out.append(alloc, ch);
                },
            }
        } else try out.append(alloc, v[i]);
    }
    return out.toOwnedSlice(alloc);
}

fn truthy(v: []const u8) bool {
    return std.ascii.eqlIgnoreCase(std.mem.trim(u8, v, " \t"), "true");
}

/// AZS UI is Simplified Chinese: prefer Name[zh_CN] / Comment[zh_CN] (then any
/// zh_* variant) regardless of the process locale, so desktop entries show
/// their Chinese names. Falls back to the locale match, then to the plain key.
fn localeMatches(key_locale: []const u8) u8 {
    if (std.mem.startsWith(u8, key_locale, "zh_CN") or std.mem.startsWith(u8, key_locale, "zh_Hans")) return 6;
    if (std.mem.eql(u8, key_locale, "zh")) return 5;
    if (std.mem.startsWith(u8, key_locale, "zh")) return 4;
    return localeMatchesEnv(key_locale);
}

fn localeMatchesEnv(key_locale: []const u8) u8 {
    // Returns a preference score for a localized key suffix like "zh_CN.UTF-8".
    const lang = sys.getenv("LC_ALL") orelse sys.getenv("LC_MESSAGES") orelse sys.getenv("LANG") orelse return 0;
    var l = lang;
    if (std.mem.indexOfScalar(u8, l, '.')) |d| l = l[0..d];
    if (std.mem.eql(u8, key_locale, l)) return 3;
    if (std.mem.indexOfScalar(u8, key_locale, '.')) |d| {
        if (std.mem.eql(u8, key_locale[0..d], l)) return 3;
    }
    if (l.len >= 2 and key_locale.len >= 2 and std.mem.eql(u8, key_locale[0..2], l[0..2]) and (key_locale.len == 2 or key_locale[2] == '_' or key_locale[2] == '.')) return 2;
    return 0;
}

/// Parses a .desktop file. Returns null when the entry is not a visible
/// application (wrong Type, NoDisplay, Hidden).
pub fn parse(alloc: std.mem.Allocator, id: []const u8, file: []const u8, text: []const u8) !?App {
    var in_entry = false;
    var typ: []const u8 = "";
    var name: []const u8 = "";
    var name_score: u8 = 0;
    var generic: []const u8 = "";
    var comment: []const u8 = "";
    var comment_score: u8 = 0;
    var exec: []const u8 = "";
    var icon: []const u8 = "";
    var categories: []const u8 = "";
    var path: []const u8 = "";
    var terminal = false;
    var hidden = false;
    var try_exec: []const u8 = "";

    var lines = std.mem.splitScalar(u8, text, '\n');
    while (lines.next()) |raw| {
        const line = std.mem.trim(u8, raw, " \t\r");
        if (line.len == 0 or line[0] == '#') continue;
        if (line[0] == '[') {
            in_entry = std.mem.eql(u8, line, "[Desktop Entry]");
            continue;
        }
        if (!in_entry) continue;
        const eq = std.mem.indexOfScalar(u8, line, '=') orelse continue;
        const key = std.mem.trim(u8, line[0..eq], " \t");
        const val = std.mem.trim(u8, line[eq + 1 ..], " \t");
        if (std.mem.eql(u8, key, "Type")) {
            typ = val;
        } else if (std.mem.eql(u8, key, "Name")) {
            if (name_score < 1) {
                name = val;
                name_score = 1;
            }
        } else if (std.mem.startsWith(u8, key, "Name[")) {
            const close = std.mem.indexOfScalar(u8, key, ']') orelse continue;
            const score = localeMatches(key[5..close]);
            if (score > name_score) {
                name = val;
                name_score = score;
            }
        } else if (std.mem.eql(u8, key, "GenericName")) {
            if (generic.len == 0) generic = val;
        } else if (std.mem.startsWith(u8, key, "GenericName[") and localeMatches(key[12 .. std.mem.indexOfScalar(u8, key, ']') orelse 12]) > 0) {
            generic = val;
        } else if (std.mem.eql(u8, key, "Comment")) {
            if (comment_score < 1) {
                comment = val;
                comment_score = 1;
            }
        } else if (std.mem.startsWith(u8, key, "Comment[")) {
            const close = std.mem.indexOfScalar(u8, key, ']') orelse continue;
            const score = localeMatches(key[8..close]);
            if (score > comment_score) {
                comment = val;
                comment_score = score;
            }
        } else if (std.mem.eql(u8, key, "Exec")) {
            exec = val;
        } else if (std.mem.eql(u8, key, "TryExec")) {
            try_exec = val;
        } else if (std.mem.eql(u8, key, "Icon")) {
            icon = val;
        } else if (std.mem.eql(u8, key, "Categories")) {
            categories = val;
        } else if (std.mem.eql(u8, key, "Path")) {
            path = val;
        } else if (std.mem.eql(u8, key, "Terminal")) {
            terminal = truthy(val);
        } else if (std.mem.eql(u8, key, "NoDisplay") or std.mem.eql(u8, key, "Hidden")) {
            if (truthy(val)) hidden = true;
        }
    }
    if (hidden) return null;
    if (typ.len != 0 and !std.mem.eql(u8, typ, "Application")) return null;
    if (name.len == 0 or exec.len == 0) return null;
    if (try_exec.len != 0 and !executableExists(alloc, try_exec)) return null;

    var app = App{
        .id = try alloc.dupe(u8, id),
        .name = undefined,
        .generic_name = undefined,
        .comment = undefined,
        .exec = undefined,
        .icon = undefined,
        .categories = undefined,
        .path = undefined,
        .terminal = terminal,
        .file = undefined,
    };
    app.name = try unescape(alloc, name);
    app.generic_name = try unescape(alloc, generic);
    app.comment = try unescape(alloc, comment);
    app.exec = try alloc.dupe(u8, exec);
    app.icon = try alloc.dupe(u8, icon);
    app.categories = try alloc.dupe(u8, categories);
    app.path = try alloc.dupe(u8, path);
    app.file = try alloc.dupe(u8, file);
    return app;
}

fn executableExists(alloc: std.mem.Allocator, prog: []const u8) bool {
    if (std.mem.indexOfScalar(u8, prog, '/') != null) return sys.exists(prog);
    const path = sys.getenv("PATH") orelse "/usr/local/bin:/usr/bin:/bin";
    var it = std.mem.splitScalar(u8, path, ':');
    while (it.next()) |dir| {
        if (dir.len == 0) continue;
        const full = std.fmt.allocPrint(alloc, "{s}/{s}", .{ dir, prog }) catch return true;
        defer alloc.free(full);
        if (sys.exists(full)) return true;
    }
    return false;
}

/// Splits an Exec line into arguments following the Desktop Entry quoting
/// rules, expanding field codes (%f, %U, %i, %c, %k, ... are removed).
pub fn parseExec(alloc: std.mem.Allocator, exec: []const u8, app: ?*const App) ![][:0]u8 {
    var args: std.ArrayList([:0]u8) = .empty;
    errdefer {
        for (args.items) |a| alloc.free(a);
        args.deinit(alloc);
    }
    var cur: std.ArrayList(u8) = .empty;
    defer cur.deinit(alloc);
    var have_token = false;
    var in_quote = false;
    var i: usize = 0;
    while (i < exec.len) : (i += 1) {
        const ch = exec[i];
        if (in_quote) {
            if (ch == '"') {
                in_quote = false;
            } else if (ch == '\\' and i + 1 < exec.len) {
                i += 1;
                const n = exec[i];
                switch (n) {
                    '"', '\\', '`', '$' => try cur.append(alloc, n),
                    else => {
                        try cur.append(alloc, '\\');
                        try cur.append(alloc, n);
                    },
                }
            } else try cur.append(alloc, ch);
            continue;
        }
        switch (ch) {
            ' ', '\t' => {
                if (have_token) {
                    try args.append(alloc, try cur.toOwnedSliceSentinel(alloc, 0));
                    cur = .empty;
                    have_token = false;
                }
            },
            '"' => {
                in_quote = true;
                have_token = true;
            },
            '\\' => {
                if (i + 1 < exec.len) {
                    i += 1;
                    try cur.append(alloc, exec[i]);
                    have_token = true;
                }
            },
            '%' => {
                if (i + 1 >= exec.len) continue;
                i += 1;
                const code = exec[i];
                have_token = true;
                switch (code) {
                    '%' => try cur.append(alloc, '%'),
                    'c' => if (app) |a| try cur.appendSlice(alloc, a.name) else if (cur.items.len == 0) {
                        have_token = false;
                    },
                    'k' => if (app) |a| try cur.appendSlice(alloc, a.file) else if (cur.items.len == 0) {
                        have_token = false;
                    },
                    'i' => if (app) |a| {
                        if (a.icon.len > 0) {
                            // %i expands to two arguments: --icon <icon>
                            if (cur.items.len > 0 or args.items.len > 0) {}
                            try cur.appendSlice(alloc, "--icon");
                            try args.append(alloc, try cur.toOwnedSliceSentinel(alloc, 0));
                            cur = .empty;
                            try cur.appendSlice(alloc, a.icon);
                        } else if (cur.items.len == 0) have_token = false;
                    } else if (cur.items.len == 0) {
                        have_token = false;
                    },
                    else => {
                        // file/url field codes are dropped
                        if (cur.items.len == 0) have_token = false;
                    },
                }
            },
            else => {
                try cur.append(alloc, ch);
                have_token = true;
            },
        }
    }
    if (have_token) try args.append(alloc, try cur.toOwnedSliceSentinel(alloc, 0));
    return args.toOwnedSlice(alloc);
}

pub fn freeArgs(alloc: std.mem.Allocator, args: [][:0]u8) void {
    for (args) |a| alloc.free(a);
    alloc.free(args);
}

fn scanDir(alloc: std.mem.Allocator, dir: []const u8, apps: *std.ArrayList(App), seen: *std.StringHashMap(void)) !void {
    const names = try sys.listDir(alloc, dir);
    defer sys.freeList(alloc, names);
    for (names) |n| {
        const full = try std.fmt.allocPrint(alloc, "{s}/{s}", .{ dir, n });
        defer alloc.free(full);
        if (std.mem.endsWith(u8, n, ".desktop")) {
            if (seen.contains(n)) continue;
            const text = sys.readFile(alloc, full, 1 << 20) catch continue;
            defer alloc.free(text);
            const app = parse(alloc, n, full, text) catch continue;
            try seen.put(try alloc.dupe(u8, n), {});
            if (app) |a| try apps.append(alloc, a);
        } else {
            // recurse one or more levels (desktop ids use '-' for subdirs)
            scanDir(alloc, full, apps, seen) catch {};
        }
    }
}

/// Scans XDG application directories. Earlier directories take precedence
/// for duplicate desktop file ids (user overrides system).
pub fn scan(alloc: std.mem.Allocator) ![]App {
    var dirs: std.ArrayList([]const u8) = .empty;
    defer {
        for (dirs.items) |d| alloc.free(d);
        dirs.deinit(alloc);
    }
    if (sys.getenv("XDG_DATA_HOME")) |dh| {
        try dirs.append(alloc, try std.fmt.allocPrint(alloc, "{s}/applications", .{dh}));
    } else if (sys.getenv("HOME")) |home| {
        try dirs.append(alloc, try std.fmt.allocPrint(alloc, "{s}/.local/share/applications", .{home}));
    }
    const data_dirs = sys.getenv("XDG_DATA_DIRS") orelse "/usr/local/share:/usr/share";
    var it = std.mem.splitScalar(u8, data_dirs, ':');
    while (it.next()) |d| {
        if (d.len == 0) continue;
        try dirs.append(alloc, try std.fmt.allocPrint(alloc, "{s}/applications", .{d}));
    }
    var apps: std.ArrayList(App) = .empty;
    errdefer apps.deinit(alloc);
    var seen = std.StringHashMap(void).init(alloc);
    defer {
        var kit = seen.keyIterator();
        while (kit.next()) |k| alloc.free(k.*);
        seen.deinit();
    }
    for (dirs.items) |d| try scanDir(alloc, d, &apps, &seen);
    std.mem.sort(App, apps.items, {}, struct {
        fn lt(_: void, a: App, b: App) bool {
            return std.ascii.lessThanIgnoreCase(a.name, b.name);
        }
    }.lt);
    return apps.toOwnedSlice(alloc);
}

pub fn freeApps(alloc: std.mem.Allocator, apps: []App) void {
    for (apps) |*a| a.deinit(alloc);
    alloc.free(apps);
}
