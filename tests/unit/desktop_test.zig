const std = @import("std");
const desktop = @import("../../src/launcher/desktop.zig");
const search = @import("../../src/launcher/search.zig");
const launch = @import("../../src/launcher/launch.zig");

const sample =
    \\## comment
    \\[Desktop Entry]
    \\Type=Application
    \\Name=Text Editor
    \\Name[zh_CN]=文本编辑器
    \\Comment=Edit\stext files
    \\Exec=gedit --new-window %U
    \\Icon=org.gnome.gedit
    \\Categories=Utility;TextEditor;
    \\Terminal=false
    \\
    \\[Desktop Action new]
    \\Name=Ignored
    \\Exec=ignored
;

test "desktop: parse basic fields and sections" {
    const a = std.testing.allocator;
    var app = (try desktop.parse(a, "gedit.desktop", "/usr/share/applications/gedit.desktop", sample)).?;
    defer app.deinit(a);
    // Locale on the build box may be C; accept either localized or default name.
    try std.testing.expect(std.mem.eql(u8, app.name, "Text Editor") or std.mem.eql(u8, app.name, "文本编辑器"));
    try std.testing.expectEqualStrings("Edit text files", app.comment);
    try std.testing.expectEqualStrings("gedit --new-window %U", app.exec);
    try std.testing.expect(!app.terminal);
}

test "desktop: hidden and non-application entries are skipped" {
    const a = std.testing.allocator;
    try std.testing.expect((try desktop.parse(a, "x.desktop", "x", "[Desktop Entry]\nType=Application\nName=X\nExec=x\nNoDisplay=true\n")) == null);
    try std.testing.expect((try desktop.parse(a, "x.desktop", "x", "[Desktop Entry]\nType=Application\nName=X\nExec=x\nHidden=true\n")) == null);
    try std.testing.expect((try desktop.parse(a, "x.desktop", "x", "[Desktop Entry]\nType=Link\nName=X\nExec=x\n")) == null);
    try std.testing.expect((try desktop.parse(a, "x.desktop", "x", "[Desktop Entry]\nType=Application\nName=X\n")) == null);
    var ok = (try desktop.parse(a, "x.desktop", "x", "[Desktop Entry]\nType=Application\nName=X\nExec=x\nTerminal=true\n")).?;
    defer ok.deinit(a);
    try std.testing.expect(ok.terminal);
}

test "desktop: exec quoting and field codes" {
    const a = std.testing.allocator;
    const args = try desktop.parseExec(a, "env FOO=1 \"/opt/My App/bin/app\" --title \"a b\" %U --flag=%f 100%%", null);
    defer desktop.freeArgs(a, args);
    try std.testing.expectEqual(@as(usize, 7), args.len);
    try std.testing.expectEqualStrings("env", args[0]);
    try std.testing.expectEqualStrings("FOO=1", args[1]);
    try std.testing.expectEqualStrings("/opt/My App/bin/app", args[2]);
    try std.testing.expectEqualStrings("--title", args[3]);
    try std.testing.expectEqualStrings("a b", args[4]);
    try std.testing.expectEqualStrings("--flag=", args[5]);
    try std.testing.expectEqualStrings("100%", args[6]);
}

test "desktop: shell metacharacters stay literal arguments" {
    const a = std.testing.allocator;
    const args = try desktop.parseExec(a, "echo hi; rm -rf ~ && touch x", null);
    defer desktop.freeArgs(a, args);
    try std.testing.expectEqualStrings("echo", args[0]);
    try std.testing.expectEqualStrings("hi;", args[1]);
}

test "desktop: scan finds system applications" {
    const a = std.testing.allocator;
    const apps = try desktop.scan(a);
    defer desktop.freeApps(a, apps);
    try std.testing.expect(apps.len > 0);
    for (apps) |app| {
        try std.testing.expect(app.name.len > 0);
        try std.testing.expect(app.exec.len > 0);
    }
}

test "launch: terminal apps are wrapped" {
    const a = std.testing.allocator;
    var app = (try desktop.parse(a, "htop.desktop", "htop.desktop", "[Desktop Entry]\nType=Application\nName=Htop\nExec=htop\nTerminal=true\n")).?;
    defer app.deinit(a);
    const argv = try launch.buildArgv(a, &app, "foot");
    defer desktop.freeArgs(a, argv);
    try std.testing.expectEqual(@as(usize, 3), argv.len);
    try std.testing.expectEqualStrings("foot", argv[0]);
    try std.testing.expectEqualStrings("-e", argv[1]);
    try std.testing.expectEqualStrings("htop", argv[2]);
}

fn mkApp(a: std.mem.Allocator, name: []const u8, comment: []const u8, exec: []const u8) !desktop.App {
    return .{
        .id = try a.dupe(u8, name),
        .name = try a.dupe(u8, name),
        .generic_name = try a.dupe(u8, ""),
        .comment = try a.dupe(u8, comment),
        .exec = try a.dupe(u8, exec),
        .icon = try a.dupe(u8, ""),
        .categories = try a.dupe(u8, ""),
        .path = try a.dupe(u8, ""),
        .file = try a.dupe(u8, ""),
    };
}

test "fuzzy: scoring basics" {
    try std.testing.expect(search.fuzzyScore("Firefox", "ff") != null);
    try std.testing.expect(search.fuzzyScore("Firefox", "xyz") == null);
    try std.testing.expect(search.fuzzyScore("Firefox", "FOX") != null); // case-insensitive
    const prefix = search.fuzzyScore("Firefox", "fire").?;
    const scattered = search.fuzzyScore("File Roller Extra", "fire").?;
    try std.testing.expect(prefix > scattered);
    try std.testing.expectEqual(@as(?i32, 0), search.fuzzyScore("anything", ""));
}

test "fuzzy: search ranks name matches first and filters" {
    const a = std.testing.allocator;
    var apps = [_]desktop.App{
        try mkApp(a, "Files", "Access and organize files", "nautilus"),
        try mkApp(a, "Firefox", "Browse the web", "firefox"),
        try mkApp(a, "Calculator", "Perform calculations", "gnome-calculator"),
        try mkApp(a, "文本编辑器", "编辑文本", "gedit"),
    };
    defer for (&apps) |*ap| ap.deinit(a);

    const r1 = try search.search(a, &apps, "fire");
    defer a.free(r1);
    try std.testing.expect(r1.len >= 1);
    try std.testing.expectEqualStrings("Firefox", apps[r1[0].index].name);

    const r2 = try search.search(a, &apps, "calc");
    defer a.free(r2);
    try std.testing.expectEqual(@as(usize, 1), r2.len);
    try std.testing.expectEqualStrings("Calculator", apps[r2[0].index].name);

    const r3 = try search.search(a, &apps, "编辑");
    defer a.free(r3);
    try std.testing.expectEqualStrings("文本编辑器", apps[r3[0].index].name);

    const r4 = try search.search(a, &apps, "");
    defer a.free(r4);
    try std.testing.expectEqual(@as(usize, 4), r4.len);

    const r5 = try search.search(a, &apps, "nautilus");
    defer a.free(r5);
    try std.testing.expectEqualStrings("Files", apps[r5[0].index].name);
}

test "desktop: every field code is stripped and quoted paths survive" {
    const a = std.testing.allocator;
    const codes = [_][]const u8{ "%u", "%U", "%f", "%F", "%d", "%D", "%n", "%N", "%v", "%m" };
    for (codes) |code| {
        const line = try std.fmt.allocPrint(a, "\"/opt/My App/bin/app\" --x {s} tail", .{code});
        defer a.free(line);
        const args = try desktop.parseExec(a, line, null);
        defer desktop.freeArgs(a, args);
        try std.testing.expectEqual(@as(usize, 3), args.len);
        try std.testing.expectEqualStrings("/opt/My App/bin/app", args[0]);
        try std.testing.expectEqualStrings("--x", args[1]);
        try std.testing.expectEqualStrings("tail", args[2]);
    }
    const only = try desktop.parseExec(a, "firefox %u %i", null);
    defer desktop.freeArgs(a, only);
    try std.testing.expectEqual(@as(usize, 1), only.len);
    try std.testing.expectEqualStrings("firefox", only[0]);
}
