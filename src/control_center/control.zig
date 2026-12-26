//! Control center state and safe, non-root control hooks.
//! Volume goes through PipeWire (wpctl) with pactl/amixer fallbacks; brightness
//! through sysfs when writable, otherwise brightnessctl; Wi-Fi radio through
//! NetworkManager (nmcli); power profile through power-profiles-daemon
//! (powerprofilesctl). AZS never runs as root and never writes hardware directly
//! unless the user already has permission.
const std = @import("std");
const sys = @import("../sys.zig");
const status = @import("../panel/status.zig");

pub const State = struct {
    volume: status.Volume = .{},
    brightness: status.Brightness = .{},
    network: status.Network = .{},
    battery: status.Battery = .{},
    power_profile: [32]u8 = @splat(0),
    power_profile_len: usize = 0,
    wifi_enabled: ?bool = null,
    night_light: bool = false,

    pub fn profile(self: *const State) []const u8 {
        if (self.power_profile_len == 0) return "unknown";
        return self.power_profile[0..self.power_profile_len];
    }

    pub fn refresh(self: *State, alloc: std.mem.Allocator) void {
        self.volume = status.readVolume(alloc);
        self.brightness = status.readBrightness(alloc, "");
        self.network = status.readNetwork(alloc, "");
        self.battery = status.readBattery(alloc, "");
        var buf: [64]u8 = undefined;
        if (status.readPowerProfile("", &buf)) |p| {
            const l = @min(p.len, self.power_profile.len);
            @memcpy(self.power_profile[0..l], p[0..l]);
            self.power_profile_len = l;
        }
        if (sys.runCapture(alloc, &.{ "nmcli", "-t", "radio", "wifi" }, 1500)) |out| {
            defer alloc.free(out);
            const t = std.mem.trim(u8, out, " \t\r\n");
            if (std.mem.eql(u8, t, "enabled")) self.wifi_enabled = true;
            if (std.mem.eql(u8, t, "disabled")) self.wifi_enabled = false;
        }
    }
};

fn runOk(alloc: std.mem.Allocator, argv: []const []const u8) bool {
    const out = sys.runCapture(alloc, argv, 2000) orelse return false;
    alloc.free(out);
    return true;
}

pub fn volumeStep(alloc: std.mem.Allocator, up: bool) bool {
    if (runOk(alloc, &.{ "wpctl", "set-volume", "-l", "1.0", "@DEFAULT_AUDIO_SINK@", if (up) "5%+" else "5%-" })) return true;
    if (runOk(alloc, &.{ "pactl", "set-sink-volume", "@DEFAULT_SINK@", if (up) "+5%" else "-5%" })) return true;
    return runOk(alloc, &.{ "amixer", "-q", "set", "Master", if (up) "5%+" else "5%-" });
}

pub fn volumeSet(alloc: std.mem.Allocator, percent: u8) bool {
    var buf: [16]u8 = undefined;
    const frac = std.fmt.bufPrint(&buf, "{d:.2}", .{@as(f64, @floatFromInt(percent)) / 100.0}) catch return false;
    if (runOk(alloc, &.{ "wpctl", "set-volume", "@DEFAULT_AUDIO_SINK@", frac })) return true;
    var pbuf: [8]u8 = undefined;
    const pct = std.fmt.bufPrint(&pbuf, "{d}%", .{percent}) catch return false;
    if (runOk(alloc, &.{ "pactl", "set-sink-volume", "@DEFAULT_SINK@", pct })) return true;
    return runOk(alloc, &.{ "amixer", "-q", "set", "Master", pct });
}

pub fn volumeToggleMute(alloc: std.mem.Allocator) bool {
    if (runOk(alloc, &.{ "wpctl", "set-mute", "@DEFAULT_AUDIO_SINK@", "toggle" })) return true;
    if (runOk(alloc, &.{ "pactl", "set-sink-mute", "@DEFAULT_SINK@", "toggle" })) return true;
    return runOk(alloc, &.{ "amixer", "-q", "set", "Master", "toggle" });
}

pub fn brightnessStep(alloc: std.mem.Allocator, st: *const State, up: bool) bool {
    if (!st.brightness.available) return false;
    const cur: i32 = st.brightness.percent;
    const next: u8 = @intCast(std.math.clamp(cur + (if (up) @as(i32, 10) else @as(i32, -10)), 1, 100));
    return brightnessSet(alloc, st, next);
}

pub fn brightnessSet(alloc: std.mem.Allocator, st: *const State, percent: u8) bool {
    if (!st.brightness.available) return false;
    var pbuf: [8]u8 = undefined;
    const pct = std.fmt.bufPrint(&pbuf, "{d}%", .{percent}) catch return false;
    if (runOk(alloc, &.{ "brightnessctl", "-q", "set", pct })) return true;
    // Try writing sysfs directly (works when udev granted access, e.g. via video group).
    var path_buf: [256]u8 = undefined;
    const dev = st.brightness.device[0..st.brightness.device_len];
    const max_path = std.fmt.bufPrint(&path_buf, "/sys/class/backlight/{s}/max_brightness", .{dev}) catch return false;
    var mbuf: [24]u8 = undefined;
    const max = if (sys.readSmall(max_path, &mbuf)) |s| status.parseInt(s) else null;
    const m = max orelse return false;
    var bpath: [256]u8 = undefined;
    const bp = std.fmt.bufPrint(&bpath, "/sys/class/backlight/{s}/brightness", .{dev}) catch return false;
    var vbuf: [24]u8 = undefined;
    const val = std.fmt.bufPrint(&vbuf, "{d}\n", .{@divTrunc(m * percent, 100)}) catch return false;
    sys.writeFile(bp, val) catch return false;
    return true;
}

pub fn wifiToggle(alloc: std.mem.Allocator, st: *const State) bool {
    const enable = !(st.wifi_enabled orelse true);
    return runOk(alloc, &.{ "nmcli", "radio", "wifi", if (enable) "on" else "off" });
}

/// Cycles power-saver -> balanced -> performance through power-profiles-daemon.
pub fn powerProfileCycle(alloc: std.mem.Allocator, st: *const State) bool {
    const cur = st.profile();
    const next: []const u8 = if (std.mem.eql(u8, cur, "power-saver")) "balanced" else if (std.mem.eql(u8, cur, "balanced")) "performance" else "power-saver";
    return runOk(alloc, &.{ "powerprofilesctl", "set", next });
}

/// Session actions through systemd-logind (safe, policy-controlled).
pub const SessionAction = enum { lock, suspend_, logout };

pub fn sessionAction(alloc: std.mem.Allocator, action: SessionAction) bool {
    return switch (action) {
        .lock => runOk(alloc, &.{ "loginctl", "lock-session" }),
        .suspend_ => runOk(alloc, &.{ "systemctl", "suspend" }),
        .logout => blk: {
            // Ask niri to quit if we are running under it; otherwise logind terminate-session.
            if (sys.getenv("NIRI_SOCKET") != null and runOk(alloc, &.{ "niri", "msg", "action", "quit", "--skip-confirmation" })) break :blk true;
            break :blk runOk(alloc, &.{ "loginctl", "terminate-session", sys.getenv("XDG_SESSION_ID") orelse "self" });
        },
    };
}
