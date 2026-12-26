const std = @import("std");

/// Runs `wayland-scanner <mode> <xml> <output>` and returns the generated file.
fn scanProtocol(b: *std.Build, mode: []const u8, xml: std.Build.LazyPath, out_name: []const u8) std.Build.LazyPath {
    const run = b.addSystemCommand(&.{ "wayland-scanner", mode });
    run.addFileArg(xml);
    return run.addOutputFileArg(out_name);
}

fn linkDeps(m: *std.Build.Module, layer_code: std.Build.LazyPath, xdg_code: std.Build.LazyPath) void {
    m.link_libc = true;
    m.addCSourceFile(.{ .file = layer_code, .flags = &.{"-std=gnu99"} });
    m.addCSourceFile(.{ .file = xdg_code, .flags = &.{"-std=gnu99"} });
    m.linkSystemLibrary("wayland-client", .{});
    m.linkSystemLibrary("xkbcommon", .{});
    m.linkSystemLibrary("freetype2", .{});
    m.linkSystemLibrary("fontconfig", .{});
    m.linkSystemLibrary("dbus-1", .{});
    m.linkSystemLibrary("libpng", .{});
}

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});

    // Protocol XML files are bundled in the repository so the build works
    // offline and does not depend on wlr-protocols being installed.
    const layer_xml = b.path("protocols/wlr-layer-shell-unstable-v1.xml");
    const xdg_xml = b.path("protocols/xdg-shell.xml");

    const wf = b.addWriteFiles();
    _ = wf.addCopyFile(scanProtocol(b, "client-header", layer_xml, "wlr-layer-shell-unstable-v1-client-protocol.h"), "wlr-layer-shell-unstable-v1-client-protocol.h");
    _ = wf.addCopyFile(scanProtocol(b, "client-header", xdg_xml, "xdg-shell-client-protocol.h"), "xdg-shell-client-protocol.h");
    const layer_code = wf.addCopyFile(scanProtocol(b, "private-code", layer_xml, "wlr-layer-shell-protocol.c"), "wlr-layer-shell-protocol.c");
    const xdg_code = wf.addCopyFile(scanProtocol(b, "private-code", xdg_xml, "xdg-shell-protocol.c"), "xdg-shell-protocol.c");
    const gen_dir = wf.getDirectory();

    // Translate the C headers (wayland-client, layer-shell, xkbcommon,
    // FreeType, Fontconfig, D-Bus) into a Zig module named "c".
    const tc = b.addTranslateC(.{
        .root_source_file = b.path("src/c.h"),
        .target = target,
        .optimize = optimize,
    });
    tc.addIncludePath(gen_dir);
    tc.linkSystemLibrary("freetype2", .{});
    tc.linkSystemLibrary("dbus-1", .{});
    const c_module = tc.createModule();

    const options = b.addOptions();
    options.addOption([]const u8, "version", "0.3.1");

    const mod = b.createModule(.{
        .root_source_file = b.path("src/main.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{
            .{ .name = "c", .module = c_module },
            .{ .name = "build_options", .module = options.createModule() },
        },
    });
    linkDeps(mod, layer_code, xdg_code);

    const exe = b.addExecutable(.{ .name = "azs", .root_module = mod });
    b.installArtifact(exe);

    const run_cmd = b.addRunArtifact(exe);
    run_cmd.step.dependOn(b.getInstallStep());
    run_cmd.addPassthruArgs();
    const run_step = b.step("run", "Run AZS");
    run_step.dependOn(&run_cmd.step);

    // Unit / UI / integration tests. The test root lives in tests/ and pulls
    // in the sources from src/.
    const test_mod = b.createModule(.{
        .root_source_file = b.path("test_root.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{
            .{ .name = "c", .module = c_module },
            .{ .name = "build_options", .module = options.createModule() },
        },
    });
    linkDeps(test_mod, layer_code, xdg_code);

    const tests = b.addTest(.{ .root_module = test_mod });
    const run_tests = b.addRunArtifact(tests);
    const test_step = b.step("test", "Run unit, UI and integration tests");
    test_step.dependOn(&run_tests.step);
}
