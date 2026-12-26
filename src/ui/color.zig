//! Colors are stored as 0xAARRGGBB (straight alpha) in the renderer and
//! converted to premultiplied ARGB8888 when copied into wl_shm buffers.
const std = @import("std");

pub const Color = u32;

pub fn rgba(r: u8, g: u8, b: u8, a: u8) Color {
    return (@as(u32, a) << 24) | (@as(u32, r) << 16) | (@as(u32, g) << 8) | b;
}

pub fn rgb(r: u8, g: u8, b: u8) Color {
    return rgba(r, g, b, 255);
}

pub fn alpha(c: Color) u8 {
    return @truncate(c >> 24);
}
pub fn red(c: Color) u8 {
    return @truncate(c >> 16);
}
pub fn green(c: Color) u8 {
    return @truncate(c >> 8);
}
pub fn blue(c: Color) u8 {
    return @truncate(c);
}

/// Returns `c` with its alpha multiplied by `a`/255.
pub fn withAlpha(c: Color, a: u8) Color {
    const na: u32 = (@as(u32, alpha(c)) * a + 127) / 255;
    return (c & 0x00ff_ffff) | (na << 24);
}

/// Linear interpolation between two colors (t in 0..255).
pub fn lerp(a: Color, b: Color, t: u8) Color {
    const tt: u32 = t;
    const mix = struct {
        fn f(x: u8, y: u8, k: u32) u32 {
            return (@as(u32, x) * (255 - k) + @as(u32, y) * k + 127) / 255;
        }
    }.f;
    return rgba(
        @intCast(mix(red(a), red(b), tt)),
        @intCast(mix(green(a), green(b), tt)),
        @intCast(mix(blue(a), blue(b), tt)),
        @intCast(mix(alpha(a), alpha(b), tt)),
    );
}

/// Parses "#RGB", "#RRGGBB" or "#AARRGGBB".
pub fn parse(text: []const u8) ?Color {
    var s = std.mem.trim(u8, text, " \t");
    if (s.len > 0 and s[0] == '#') s = s[1..];
    const v = std.fmt.parseInt(u32, s, 16) catch return null;
    return switch (s.len) {
        3 => rgb(@intCast(((v >> 8) & 0xf) * 17), @intCast(((v >> 4) & 0xf) * 17), @intCast((v & 0xf) * 17)),
        6 => 0xff00_0000 | v,
        8 => v,
        else => null,
    };
}

/// Premultiplies a straight-alpha color into wl_shm ARGB8888.
pub fn premultiply(c: Color) u32 {
    const a: u32 = alpha(c);
    if (a == 255) return c;
    const r = (@as(u32, red(c)) * a + 127) / 255;
    const g = (@as(u32, green(c)) * a + 127) / 255;
    const b = (@as(u32, blue(c)) * a + 127) / 255;
    return (a << 24) | (r << 16) | (g << 8) | b;
}

test "color parse" {
    try std.testing.expectEqual(@as(?Color, 0xff112233), parse("#112233"));
    try std.testing.expectEqual(@as(?Color, 0xffaabbcc), parse("#abc"));
    try std.testing.expectEqual(@as(?Color, 0x80112233), parse("80112233"));
    try std.testing.expectEqual(@as(?Color, null), parse("nope"));
    try std.testing.expectEqual(@as(u32, 0x80800000), premultiply(0x80ff0000));
}
