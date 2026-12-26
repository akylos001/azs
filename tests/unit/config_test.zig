const std = @import("std");
const config = @import("../../src/config/config.zig");
const theme = @import("../../src/theme/theme.zig");

test "config: defaults" {
    const cfg = config.Config{};
    try std.testing.expectEqual(theme.Mode.dark, cfg.theme);
    try std.testing.expectEqual(@as(u32, 14), cfg.font_size);
    try std.testing.expectEqual(@as(i32, 34), cfg.bar_height);
    try std.testing.expectEqualStrings("sans-serif", cfg.fontFamily());
}

test "config: parse keys, comments, quotes" {
    var cfg = config.Config{};
    const rep = config.parse(
        \\## AZS config
        \\[general]
        \\theme = light
        \\font_size=16
        \\bar_height = 40 # inline? no, treated as value -> bad
        \\corner_radius = 8
        \\font_family = "Noto Sans"
        \\show_seconds = yes
        \\accent = #ff8800
        \\workspaces = 3
        \\terminal = foot
        \\unknown_key = 1
        \\broken line
    , &cfg);
    try std.testing.expectEqual(theme.Mode.light, cfg.theme);
    try std.testing.expectEqual(@as(u32, 16), cfg.font_size);
    try std.testing.expectEqual(@as(i32, 34), cfg.bar_height);
    try std.testing.expectEqual(@as(i32, 8), cfg.corner_radius);
    try std.testing.expectEqualStrings("Noto Sans", cfg.fontFamily());
    try std.testing.expect(cfg.show_seconds);
    try std.testing.expectEqual(@as(?u32, 0xffff8800), cfg.accent);
    try std.testing.expectEqual(@as(u8, 3), cfg.workspace_count);
    try std.testing.expectEqualStrings("foot", cfg.terminalCmd());
    try std.testing.expectEqual(@as(usize, 1), rep.unknown_keys);
    try std.testing.expectEqual(@as(usize, 2), rep.bad_values);
}

test "config: values are clamped" {
    var cfg = config.Config{};
    _ = config.parse("font_size = 200\nbar_height = 2\ncorner_radius = 99\nworkspaces = 0\n", &cfg);
    try std.testing.expectEqual(@as(u32, 40), cfg.font_size);
    try std.testing.expectEqual(@as(i32, 20), cfg.bar_height);
    try std.testing.expectEqual(@as(i32, 32), cfg.corner_radius);
    try std.testing.expectEqual(@as(u8, 1), cfg.workspace_count);
}

test "config: default text parses without warnings" {
    var cfg = config.Config{};
    const rep = config.parse(config.default_config_text, &cfg);
    try std.testing.expectEqual(@as(usize, 0), rep.unknown_keys);
    try std.testing.expectEqual(@as(usize, 0), rep.bad_values);
}

test "config: load from file" {
    const a = std.testing.allocator;
    const path = "/tmp/azs-test-config";
    try @import("../../src/sys.zig").writeFile(path, "theme = auto\nfont_size = 18\n");
    var cfg = config.Config{};
    const r = try config.load(a, path, &cfg);
    try std.testing.expect(r.loaded);
    try std.testing.expectEqual(theme.Mode.auto, cfg.theme);
    try std.testing.expectEqual(@as(u32, 18), cfg.font_size);
    const missing = try config.load(a, "/tmp/azs-does-not-exist", &cfg);
    try std.testing.expect(!missing.loaded);
}

test "theme: palettes differ and toggle" {
    const d = theme.Theme.dark();
    const l = theme.Theme.light();
    try std.testing.expect(d.background != l.background);
    try std.testing.expect(d.foreground != l.foreground);
    try std.testing.expectEqual(theme.Mode.light, d.toggled().mode);
    try std.testing.expectEqual(theme.Mode.dark, l.toggled().mode);
}
