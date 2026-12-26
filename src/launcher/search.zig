//! Fuzzy search over desktop applications (name, generic name, comment, exec, id).
const std = @import("std");
const desktop = @import("desktop.zig");

pub const Match = struct {
    index: usize,
    score: i32,
};

fn lower(ch: u8) u8 {
    return std.ascii.toLower(ch);
}

/// Subsequence fuzzy score. Returns null if `needle` is not a subsequence of
/// `hay`. Higher is better. Case-insensitive for ASCII; UTF-8 compared bytewise.
pub fn fuzzyScore(hay: []const u8, needle: []const u8) ?i32 {
    if (needle.len == 0) return 0;
    if (needle.len > hay.len) return null;
    var score: i32 = 0;
    var hi: usize = 0;
    var prev_match: ?usize = null;
    for (needle) |nc| {
        const n = lower(nc);
        var found = false;
        while (hi < hay.len) : (hi += 1) {
            if (lower(hay[hi]) == n) {
                found = true;
                score += 10;
                if (prev_match) |p| {
                    if (p + 1 == hi) score += 15; // consecutive
                }
                if (hi == 0) {
                    score += 20; // start of string
                } else {
                    const before = hay[hi - 1];
                    if (before == ' ' or before == '-' or before == '_' or before == '/' or before == '.') score += 12; // word start
                }
                if (hay[hi] == nc) score += 1; // exact case
                prev_match = hi;
                hi += 1;
                break;
            }
        }
        if (!found) return null;
    }
    // Prefer shorter haystacks and prefix matches.
    score -= @intCast(@min(hay.len, 60) / 4);
    if (hay.len >= needle.len and std.ascii.startsWithIgnoreCase(hay, needle)) score += 40;
    if (std.ascii.eqlIgnoreCase(hay, needle)) score += 60;
    return score;
}

fn containsIgnoreCase(hay: []const u8, needle: []const u8) bool {
    return std.ascii.findIgnoreCase(hay, needle) != null;
}

/// Scores one app against a query. Substring hits on the name rank highest.
pub fn scoreApp(app: *const desktop.App, query: []const u8) ?i32 {
    if (query.len == 0) return 0;
    var best: ?i32 = null;
    if (fuzzyScore(app.name, query)) |s| best = s + 30;
    if (containsIgnoreCase(app.name, query)) best = @max(best orelse 0, 120 - @as(i32, @intCast(@min(app.name.len, 50))));
    if (fuzzyScore(app.generic_name, query)) |s| best = @max(best orelse std.math.minInt(i32), s + 10);
    if (fuzzyScore(app.id, query)) |s| best = @max(best orelse std.math.minInt(i32), s);
    if (fuzzyScore(app.exec, query)) |s| best = @max(best orelse std.math.minInt(i32), s - 5);
    if (fuzzyScore(app.comment, query)) |s| best = @max(best orelse std.math.minInt(i32), s - 15);
    return best;
}

/// Returns matching app indices sorted by score (descending), then name.
pub fn search(alloc: std.mem.Allocator, apps: []const desktop.App, query: []const u8) ![]Match {
    var out: std.ArrayList(Match) = .empty;
    errdefer out.deinit(alloc);
    const q = std.mem.trim(u8, query, " \t");
    for (apps, 0..) |*app, i| {
        if (scoreApp(app, q)) |s| try out.append(alloc, .{ .index = i, .score = s });
    }
    const Ctx = struct {
        apps: []const desktop.App,
        fn lt(ctx: @This(), a: Match, b: Match) bool {
            if (a.score != b.score) return a.score > b.score;
            return std.ascii.lessThanIgnoreCase(ctx.apps[a.index].name, ctx.apps[b.index].name);
        }
    };
    std.mem.sort(Match, out.items, Ctx{ .apps = apps }, Ctx.lt);
    return out.toOwnedSlice(alloc);
}
