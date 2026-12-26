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

pub const Rect = canvas_mod.Rect;
pub const Canvas = canvas_mod.Canvas;

pub const tag_wallpaper: u32 = 0;
pub const tag_panel: u32 = 1;
pub const tag_launcher: u32 = 2;
pub const tag_control: u32 = 3;
pub const tag_notifications: u32 = 4;
pub const tag_toasts: u32 = 5;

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
    store: store_mod.Store,
    dbus: ?dbus_server.Server = null,
    cc: control.State = .{},

    battery: status.Battery = .{},
    network: status.Network = .{},
    volume: status.Volume = .{},
    workspaces: status.Workspaces = .{},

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

    pub fn init(alloc: std.mem.Allocator, cfg: config_mod.Config, theme_override: ?theme_mod.Mode) Shell {
        const mode = theme_override orelse cfg.theme;
        var theme = theme_mod.Theme.resolve(mode, status.now().hour);
        theme.corner_radius = cfg.corner_radius;
        theme.corner_radius_small = @min(cfg.corner_radius, 7);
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
        self.apps = desktop.scan(self.alloc) catch &.{};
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
        self.last_status_ms = sys.monotonicMs();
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
            .exclusive_zone = self.cfg.bar_height,
            .namespace = "azs-panel",
        });
        if (self.open_launcher_on_start) self.toggleLauncher();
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
            .width = cc_ui.width,
            .height = cc_ui.height,
            .keyboard = .on_demand,
            .margin_top = 6,
            .margin_right = 6,
            .namespace = "azs-control-center",
        }) catch return;
        self.control_open = true;
    }

    pub fn closeNotifications(self: *Shell) void {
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
            .width = notif_ui.center_width,
            .height = notif_ui.center_height,
            .keyboard = .on_demand,
            .margin_top = 6,
            .margin_right = 6,
            .namespace = "azs-notifications",
        }) catch return;
        self.notif_open = true;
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
        const n: i32 = @intCast(@min(active, notif_ui.max_toasts));
        const h = n * notif_ui.toast_height + (n - 1) * 8;
        if (self.toast_surface) |s| {
            if (s.height != h) {
                c.zwlr_layer_surface_v1_set_size(s.layer_surface, notif_ui.toast_width, @intCast(h));
                c.wl_surface_commit(s.wl_surface);
            }
            s.dirty = true;
            return;
        }
        self.toast_surface = client.createLayerSurface(tag_toasts, .{
            .layer = .overlay,
            .anchor = wl.anchor_top | wl.anchor_right,
            .width = notif_ui.toast_width,
            .height = h,
            .margin_top = 6,
            .margin_right = 6,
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
                    .workspaces = self.workspaces,
                    .unread = self.store.unreadCount(),
                    .dnd = self.store.dnd,
                    .launcher_open = self.launcher_open,
                    .control_open = self.control_open,
                    .notif_open = self.notif_open,
                    .hover = self.hover_panel,
                    .message = msg,
                });
            },
            tag_launcher => {
                self.launcher.hover = self.hover_launcher;
                if (self.icon_cache == null) self.icon_cache = app_icons.Cache.init(self.alloc);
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
                self.toast_hits = notif_ui.drawToasts(cv, &self.font, &self.theme, &self.store);
            },
            else => {},
        }
    }

    // ---- input ----

    pub fn pointerMotion(ctx: *anyopaque, tag: u32, x: i32, y: i32) void {
        const self: *Shell = @ptrCast(@alignCast(ctx));
        switch (tag) {
            tag_panel => {
                const t = self.panel_hits.hit(x, y);
                if (!std.meta.eql(t, self.hover_panel)) {
                    self.hover_panel = t;
                    self.mark(self.panel);
                }
            },
            tag_launcher => {
                const idx = self.launcher.indexAt(x, y);
                if (idx != self.hover_launcher) {
                    self.hover_launcher = idx;
                    if (idx) |i| self.launcher.list.selected = i;
                    self.mark(self.launcher_surface);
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
            },
            else => {},
        }
    }

    pub fn pointerAxis(ctx: *anyopaque, tag: u32, dy: f64) void {
        const self: *Shell = @ptrCast(@alignCast(ctx));
        const dir: i32 = if (dy > 0) 1 else if (dy < 0) -1 else 0;
        if (tag == tag_launcher) {
            self.launcher.wheel(dy);
            self.hover_launcher = null;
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

    pub fn pointerButton(ctx: *anyopaque, tag: u32, x: i32, y: i32, button: wl.Button, pressed: bool) void {
        const self: *Shell = @ptrCast(@alignCast(ctx));
        if (!pressed) return;
        switch (tag) {
            tag_panel => {
                const t = self.panel_hits.hit(x, y);
                switch (t) {
                    .launcher => self.toggleLauncher(),
                    .control => self.toggleControl(),
                    .notifications => self.toggleNotifications(),
                    .volume => {
                        if (button == .right or button == .middle) {
                            _ = control.volumeToggleMute(self.alloc);
                        } else {
                            self.toggleControl();
                        }
                        self.volume = status.readVolume(self.alloc);
                    },
                    .workspace => |i| {
                        if (!self.workspaces.known) self.workspaces.active = i + 1;
                        var buf: [16]u8 = undefined;
                        const idx = std.fmt.bufPrint(&buf, "{d}", .{i + 1}) catch "1";
                        if (sys.getenv("NIRI_SOCKET") != null) {
                            if (sys.runCapture(self.alloc, &.{ "niri", "msg", "action", "focus-workspace", idx }, 1000)) |o| self.alloc.free(o);
                            self.refreshStatus();
                        }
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
                if (!control.wifiToggle(a, &self.cc)) self.setMessage("nmcli unavailable");
            },
            .power_profile => {
                if (!control.powerProfileCycle(a, &self.cc)) self.setMessage("powerprofilesctl unavailable");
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
                    if (sys.runCapture(a, &.{ "wlsunset", "-T", "3500" }, 500)) |o| a.free(o) else self.setMessage("install wlsunset for night light");
                }
            },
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
                launch.launchCommand(self.alloc, q) catch self.setMessage("command failed");
            }
        } else {
            const sel = @min(self.launcher.list.selected, self.launcher.matches.len - 1);
            const app = &self.apps[self.launcher.matches[sel].index];
            launch.launch(self.alloc, app, self.cfg.terminalCmd()) catch |e| {
                var buf: [96]u8 = undefined;
                self.setMessage(std.fmt.bufPrint(&buf, "launch failed: {s}", .{@errorName(e)}) catch "launch failed");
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
            else => self.running = false,
        }
    }

    // ---- periodic work ----

    pub fn tick(self: *Shell) i32 {
        const now = sys.monotonicMs();
        var changed = false;
        if (self.store.tick(now)) {
            changed = true;
            self.dbus.?.flushClosed();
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
        if (self.store.nextExpiryIn(now)) |e| timeout = @intCast(@min(@as(i64, timeout), e + 20));
        return @max(timeout, 50);
    }
};
