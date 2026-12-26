//! Theme palettes (dark / light / auto) for AZS.
const std = @import("std");
const color = @import("../ui/color.zig");
pub const Color = color.Color;

pub const Mode = enum {
    dark,
    light,
    auto,

    pub fn parse(s: []const u8) ?Mode {
        if (std.ascii.eqlIgnoreCase(s, "dark")) return .dark;
        if (std.ascii.eqlIgnoreCase(s, "light")) return .light;
        if (std.ascii.eqlIgnoreCase(s, "auto")) return .auto;
        return null;
    }

    pub fn name(self: Mode) []const u8 {
        return @tagName(self);
    }
};

pub const Theme = struct {
    mode: Mode = .dark,
    background: Color = 0xff11131a,
    surface: Color = 0xf21b1e29,
    surface_alt: Color = 0xff262a38,
    foreground: Color = 0xffe6e8ef,
    muted: Color = 0xff8b90a3,
    accent: Color = 0xff0066ff,
    accent_foreground: Color = 0xffffffff,
    hover: Color = 0x22ffffff,
    border: Color = 0x33ffffff,
    shadow: Color = 0x40000000,
    danger: Color = 0xfff7768e,
    success: Color = 0xff10b981,
    warning: Color = 0xffe0af68,
    wallpaper_top: Color = 0xff1a1d2b,
    wallpaper_bottom: Color = 0xff0b0c12,
    corner_radius: i32 = 18,
    corner_radius_small: i32 = 9,
    accent_overridden: ?Color = null,

    pub fn dark() Theme {
        return .{};
    }

    pub fn light() Theme {
        return .{
            .mode = .light,
            .background = 0xffeef0f6,
            .surface = 0xf2fbfbfe,
            .surface_alt = 0xffe4e7f0,
            .foreground = 0xff1d2030,
            .muted = 0xff666c80,
            .accent = 0xff0066ff,
            .accent_foreground = 0xffffffff,
            .hover = 0x1a000000,
            .border = 0x22000000,
            .shadow = 0x24000000,
            .danger = 0xffd23b5a,
            .success = 0xff10b981,
            .warning = 0xffb07d1a,
            .wallpaper_top = 0xffdfe6f5,
            .wallpaper_bottom = 0xffb9c6e6,
        };
    }

    /// Resolves a mode to a concrete palette. `auto` uses dark between 19:00
    /// and 07:00 local time and light otherwise.
    pub fn resolve(mode: Mode, local_hour: u8) Theme {
        return switch (mode) {
            .dark => dark(),
            .light => light(),
            .auto => if (local_hour >= 19 or local_hour < 7) dark() else light(),
        };
    }

    pub fn toggled(self: Theme) Theme {
        var t = if (self.mode == .light) dark() else light();
        t.corner_radius = self.corner_radius;
        t.corner_radius_small = self.corner_radius_small;
        if (self.accent_overridden) |a| {
            t.accent = a;
            t.accent_overridden = a;
        }
        return t;
    }

    pub fn setAccent(self: *Theme, a: Color) void {
        self.accent = a;
        self.accent_overridden = a;
    }
};

test "theme resolve" {
    try std.testing.expectEqual(Mode.dark, Theme.resolve(.auto, 22).mode);
    try std.testing.expectEqual(Mode.light, Theme.resolve(.auto, 12).mode);
    try std.testing.expectEqual(Mode.light, Theme.resolve(.dark, 0).toggled().mode);
    try std.testing.expectEqual(Mode.dark, Mode.parse("Dark").?);
}
