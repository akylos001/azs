//! AZS shell state: owns the panel, launcher, notification center, control
//! center, theme/config and wires them to the Wayland layer surfaces.
const std = @import("std");
const c = @import("c");
const sys = @import("sys.zig");
const wl = @import("wayland/client.zig");
const canvas_mod = @import("ui/canvas.zig");
const widgets = @import("ui/widgets.zig");
const font_mod = @import("ui/font.zig");
const theme_mod = @import("theme/theme.zig");
const config_mod = @import("config/config.zig");
const status = @import("panel/status.zig");
const panel_mod = @import("panel/panel.zig");
const launcher_mod = @import("launcher/launcher.zig");
const desktop = @import("launcher/desktop.zig");
const launch = @import("launcher/launch.zig");
const app_icons = @import("launcher/icons.zig");
const notif_ui = @import("notification/view.zig");
const store_mod = @import("notification/store.zig");
const dbus_server = @import("notification/dbus.zig");
const cc_ui = @import("control_center/view.zig");
const control = @import("control_center/control.zig");
const settings_ui = @import("settings/view.zig");
const metrics = @import("panel/metrics.zig");
const open_apps_mod = @import("panel/apps.zig");
const roll_mod = @import("ui/roll.zig");

pub const Rect = canvas_mod.Rect;
pub const Canvas = canvas_mod.Canvas;

pub const tag_wallpaper: u32 = 0;
pub const tag_panel: u32 = 1;
pub const tag_launcher: u32 = 2;
pub const tag_control: u32 = 3;
pub const tag_notifications: u32 = 4;
pub const tag_toasts: u32 = 5;
pub const tag_settings: u32 = 6;

pub const notif_grace_ms: i64 = 400;

/// Decides when the open notification panel closes because the pointer left it.
///
/// - Opening happens with the pointer on the bell in the bar, before it has
///   entered the panel, so nothing closes at open time.
/// - Once the pointer has entered the panel, leaving the panel closes it,
///   unless the pointer went back onto the bell.
/// - If the pointer leaves the bell without entering the panel (or moves along
///   the bar away from the bell), the panel closes after a short grace period
///   that lets the pointer cross the gap between the bar and the panel.
pub const NotifPointer = struct {
    entered: bool = false,
    on_popup: bool = false,
    on_panel: bool = false,
    on_bell: bool = false,
    grace_until: i64 = 0,

    pub fn reset(self: *NotifPointer) void {
        self.* = .{};
    }

    fn updateGrace(self: *NotifPointer, now: i64) void {
        if (self.on_popup or self.on_bell) {
            self.grace_until = 0;
        } else if (self.grace_until == 0) {
            self.grace_until = now + notif_grace_ms;
        }
    }

    pub fn popupEnter(self: *NotifPointer) void {
        self.entered = true;
        self.on_popup = true;
        self.grace_until = 0;
    }

    /// Returns true when the panel should close.
    pub fn popupLeave(self: *NotifPointer, now: i64) bool {
        self.on_popup = false;
        if (!self.entered) return false;
        if (self.on_bell) return false;
        // The matching panel-enter (if the pointer moved onto the bar) arrives
        // right after; give it the grace period instead of closing at once.
        self.grace_until = now + notif_grace_ms;
        return false;
    }

    pub fn panelMotion(self: *NotifPointer, on_bell: bool, now: i64) void {
        self.on_panel = true;
        self.on_bell = on_bell;
        if (on_bell) {
            self.grace_until = 0;
        } else if (!self.on_popup) {
            self.updateGrace(now);
        }
    }

    pub fn panelLeave(self: *NotifPointer, now: i64) void {
        self.on_panel = false;
        self.on_bell = false;
        if (!self.on_popup) self.updateGrace(now);
    }

    /// Returns true when the grace period expired with the pointer away.
    pub fn tick(self: *NotifPointer, now: i64) bool {
        if (self.grace_until == 0 or now < self.grace_until) return false;
        self.grace_until = 0;
        return !self.on_popup and !self.on_bell;
    }

    pub fn pending(self: *const NotifPointer) bool {
        return self.grace_until != 0;
    }
};

pub const Shell = struct {
    alloc: std.mem.Allocator,
    cfg: config_mod.Config,
    theme_mode: theme_mod.Mode,
    theme: theme_mod.Theme,
    font: font_mod.Font,
    client: ?*wl.Client = null,

    wallpaper: ?*wl.Surface = null,
    panel: ?*wl.Surface = null,
    launcher_surface: ?*wl.Surface = null,
    control_surface: ?*wl.Surface = null,
    notif_surface: ?*wl.Surface = null,
    toast_surface: ?*wl.Surface = null,

    apps: []desktop.App = &.{},
    launcher: launcher_mod.Launcher = .{},
    icon_cache: ?app_icons.Cache = null,
    settings_surface: ?*wl.Surface = null,
    settings_open: bool = false,
    settings: settings_ui.State = .{},
    settings_hits: settings_ui.Hits = .{},
    open_settings_on_start: bool = false,
    metrics: metrics.Sampler = .{},
    rolls: panel_mod.Rolls = .{},
    scale: f32 = 1,
    output_w: i32 = 0,
    output_h: i32 = 0,
    output_scale: i32 = 1,
    config_path: [512]u8 = @splat(0),
    config_path_len: usize = 0,
    title_buf: [128]u8 = @splat(0),
    title_len: usize = 0,
    net_label: [64]u8 = @splat(0),
    net_label_len: usize = 0,
    store: store_mod.Store,
    dbus: ?dbus_server.Server = null,
    cc: control.State = .{},

    battery: status.Battery = .{},
    network: status.Network = .{},
    volume: status.Volume = .{},
    workspaces: status.Workspaces = .{},
    open_apps: open_apps_mod.OpenApps = .{},
    /// Pointer bookkeeping for closing the notification panel when the pointer leaves it.
    notif_ptr: NotifPointer = .{},

    panel_hits: panel_mod.Hits = .{},
    cc_hits: cc_ui.Hits = .{},
    notif_hits: notif_ui.Hits = .{},
    toast_hits: notif_ui.ToastHits = .{},

    hover_panel: panel_mod.Target = .none,
    hover_launcher: ?usize = null,
    hover_cc: cc_ui.Target = .none,
    hover_notif: notif_ui.Target = .none,
    notif_scroll: usize = 0,

    launcher_open: bool = false,
    control_open: bool = false,
    notif_open: bool = false,
    open_launcher_on_start: bool = false,

    running: bool = true,
    last_status_ms: i64 = 0,
    last_clock_minute: u8 = 255,
    last_clock_second: u8 = 255,
    message: [96]u8 = @splat(0),
    message_len: usize = 0,
    message_until: i64 = 0,

    /// Layer-shell placement of the top bar.
    pub const PanelPlacement = struct { exclusive_zone: i32, margin_top: i32 };

    /// AZC places a layer with exclusive_zone >= 0 inside the usable area, which
    /// already excludes that layer's own reserved strip, so the bar ends up one
    /// bar height below the top edge. Compensate: reserve h via
    /// exclusive_zone 2h + margin -h, which puts the bar at y = 0 while windows
    /// still stay below it. Niri follows the protocol (margin 0, zone h).
    pub fn panelPlacement(h: i32, under_niri: bool) PanelPlacement {
        if (!under_niri and h > 0) return .{ .exclusive_zone = h * 2, .margin_top = -h };
        return .{ .exclusive_zone = h, .margin_top = 0 };
    }

    pub fn underNiri() bool {
        const v = sys.getenv("NIRI_SOCKET") orelse return false;
        return v.len > 0;
    }

    fn applyPanelPlacement(self: *Shell, s: *wl.Surface, h: i32) void {
        _ = self;
        const p = panelPlacement(h, underNiri());
        c.zwlr_layer_surface_v1_set_exclusive_zone(s.layer_surface, p.exclusive_zone);
        c.zwlr_layer_surface_v1_set_margin(s.layer_surface, p.margin_top, 0, 0, 0);
    }

    pub fn init(alloc: std.mem.Allocator, cfg: config_mod.Config, theme_override: ?theme_mod.Mode) Shell {
        const mode = theme_override orelse cfg.theme;
        var theme = theme_mod.Theme.resolve(mode, status.now().hour);
        theme.corner_radius = cfg.corner_radius;
        theme.corner_radius_small = @min(@divTrunc(cfg.corner_radius, 2), 10);
        if (cfg.accent) |a| theme.setAccent(a);
        var store = store_mod.Store.init(alloc);
        store.default_timeout_ms = cfg.notification_timeout_ms;
        return .{
            .alloc = alloc,
            .cfg = cfg,
            .theme_mode = mode,
            .theme = theme,
            .font = font_mod.Font.init(alloc, cfg.font_size, cfg.fontFamily()),
            .store = store,
        };
    }

    pub fn deinit(self: *Shell) void {
        if (self.dbus) |*d| d.stop();
        self.store.deinit();
        desktop.freeApps(self.alloc, self.apps);
        self.launcher.deinit(self.alloc);
        if (self.icon_cache) |*ic| ic.deinit();
        self.font.deinit();
    }

    pub fn loadApps(self: *Shell) void {
        if (self.apps.len > 0) desktop.freeApps(self.alloc, self.apps);
        const scanned: []desktop.App = desktop.scan(self.alloc) catch &.{};
        const list = self.alloc.alloc(desktop.App, scanned.len + 1) catch {
            self.apps = scanned;
            self.launcher.refilter(self.alloc, self.apps);
            return;
        };
        list[0] = .{
            .id = self.alloc.dupe(u8, "azs-settings") catch &.{},
            .name = self.alloc.dupe(u8, "系统设置") catch &.{},
            .generic_name = self.alloc.dupe(u8, "设置") catch &.{},
            .comment = self.alloc.dupe(u8, "AZRNOS 系统与设备设置") catch &.{},
            .exec = self.alloc.dupe(u8, "") catch &.{},
            .icon = self.alloc.dupe(u8, "preferences-system") catch &.{},
            .categories = self.alloc.dupe(u8, "Settings") catch &.{},
            .path = self.alloc.dupe(u8, "") catch &.{},
            .file = self.alloc.dupe(u8, "") catch &.{},
        };
        @memcpy(list[1..], scanned);
        if (scanned.len > 0) self.alloc.free(scanned);
        self.apps = list;
        self.launcher.refilter(self.alloc, self.apps);
    }

    pub fn refreshStatus(self: *Shell) void {
        self.battery = status.readBattery(self.alloc, "");
        self.network = status.readNetwork(self.alloc, "");
        self.volume = status.readVolume(self.alloc);
        if (status.readNiriWorkspaces(self.alloc)) |w| {
            self.workspaces = w;
        } else {
            self.workspaces = .{ .count = self.cfg.workspace_count, .active = self.workspaces.active, .known = false };
        }
        if (self.control_open) self.cc.refresh(self.alloc);
        self.metrics.sample(self.alloc);
        self.open_apps = open_apps_mod.scan(self.alloc, self.apps);
        self.refreshTitle();
        self.refreshNetworkLabel();
        self.last_status_ms = sys.monotonicMs();
    }

    fn refreshTitle(self: *Shell) void {
        self.title_len = 0;
        if (sys.getenv("NIRI_SOCKET") == null) return;
        const out = sys.runCapture(self.alloc, &.{ "niri", "msg", "-j", "focused-window" }, 800) orelse return;
        defer self.alloc.free(out);
        const title_key = "\"title\":";
        const i = std.mem.indexOf(u8, out, title_key) orelse return;
        var rest: []const u8 = out[i + title_key.len ..];
        rest = std.mem.trimStart(u8, rest, " ");
        if (rest.len == 0 or rest[0] != '"') return;
        rest = rest[1..];
        var n: usize = 0;
        var k: usize = 0;
        while (k < rest.len and rest[k] != '"' and n < self.title_buf.len) {
            if (rest[k] == '\\' and k + 1 < rest.len) k += 1;
            self.title_buf[n] = rest[k];
            n += 1;
            k += 1;
        }
        self.title_len = n;
    }

    fn refreshNetworkLabel(self: *Shell) void {
        self.net_label_len = 0;
        if (self.network.kind == .wifi) {
            if (sys.runCapture(self.alloc, &.{ "nmcli", "-t", "-f", "ACTIVE,SSID", "dev", "wifi" }, 1500)) |out| {
                defer self.alloc.free(out);
                var lines = std.mem.splitScalar(u8, out, '\n');
                while (lines.next()) |line| {
                    if (std.mem.startsWith(u8, line, "yes:")) {
                        const ssid = line[4..];
                        const n = @min(ssid.len, self.net_label.len);
                        @memcpy(self.net_label[0..n], ssid[0..n]);
                        self.net_label_len = n;
                        return;
                    }
                }
            }
        }
        const txt: []const u8 = switch (self.network.kind) {
            .offline => "未连接",
            .ethernet => self.network.iface(),
            .wifi => "Wi-Fi",
            .other => self.network.iface(),
        };
        const n = @min(txt.len, self.net_label.len);
        @memcpy(self.net_label[0..n], txt[0..n]);
        self.net_label_len = n;
    }

    pub fn setMessage(self: *Shell, msg: []const u8) void {
        const n = @min(msg.len, self.message.len);
        @memcpy(self.message[0..n], msg[0..n]);
        self.message_len = n;
        self.message_until = sys.monotonicMs() + 3000;
    }

    fn mark(self: *Shell, s: ?*wl.Surface) void {
        _ = self;
        if (s) |x| x.dirty = true;
    }

    pub fn setConfigPath(self: *Shell, path: []const u8) void {
        const n = @min(path.len, self.config_path.len);
        @memcpy(self.config_path[0..n], path[0..n]);
        self.config_path_len = n;
    }

    fn saveConfig(self: *Shell, cfg_key: []const u8, value: []const u8) void {
        if (self.config_path_len == 0) return;
        config_mod.saveKey(self.alloc, self.config_path[0..self.config_path_len], cfg_key, value) catch {};
    }

    pub fn detectOutput(self: *Shell) void {
        const client = self.client orelse return;
        var w: i32 = 0;
        var h: i32 = 0;
        var sc: i32 = 1;
        for (client.outputs.items) |o| {
            if (o.width > w) {
                w = o.width;
                h = o.height;
                sc = o.scale;
            }
        }
        if (w == 0) {
            if (self.panel) |ps| {
                w = ps.width;
                h = ps.height;
            }
        }
        self.output_w = w;
        self.output_h = h;
        self.output_scale = sc;
    }

    pub fn px(self: *const Shell, v: i32) i32 {
        return @intFromFloat(@round(@as(f32, @floatFromInt(v)) * self.scale));
    }

    fn logicalPointer(self: *const Shell, v: i32) i32 {
        if (self.scale == 1) return v;
        return @intFromFloat(@floor(@as(f32, @floatFromInt(v)) / self.scale));
    }

    /// Recomputes the effective scale and applies it to fonts, surfaces and sizes.
    pub fn applyScale(self: *Shell) void {
        const next = config_mod.effectiveScale(self.cfg.ui_scale, self.output_w, self.output_scale);
        self.scale = next;
        const buf_scale: i32 = @max(1, self.output_scale);
        const render_scale: f32 = next * @as(f32, @floatFromInt(buf_scale));
        const fs: u32 = @intFromFloat(@round(@as(f32, @floatFromInt(self.cfg.font_size)) * render_scale));
        self.font.setSize(@max(6, fs));
        self.font.ui_scale = render_scale;
        const icon_px: i32 = @intFromFloat(@round(@as(f32, @floatFromInt(app_icons.icon_size)) * render_scale));
        if (self.icon_cache) |*ic| ic.setSize(@max(8, icon_px));
        if (self.client) |cl| {
            cl.setBufferScale(buf_scale, render_scale);
        }
        self.applyPanelSize();
        self.resizePopups();
        if (self.client) |cl| cl.redrawAll();
    }

    fn applyPanelSize(self: *Shell) void {
        const s = self.panel orelse return;
        const h = self.px(self.cfg.bar_height);
        c.zwlr_layer_surface_v1_set_size(s.layer_surface, 0, @intCast(h));
        self.applyPanelPlacement(s, h);
        c.wl_surface_commit(s.wl_surface);
        s.dirty = true;
    }

    fn resizePopups(self: *Shell) void {
        if (self.control_surface) |s| {
            c.zwlr_layer_surface_v1_set_size(s.layer_surface, @intCast(self.px(cc_ui.width)), @intCast(self.px(cc_ui.height)));
            c.wl_surface_commit(s.wl_surface);
            s.dirty = true;
        }
        if (self.notif_surface) |s| {
            c.zwlr_layer_surface_v1_set_size(s.layer_surface, @intCast(self.px(notif_ui.center_width)), @intCast(self.px(notif_ui.center_height)));
            c.wl_surface_commit(s.wl_surface);
            s.dirty = true;
        }
        if (self.toast_surface) |s| s.dirty = true;
    }

    pub fn closeSettings(self: *Shell) void {
        if (!self.settings_open) return;
        if (self.settings_surface) |s| self.client.?.destroySurface(s);
        self.settings_surface = null;
        self.settings_open = false;
        self.mark(self.panel);
    }

    pub fn openSettings(self: *Shell, tab: settings_ui.Tab) void {
        const client = self.client orelse return;
        if (self.launcher_open) self.toggleLauncher();
        self.closeControl();
        self.closeNotifications();
        self.settings.tab = tab;
        self.settings.scroll = 0;
        self.settings.confirm = .none;
        if (self.settings_open) {
            self.mark(self.settings_surface);
            return;
        }
        self.settings.refresh(self.alloc);
        self.settings.output_w = self.output_w;
        self.settings.output_h = self.output_h;
        self.settings.output_scale = self.output_scale;
        self.settings_surface = client.createLayerSurface(tag_settings, .{
            .layer = .overlay,
            .anchor = wl.anchor_top | wl.anchor_bottom | wl.anchor_left | wl.anchor_right,
            .exclusive_zone = -1,
            .width = 0,
            .height = 0,
            .keyboard = .exclusive,
            .namespace = "azs-settings",
        }) catch return;
        self.settings_surface.?.ui_scale = self.scale * @as(f32, @floatFromInt(@max(1, self.output_scale)));
        self.settings_open = true;
        self.mark(self.panel);
    }

    pub fn toggleSettings(self: *Shell) void {
        if (self.settings_open) self.closeSettings() else self.openSettings(.display);
    }

    // ---- surfaces ----

    pub fn setupSurfaces(self: *Shell) !void {
        const client = self.client.?;
        if (self.cfg.wallpaper) {
            self.wallpaper = try client.createLayerSurface(tag_wallpaper, .{
                .layer = .background,
                .anchor = wl.anchor_top | wl.anchor_bottom | wl.anchor_left | wl.anchor_right,
                .exclusive_zone = -1,
                .namespace = "azs-wallpaper",
            });
        }
        self.panel = try client.createLayerSurface(tag_panel, .{
            .layer = .top,
            .anchor = wl.anchor_top | wl.anchor_left | wl.anchor_right,
            .height = self.cfg.bar_height,
            .exclusive_zone = panelPlacement(self.cfg.bar_height, underNiri()).exclusive_zone,
            .margin_top = panelPlacement(self.cfg.bar_height, underNiri()).margin_top,
            .namespace = "azs-panel",
        });
        self.detectOutput();
        self.applyScale();
        if (self.open_launcher_on_start) self.toggleLauncher();
        if (self.open_settings_on_start) self.openSettings(.display);
    }

    pub fn toggleLauncher(self: *Shell) void {
        const client = self.client orelse return;
        if (self.launcher_open) {
            if (self.launcher_surface) |s| client.destroySurface(s);
            self.launcher_surface = null;
            self.launcher_open = false;
            return;
        }
        self.closeControl();
        self.closeNotifications();
        self.closeSettings();
        self.loadApps();
        self.launcher.input.clear();
        self.launcher.refilter(self.alloc, self.apps);
        self.launcher.list.selected = 0;
        self.launcher.list.scroll = 0;
        self.launcher_surface = client.createLayerSurface(tag_launcher, .{
            .layer = .overlay,
            .anchor = wl.anchor_top | wl.anchor_bottom | wl.anchor_left | wl.anchor_right,
            .exclusive_zone = -1,
            .width = 0,
            .height = 0,
            .keyboard = .exclusive,
            .namespace = "azs-launcher",
        }) catch |e| {
            std.log.err("cannot open launcher: {s}", .{@errorName(e)});
            return;
        };
        self.launcher_open = true;
    }

    pub fn openTerminal(self: *Shell) void {
        if (self.launcher_open) self.toggleLauncher();
        launch.launchTerminal(self.alloc, self.cfg.terminalCmd()) catch |e| {
            std.log.warn("cannot open terminal: {s}", .{@errorName(e)});
            self.setMessage("未找到可用的终端");
        };
    }

    pub fn closeControl(self: *Shell) void {
        if (!self.control_open) return;
        if (self.control_surface) |s| self.client.?.destroySurface(s);
        self.control_surface = null;
        self.control_open = false;
    }

    pub fn toggleControl(self: *Shell) void {
        const client = self.client orelse return;
        if (self.control_open) return self.closeControl();
        if (self.launcher_open) self.toggleLauncher();
        self.closeNotifications();
        self.cc.refresh(self.alloc);
        self.control_surface = client.createLayerSurface(tag_control, .{
            .layer = .overlay,
            .anchor = wl.anchor_top | wl.anchor_right,
            .width = self.px(cc_ui.width),
            .height = self.px(cc_ui.height),
            .keyboard = .on_demand,
            .margin_top = 6,
            .margin_right = 6,
            .namespace = "azs-control-center",
        }) catch return;
        self.control_open = true;
    }

    pub fn closeNotifications(self: *Shell) void {
        self.notif_ptr.reset();
        if (!self.notif_open) return;
        if (self.notif_surface) |s| self.client.?.destroySurface(s);
        self.notif_surface = null;
        self.notif_open = false;
    }

    pub fn toggleNotifications(self: *Shell) void {
        const client = self.client orelse return;
        if (self.notif_open) return self.closeNotifications();
        if (self.launcher_open) self.toggleLauncher();
        self.closeControl();
        self.store.markAllRead();
        self.notif_scroll = 0;
        self.notif_surface = client.createLayerSurface(tag_notifications, .{
            .layer = .overlay,
            .anchor = wl.anchor_top | wl.anchor_right,
            .width = self.px(notif_ui.center_width),
            .height = self.px(notif_ui.center_height),
            .keyboard = .on_demand,
            .margin_top = 6,
            .margin_right = 6,
            .namespace = "azs-notifications",
        }) catch return;
        self.notif_open = true;
        self.notif_ptr.reset();
        // The click happened on the bell, so the pointer starts on the bell.
        self.notif_ptr.on_panel = true;
        self.notif_ptr.on_bell = self.hover_panel == .notifications;
    }

    pub fn updateToastsPublic(self: *Shell) void {
        self.updateToasts();
    }

    fn updateToasts(self: *Shell) void {
        const client = self.client orelse return;
        const active = if (self.notif_open) 0 else self.store.activeCount();
        if (active == 0) {
            if (self.toast_surface) |s| client.destroySurface(s);
            self.toast_surface = null;
            return;
        }
        const size = notif_ui.stackSize(active);
        const h = size.h;
        const w = size.w;
        const pw = self.px(w);
        const ph = self.px(h);
        if (self.toast_surface) |s| {
            if (s.logical_h != ph or s.logical_w != pw) {
                c.zwlr_layer_surface_v1_set_size(s.layer_surface, @intCast(pw), @intCast(ph));
                c.wl_surface_commit(s.wl_surface);
            }
            s.dirty = true;
            return;
        }
        self.toast_surface = client.createLayerSurface(tag_toasts, .{
            .layer = .overlay,
            .anchor = wl.anchor_top | wl.anchor_right,
            .width = self.px(w),
            .height = self.px(h),
            .margin_top = 0,
            .margin_right = 0,
            .namespace = "azs-toast",
        }) catch null;
    }

    fn resizeLauncher(self: *Shell) void {
        const s = self.launcher_surface orelse return;
        // Fullscreen overlay: the panel is centered while drawing.
        s.dirty = true;
    }

    // ---- drawing ----

    pub fn draw(ctx: *anyopaque, tag: u32, cv: *Canvas) void {
        const self: *Shell = @ptrCast(@alignCast(ctx));
        const cjk = self.font.supportsCjk();
        switch (tag) {
            tag_wallpaper => {
                cv.verticalGradient(cv.bounds(), self.theme.wallpaper_top, self.theme.wallpaper_bottom);
                // subtle accent glow
                cv.fillCircle(@divTrunc(cv.width * 3, 4), @divTrunc(cv.height, 3), @divTrunc(cv.height, 3), @import("ui/color.zig").withAlpha(self.theme.accent, 18));
                const label = "AZRNOS";
                const w = self.font.textWidth(label);
                _ = self.font.drawText(cv, cv.width - w - 32, cv.height - 28, label, @import("ui/color.zig").withAlpha(self.theme.foreground, 70));
            },
            tag_panel => {
                if (self.icon_cache == null) {
                    self.icon_cache = app_icons.Cache.init(self.alloc);
                    const icon_px: i32 = @intFromFloat(@round(@as(f32, @floatFromInt(app_icons.icon_size)) * self.scale * @as(f32, @floatFromInt(@max(1, self.output_scale)))));
                    self.icon_cache.?.setSize(@max(8, icon_px));
                }
                const msg: []const u8 = if (sys.monotonicMs() < self.message_until) self.message[0..self.message_len] else "";
                self.panel_hits = panel_mod.draw(.{
                    .cv = cv,
                    .font = &self.font,
                    .theme = &self.theme,
                    .clock = status.now(),
                    .show_seconds = self.cfg.show_seconds,
                    .clock_24h = self.cfg.clock_24h,
                    .cjk = cjk,
                    .battery = self.battery,
                    .network = self.network,
                    .volume = self.volume,
                    .unread = self.store.unreadCount(),
                    .dnd = self.store.dnd,
                    .launcher_open = self.launcher_open,
                    .control_open = self.control_open,
                    .notif_open = self.notif_open,
                    .hover = self.hover_panel,
                    .message = msg,
                    .cpu_percent = self.metrics.cpu,
                    .mem_percent = self.metrics.mem.usedPercent(),
                    .apps = self.apps,
                    .open_apps = self.open_apps.slice(),
                    .icon_cache = if (self.icon_cache) |*ic| ic else null,
                    .network_label = self.net_label[0..self.net_label_len],
                    .settings_open = self.settings_open,
                    .rolls = &self.rolls,
                    .now_ms = sys.monotonicMs(),
                });
            },
            tag_settings => {
                self.settings_hits = settings_ui.draw(.{
                    .cv = cv,
                    .font = &self.font,
                    .theme = &self.theme,
                    .state = &self.settings,
                    .cjk = cjk,
                    .scale_setting = self.cfg.ui_scale,
                    .effective_scale = self.scale,
                    .bar_height = self.cfg.bar_height,
                    .volume = self.volume,
                });
            },
            tag_launcher => {
                self.launcher.hover = self.hover_launcher;
                if (self.icon_cache == null) {
                    self.icon_cache = app_icons.Cache.init(self.alloc);
                    const icon_px: i32 = @intFromFloat(@round(@as(f32, @floatFromInt(app_icons.icon_size)) * self.scale * @as(f32, @floatFromInt(@max(1, self.output_scale)))));
                    self.icon_cache.?.setSize(@max(8, icon_px));
                }
                if (self.icon_cache) |*ic| self.launcher.icon_cache = ic;
                self.launcher.drawOverlay(self.alloc, cv, &self.font, &self.theme, self.apps, self.cfg.launcher_width);
            },
            tag_control => {
                self.cc_hits = cc_ui.draw(.{
                    .cv = cv,
                    .font = &self.font,
                    .theme = &self.theme,
                    .state = &self.cc,
                    .dnd = self.store.dnd,
                    .hover = self.hover_cc,
                    .cjk = cjk,
                });
            },
            tag_notifications => {
                self.notif_hits = notif_ui.drawCenter(cv, &self.font, &self.theme, &self.store, self.notif_scroll, self.hover_notif, cjk);
            },
            tag_toasts => {
                self.toast_hits = notif_ui.drawToasts(cv, &self.font, &self.theme, &self.store, sys.monotonicMs());
            },
            else => {},
        }
    }

    // ---- input ----

    pub fn pointerMotion(ctx: *anyopaque, tag: u32, px_: i32, py_: i32) void {
        const self: *Shell = @ptrCast(@alignCast(ctx));
        const x = self.logicalPointer(px_);
        const y = self.logicalPointer(py_);
        switch (tag) {
            tag_panel => {
                const t = self.panel_hits.hit(x, y);
                if (!std.meta.eql(t, self.hover_panel)) {
                    self.hover_panel = t;
                    self.mark(self.panel);
                }
                if (self.notif_open) self.notif_ptr.panelMotion(t == .notifications, sys.monotonicMs());
            },
            tag_launcher => {
                self.launcher.pointer = .{ x, y };
                const idx = self.launcher.indexAt(x, y);
                if (idx != self.hover_launcher) {
                    self.hover_launcher = idx;
                    if (idx) |i| self.launcher.list.selected = i;
                    self.mark(self.launcher_surface);
                }
            },
            tag_settings => {
                const t = self.settings_hits.hit(x, y);
                if (!std.meta.eql(t, self.settings.hover)) {
                    self.settings.hover = t;
                    self.mark(self.settings_surface);
                }
            },
            tag_control => {
                const t = self.cc_hits.hit(x, y);
                if (t != self.hover_cc) {
                    self.hover_cc = t;
                    self.mark(self.control_surface);
                }
            },
            tag_notifications => {
                self.notif_ptr.popupEnter();
                const t = self.notif_hits.hit(x, y);
                if (!std.meta.eql(t, self.hover_notif)) {
                    self.hover_notif = t;
                    self.mark(self.notif_surface);
                }
            },
            else => {},
        }
    }

    pub fn pointerLeave(ctx: *anyopaque, tag: u32) void {
        const self: *Shell = @ptrCast(@alignCast(ctx));
        switch (tag) {
            tag_panel => {
                self.hover_panel = .none;
                self.mark(self.panel);
                if (self.notif_open) self.notif_ptr.panelLeave(sys.monotonicMs());
            },
            tag_launcher => {
                self.hover_launcher = null;
                self.mark(self.launcher_surface);
            },
            tag_control => {
                self.hover_cc = .none;
                self.mark(self.control_surface);
            },
            tag_notifications => {
                self.hover_notif = .none;
                self.mark(self.notif_surface);
                if (self.notif_open) _ = self.notif_ptr.popupLeave(sys.monotonicMs());
            },
            else => {},
        }
    }

    pub fn pointerAxis(ctx: *anyopaque, tag: u32, dy: f64) void {
        const self: *Shell = @ptrCast(@alignCast(ctx));
        const dir: i32 = if (dy > 0) 1 else if (dy < 0) -1 else 0;
        if (tag == tag_settings) {
            const dir2: i32 = if (dy > 0) 1 else if (dy < 0) -1 else 0;
            self.settings.scroll = std.math.clamp(self.settings.scroll + dir2 * 30, 0, 400);
            self.mark(self.settings_surface);
        } else if (tag == tag_launcher) {
            self.launcher.wheel(dy);
            self.hover_launcher = self.launcher.hover;
            self.launcher.hover = self.hover_launcher;
            self.mark(self.launcher_surface);
        } else if (tag == tag_notifications) {
            const count = self.store.items.items.len;
            if (dir > 0 and self.notif_scroll + 1 < count) self.notif_scroll += 1;
            if (dir < 0 and self.notif_scroll > 0) self.notif_scroll -= 1;
            self.mark(self.notif_surface);
        } else if (tag == tag_panel) {
            if (self.hover_panel == .volume) {
                _ = control.volumeStep(self.alloc, dir < 0);
                self.volume = status.readVolume(self.alloc);
                self.mark(self.panel);
            }
        }
    }

    pub fn pointerButton(ctx: *anyopaque, tag: u32, px_: i32, py_: i32, button: wl.Button, pressed: bool) void {
        const self: *Shell = @ptrCast(@alignCast(ctx));
        const x = self.logicalPointer(px_);
        const y = self.logicalPointer(py_);
        if (!pressed) return;
        switch (tag) {
            tag_panel => {
                const t = self.panel_hits.hit(x, y);
                switch (t) {
                    .launcher => switch (panel_mod.launcherAction(button)) {
                        .toggle_menu => self.toggleLauncher(),
                        .open_terminal => self.openTerminal(),
                        .none => {},
                    },
                    .control => self.toggleControl(),
                    .settings => self.toggleSettings(),
                    .power => self.openSettings(.power),
                    .notifications => self.toggleNotifications(),
                    .volume => {
                        if (button == .right or button == .middle) {
                            _ = control.volumeToggleMute(self.alloc);
                        } else {
                            self.toggleControl();
                        }
                        self.volume = status.readVolume(self.alloc);
                    },
                    else => {
                        if (button == .right) self.toggleControl();
                    },
                }
                self.mark(self.panel);
            },
            tag_launcher => {
                if (button != .left) return;
                if (!self.launcher.panelContains(x, y)) {
                    self.toggleLauncher();
                    return;
                }
                if (self.launcher.indexAt(x, y)) |idx| {
                    self.launcher.list.selected = idx;
                    self.activateLauncher();
                }
            },
            tag_settings => self.clickSettings(x, y, button),
            tag_control => self.clickControl(x, y),
            tag_notifications => self.clickNotifications(x, y),
            tag_toasts => {
                if (self.toast_hits.closeAt(x, y)) |id| {
                    _ = self.store.dismiss(id);
                } else if (self.toast_hits.toastAt(x, y)) |_| {
                    self.toggleNotifications();
                }
                self.updateToasts();
            },
            else => {},
        }
    }

    fn clickSettings(self: *Shell, x: i32, y: i32, button: wl.Button) void {
        if (button != .left) return;
        if (!self.settings_hits.panel.contains(x, y)) {
            self.closeSettings();
            return;
        }
        const act = self.settings_hits.hit(x, y);
        const a = self.alloc;
        switch (act) {
            .tab => |t| {
                self.settings.tab = t;
                self.settings.scroll = 0;
                self.settings.confirm = .none;
            },
            .scale_auto => {
                self.cfg.ui_scale = 0;
                self.saveConfig("ui_scale", "auto");
                self.applyScale();
            },
            .scale => |k| {
                const v: f32 = switch (k) {
                    1 => 1.0,
                    2 => 1.5,
                    else => 2.0,
                };
                self.cfg.ui_scale = v;
                self.saveConfig("ui_scale", switch (k) {
                    1 => "1.0",
                    2 => "1.5",
                    else => "2.0",
                });
                self.applyScale();
            },
            .bar => |h| {
                self.cfg.bar_height = h;
                var buf: [8]u8 = undefined;
                self.saveConfig("bar_height", std.fmt.bufPrint(&buf, "{d}", .{h}) catch "36");
                self.applyPanelSize();
            },
            .theme_dark, .theme_light => {
                const dark = act == .theme_dark;
                self.theme = theme_mod.Theme.resolve(if (dark) .dark else .light, status.now().hour);
                self.theme.corner_radius = self.cfg.corner_radius;
                self.theme.corner_radius_small = @min(@divTrunc(self.cfg.corner_radius, 2), 10);
                if (self.cfg.accent) |ac| self.theme.setAccent(ac);
                self.theme_mode = self.theme.mode;
                self.cfg.theme = self.theme.mode;
                self.saveConfig("theme", if (dark) "dark" else "light");
                if (self.client) |cl| cl.redrawAll();
            },
            .wifi_toggle => {
                const on = self.settings.wifi != .on;
                if (sys.runCapture(a, &.{ "nmcli", "radio", "wifi", if (on) "on" else "off" }, 2000)) |o| a.free(o);
                self.settings.refresh(a);
            },
            .bt_toggle => {
                const on = self.settings.bt != .on;
                if (sys.runCapture(a, &.{ "bluetoothctl", "power", if (on) "on" else "off" }, 2000)) |o| a.free(o);
                self.settings.refresh(a);
            },
            .sink => |k| {
                if (k < self.settings.sinks.len) {
                    @import("settings/model.zig").setDefaultSink(a, self.settings.audio_backend, &self.settings.sinks.items[k]);
                    self.settings.audio_backend = @import("settings/model.zig").readSinks(a, &self.settings.sinks);
                    self.volume = status.readVolume(a);
                }
            },
            .volume_down => _ = control.volumeStep(a, false),
            .volume_up => _ = control.volumeStep(a, true),
            .volume_mute => _ = control.volumeToggleMute(a),
            .volume_slider => {
                const v = widgets.Slider.valueAt(self.settings_hits.volume_slider, x);
                _ = control.volumeSet(a, v);
            },
            .suspend_ => _ = control.sessionAction(a, .suspend_),
            .logout => {
                _ = control.sessionAction(a, .logout);
                self.running = false;
            },
            .reboot, .poweroff => {
                const now = sys.monotonicMs();
                if (std.meta.eql(self.settings.confirm, act) and now < self.settings.confirm_until) {
                    const cmd: []const []const u8 = if (act == .reboot) &.{ "systemctl", "reboot" } else &.{ "systemctl", "poweroff" };
                    if (sys.runCapture(a, cmd, 3000)) |o| a.free(o);
                    self.settings.confirm = .none;
                } else {
                    self.settings.confirm = act;
                    self.settings.confirm_until = now + 4000;
                }
            },
            .close, .none => {},
        }
        if (act == .volume_down or act == .volume_up or act == .volume_mute or act == .volume_slider) {
            self.volume = status.readVolume(a);
        }
        self.mark(self.settings_surface);
        self.mark(self.panel);
    }

    fn clickControl(self: *Shell, x: i32, y: i32) void {
        const t = self.cc_hits.hit(x, y);
        const a = self.alloc;
        switch (t) {
            .volume_down => _ = control.volumeStep(a, false),
            .volume_up => _ = control.volumeStep(a, true),
            .volume_mute => _ = control.volumeToggleMute(a),
            .volume_slider => {
                const v = widgets.Slider.valueAt(self.cc_hits.volume_slider, x);
                _ = control.volumeSet(a, v);
            },
            .brightness_down => _ = control.brightnessStep(a, &self.cc, false),
            .brightness_up => _ = control.brightnessStep(a, &self.cc, true),
            .brightness_slider => {
                const v = widgets.Slider.valueAt(self.cc_hits.brightness_slider, x);
                _ = control.brightnessSet(a, &self.cc, @max(v, 1));
            },
            .wifi => {
                if (!control.wifiToggle(a, &self.cc)) self.setMessage("nmcli 不可用");
            },
            .power_profile => {
                if (!control.powerProfileCycle(a, &self.cc)) self.setMessage("powerprofilesctl 不可用");
            },
            .theme => {
                self.theme = self.theme.toggled();
                self.theme_mode = self.theme.mode;
                if (self.client) |cl| cl.redrawAll();
            },
            .dnd => {
                self.store.dnd = !self.store.dnd;
                self.updateToasts();
            },
            .night_light => {
                self.cc.night_light = !self.cc.night_light;
                if (self.cc.night_light) {
                    if (sys.runCapture(a, &.{ "wlsunset", "-T", "3500" }, 500)) |o| a.free(o) else self.setMessage("夜览需要安装 wlsunset");
                }
            },
            .settings => self.openSettings(.display),
            .lock => _ = control.sessionAction(a, .lock),
            .suspend_ => _ = control.sessionAction(a, .suspend_),
            .logout => _ = control.sessionAction(a, .logout),
            .none => {},
        }
        self.cc.refresh(a);
        self.volume = self.cc.volume;
        self.mark(self.control_surface);
        self.mark(self.panel);
    }

    fn clickNotifications(self: *Shell, x: i32, y: i32) void {
        switch (self.notif_hits.hit(x, y)) {
            .clear_all => self.store.clearAll(),
            .dnd => self.store.dnd = !self.store.dnd,
            .close => |id| _ = self.store.remove(id),
            .item => |id| _ = self.store.dismiss(id),
            .none => {},
        }
        self.mark(self.notif_surface);
        self.mark(self.panel);
    }

    fn activateLauncher(self: *Shell) void {
        const q = std.mem.trim(u8, self.launcher.input.text(), " ");
        if (self.launcher.matches.len == 0) {
            if (q.len > 0) {
                launch.launchCommand(self.alloc, q) catch self.setMessage("命令执行失败");
            }
        } else {
            const sel = @min(self.launcher.list.selected, self.launcher.matches.len - 1);
            const app = &self.apps[self.launcher.matches[sel].index];
            if (std.mem.eql(u8, app.id, "azs-settings")) {
                if (self.launcher_open) self.toggleLauncher();
                self.openSettings(.display);
                self.mark(self.panel);
                return;
            }
            launch.launch(self.alloc, app, self.cfg.terminalCmd()) catch |e| {
                var buf: [96]u8 = undefined;
                self.setMessage(std.fmt.bufPrint(&buf, "启动失败：{s}", .{@errorName(e)}) catch "启动失败");
            };
        }
        if (self.launcher_open) self.toggleLauncher();
        self.mark(self.panel);
    }

    pub fn key(ctx: *anyopaque, tag: u32, keysym: u32, utf8: []const u8, ctrl: bool) void {
        const self: *Shell = @ptrCast(@alignCast(ctx));
        const K = struct {
            const Escape = 0xff1b;
            const Return = 0xff0d;
            const KP_Enter = 0xff8d;
            const BackSpace = 0xff08;
            const Up = 0xff52;
            const Down = 0xff54;
            const Tab = 0xff09;
            const Delete = 0xffff;
        };
        if (tag == tag_launcher) {
            switch (keysym) {
                K.Escape => self.toggleLauncher(),
                K.Return, K.KP_Enter => self.activateLauncher(),
                K.BackSpace => {
                    if (ctrl) self.launcher.input.clear() else self.launcher.input.backspace();
                    self.launcher.refilter(self.alloc, self.apps);
                    self.launcher.list.selected = 0;
                    self.launcher.list.scroll = 0;
                    self.resizeLauncher();
                },
                K.Up => {
                    self.launcher.move(-1);
                    self.mark(self.launcher_surface);
                },
                K.Down, K.Tab => {
                    self.launcher.move(1);
                    self.mark(self.launcher_surface);
                },
                else => {
                    if (ctrl and utf8.len == 1 and (utf8[0] == 'u' or utf8[0] == 0x15)) {
                        self.launcher.input.clear();
                    } else if (!ctrl and utf8.len > 0 and utf8[0] >= 0x20 and utf8[0] != 0x7f) {
                        self.launcher.input.insert(utf8);
                    } else return;
                    self.launcher.refilter(self.alloc, self.apps);
                    self.launcher.list.selected = 0;
                    self.launcher.list.scroll = 0;
                    self.resizeLauncher();
                },
            }
            return;
        }
        if (keysym == K.Escape) {
            if (tag == tag_settings) self.closeSettings();
            if (tag == tag_control) self.closeControl();
            if (tag == tag_notifications) self.closeNotifications();
        }
    }

    pub fn closed(ctx: *anyopaque, tag: u32) void {
        const self: *Shell = @ptrCast(@alignCast(ctx));
        switch (tag) {
            tag_launcher => {
                self.launcher_surface = null;
                self.launcher_open = false;
            },
            tag_control => {
                self.control_surface = null;
                self.control_open = false;
            },
            tag_notifications => {
                self.notif_surface = null;
                self.notif_open = false;
            },
            tag_toasts => self.toast_surface = null,
            tag_settings => {
                self.settings_surface = null;
                self.settings_open = false;
            },
            else => self.running = false,
        }
    }

    // ---- periodic work ----

    pub fn tick(self: *Shell) i32 {
        const now = sys.monotonicMs();
        var changed = false;
        if (self.notif_open and self.notif_ptr.tick(now)) {
            self.closeNotifications();
            self.mark(self.panel);
            self.updateToasts();
        }
        if (self.store.tick(now)) {
            changed = true;
            if (self.dbus) |*d| d.flushClosed();
        }
        if (now - self.last_status_ms >= 2000) {
            self.refreshStatus();
            changed = true;
        }
        const clk = status.now();
        if (self.cfg.show_seconds) {
            if (clk.second != self.last_clock_second) {
                self.last_clock_second = clk.second;
                changed = true;
            }
        } else if (clk.minute != self.last_clock_minute) {
            self.last_clock_minute = clk.minute;
            changed = true;
        }
        if (self.message_len > 0 and now >= self.message_until) {
            self.message_len = 0;
            changed = true;
        }
        if (self.theme_mode == .auto) {
            const t = theme_mod.Theme.resolve(.auto, clk.hour);
            if (t.mode != self.theme.mode) {
                self.theme = t;
                if (self.client) |cl| cl.redrawAll();
            }
        }
        if (changed) {
            self.mark(self.panel);
            self.updateToasts();
        }
        var timeout: i32 = 1000;
        if (self.notif_open and self.notif_ptr.pending()) timeout = @min(timeout, 50);
        if (self.store.nextExpiryIn(now)) |e| {
            const clamped = std.math.clamp(e, 0, 1000);
            timeout = @intCast(@min(@as(i64, timeout), clamped + 20));
        }
        // While a toast slides in or a status-bar number rolls, redraw at ~60 fps.
        // When idle nothing animates, so the loop keeps its normal 1 s cadence.
        if (notif_ui.slideAnimating(&self.store, now) or self.rolls.animating(now)) {
            self.mark(self.toast_surface);
            self.mark(self.panel);
            timeout = @min(timeout, 16);
            return @max(timeout, 8);
        }
        return @max(timeout, 50);
    }
};
