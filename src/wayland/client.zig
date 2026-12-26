//! Wayland client for AZS: connects to the compositor (Niri or AZC), binds
//! wl_compositor, wl_shm, wl_seat, wl_output and zwlr_layer_shell_v1, and
//! manages layer surfaces backed by double-buffered wl_shm (ARGB8888) buffers.
const std = @import("std");
const c = @import("c");
const sys = @import("../sys.zig");
const canvas_mod = @import("../ui/canvas.zig");

pub const log = std.log.scoped(.azs_wayland);

pub const Layer = enum(u32) { background = 0, bottom = 1, top = 2, overlay = 3 };

pub const anchor_top: u32 = 1;
pub const anchor_bottom: u32 = 2;
pub const anchor_left: u32 = 4;
pub const anchor_right: u32 = 8;

pub const KeyboardMode = enum(u32) { none = 0, exclusive = 1, on_demand = 2 };

pub const Button = enum { left, right, middle, other };

/// Events delivered to the shell. `tag` identifies the surface.
pub const Events = struct {
    ctx: *anyopaque,
    draw: *const fn (ctx: *anyopaque, tag: u32, cv: *canvas_mod.Canvas) void,
    pointer_motion: *const fn (ctx: *anyopaque, tag: u32, x: i32, y: i32) void,
    pointer_button: *const fn (ctx: *anyopaque, tag: u32, x: i32, y: i32, button: Button, pressed: bool) void,
    pointer_axis: *const fn (ctx: *anyopaque, tag: u32, dy: f64) void,
    pointer_leave: *const fn (ctx: *anyopaque, tag: u32) void,
    key: *const fn (ctx: *anyopaque, tag: u32, keysym: u32, utf8: []const u8, ctrl: bool) void,
    closed: *const fn (ctx: *anyopaque, tag: u32) void,
};

const Buffer = struct {
    wl_buffer: ?*c.wl_buffer = null,
    data: []align(std.heap.page_size_min) u8 = &.{},
    width: i32 = 0,
    height: i32 = 0,
    busy: bool = false,

    fn destroy(self: *Buffer) void {
        if (self.wl_buffer) |b| c.wl_buffer_destroy(b);
        if (self.data.len > 0) _ = sys.c.munmap(self.data.ptr, self.data.len);
        self.* = .{};
    }
};

pub const Surface = struct {
    client: *Client,
    tag: u32,
    wl_surface: *c.wl_surface,
    layer_surface: *c.zwlr_layer_surface_v1,
    /// Physical buffer dimensions (logical * buffer_scale).
    width: i32 = 0,
    height: i32 = 0,
    /// Logical dimensions last configured by the compositor.
    logical_w: i32 = 0,
    logical_h: i32 = 0,
    buffer_scale: i32 = 1,
    configured: bool = false,
    dirty: bool = true,
    mapped: bool = false,
    ui_scale: f32 = 1,
    buffers: [2]Buffer = .{ .{}, .{} },
    pixels: []canvas_mod.Color = &.{},

    pub fn requestRedraw(self: *Surface) void {
        self.dirty = true;
    }

    fn ensureSize(self: *Surface, w: i32, h: i32) !void {
        if (self.pixels.len == @as(usize, @intCast(w * h)) and self.width == w and self.height == h) return;
        if (self.pixels.len > 0) self.client.alloc.free(self.pixels);
        self.pixels = try self.client.alloc.alloc(canvas_mod.Color, @intCast(w * h));
        for (&self.buffers) |*b| b.destroy();
        self.width = w;
        self.height = h;
    }

    fn createBuffer(self: *Surface, b: *Buffer) !void {
        const stride = self.width * 4;
        const size: usize = @intCast(stride * self.height);
        const fd = sys.c.memfd_create("azs-shm", 1);
        if (fd < 0) return error.MemfdFailed;
        defer _ = sys.c.close(fd);
        if (sys.c.ftruncate(fd, @intCast(size)) != 0) return error.TruncateFailed;
        const mem = sys.c.mmap(null, size, 1 | 2, 1, fd, 0);
        if (@intFromPtr(mem) == std.math.maxInt(usize)) return error.MmapFailed;
        const pool = c.wl_shm_create_pool(self.client.shm, fd, @intCast(size)) orelse return error.PoolFailed;
        defer c.wl_shm_pool_destroy(pool);
        const wl_buffer = c.wl_shm_pool_create_buffer(pool, 0, self.width, self.height, stride, c.WL_SHM_FORMAT_ARGB8888) orelse return error.BufferFailed;
        _ = c.wl_buffer_add_listener(wl_buffer, &buffer_listener, b);
        b.* = .{
            .wl_buffer = wl_buffer,
            .data = @as([*]align(std.heap.page_size_min) u8, @ptrCast(@alignCast(mem)))[0..size],
            .width = self.width,
            .height = self.height,
        };
    }

    pub fn render(self: *Surface) void {
        if (!self.configured or !self.mapped or self.width <= 0 or self.height <= 0) return;
        var chosen: ?*Buffer = null;
        for (&self.buffers) |*b| {
            if (!b.busy) {
                chosen = b;
                break;
            }
        }
        const b = chosen orelse return; // both busy; redraw on release
        if (b.wl_buffer == null) self.createBuffer(b) catch |e| {
            std.log.err("cannot create shm buffer: {s}", .{@errorName(e)});
            return;
        };
        var cv = canvas_mod.Canvas.initScaled(self.pixels, self.width, self.height, self.ui_scale);
        cv.clear(0x00000000);
        self.client.events.draw(self.client.events.ctx, self.tag, &cv);
        const dst = std.mem.bytesAsSlice(u32, b.data[0..@intCast(self.width * self.height * 4)]);
        cv.copyPremultiplied(dst);
        c.wl_surface_set_buffer_scale(self.wl_surface, @max(1, self.buffer_scale));
        c.wl_surface_attach(self.wl_surface, b.wl_buffer, 0, 0);
        c.wl_surface_damage_buffer(self.wl_surface, 0, 0, self.width, self.height);
        c.wl_surface_commit(self.wl_surface);
        b.busy = true;
        self.dirty = false;
    }

    pub fn destroy(self: *Surface) void {
        for (&self.buffers) |*b| b.destroy();
        if (self.pixels.len > 0) self.client.alloc.free(self.pixels);
        c.zwlr_layer_surface_v1_destroy(self.layer_surface);
        c.wl_surface_destroy(self.wl_surface);
        self.client.alloc.destroy(self);
    }
};

const buffer_listener = c.wl_buffer_listener{
    .release = bufferRelease,
};

fn bufferRelease(data: ?*anyopaque, _: ?*c.wl_buffer) callconv(.c) void {
    const b: *Buffer = @ptrCast(@alignCast(data.?));
    b.busy = false;
}

const layer_listener = c.zwlr_layer_surface_v1_listener{
    .configure = layerConfigure,
    .closed = layerClosed,
};

fn layerConfigure(data: ?*anyopaque, ls: ?*c.zwlr_layer_surface_v1, serial: u32, w: u32, h: u32) callconv(.c) void {
    const s: *Surface = @ptrCast(@alignCast(data.?));
    c.zwlr_layer_surface_v1_ack_configure(ls, serial);
    const lw: i32 = if (w == 0) @max(1, s.logical_w) else @intCast(w);
    const lh: i32 = if (h == 0) @max(1, s.logical_h) else @intCast(h);
    s.logical_w = lw;
    s.logical_h = lh;
    const bs = @max(1, s.buffer_scale);
    s.ensureSize(@max(1, lw * bs), @max(1, lh * bs)) catch return;
    s.configured = true;
    s.dirty = true;
}

fn layerClosed(data: ?*anyopaque, _: ?*c.zwlr_layer_surface_v1) callconv(.c) void {
    const s: *Surface = @ptrCast(@alignCast(data.?));
    s.client.events.closed(s.client.events.ctx, s.tag);
}

pub const OutputInfo = struct {
    output: *c.wl_output,
    name: u32,
    scale: i32 = 1,
    width: i32 = 0,
    height: i32 = 0,
};

pub const Client = struct {
    alloc: std.mem.Allocator,
    events: Events,
    display: *c.wl_display,
    registry: *c.wl_registry,
    compositor: ?*c.wl_compositor = null,
    shm: ?*c.wl_shm = null,
    seat: ?*c.wl_seat = null,
    layer_shell: ?*c.zwlr_layer_shell_v1 = null,
    layer_shell_version: u32 = 1,
    pointer: ?*c.wl_pointer = null,
    keyboard: ?*c.wl_keyboard = null,
    outputs: std.ArrayList(*OutputInfo) = .empty,
    ui_scale: f32 = 1,
    buffer_scale: i32 = 1,
    surfaces: std.ArrayList(*Surface) = .empty,
    argb_supported: bool = false,

    pointer_surface: ?*Surface = null,
    pointer_x: i32 = 0,
    pointer_y: i32 = 0,
    keyboard_surface: ?*Surface = null,

    xkb_ctx: ?*c.xkb_context = null,
    xkb_keymap: ?*c.xkb_keymap = null,
    xkb_state: ?*c.xkb_state = null,

    disconnected: bool = false,

    pub fn connect(alloc: std.mem.Allocator, events: Events) !*Client {
        const display = c.wl_display_connect(null) orelse return error.NoWaylandDisplay;
        errdefer c.wl_display_disconnect(display);
        const registry = c.wl_display_get_registry(display) orelse return error.NoRegistry;
        const self = try alloc.create(Client);
        self.* = .{ .alloc = alloc, .events = events, .display = display, .registry = registry };
        _ = c.wl_registry_add_listener(registry, &registry_listener, self);
        _ = c.wl_display_roundtrip(display);
        _ = c.wl_display_roundtrip(display);
        if (self.compositor == null) return error.NoCompositor;
        if (self.shm == null) return error.NoShm;
        if (self.layer_shell == null) return error.NoLayerShell;
        self.xkb_ctx = c.xkb_context_new(c.XKB_CONTEXT_NO_FLAGS);
        return self;
    }

    pub fn disconnect(self: *Client) void {
        for (self.surfaces.items) |s| s.destroy();
        self.surfaces.deinit(self.alloc);
        if (self.xkb_state) |s| c.xkb_state_unref(s);
        if (self.xkb_keymap) |k| c.xkb_keymap_unref(k);
        if (self.xkb_ctx) |x| c.xkb_context_unref(x);
        if (self.pointer) |p| c.wl_pointer_destroy(p);
        if (self.keyboard) |k| c.wl_keyboard_destroy(k);
        for (self.outputs.items) |o| self.alloc.destroy(o);
        self.outputs.deinit(self.alloc);
        c.wl_display_disconnect(self.display);
        self.alloc.destroy(self);
    }

    pub const SurfaceOptions = struct {
        layer: Layer = .top,
        anchor: u32 = 0,
        width: i32 = 0,
        height: i32 = 0,
        exclusive_zone: i32 = 0,
        keyboard: KeyboardMode = .none,
        namespace: [*:0]const u8 = "azs",
        output: ?*c.wl_output = null,
        margin_top: i32 = 0,
        margin_right: i32 = 0,
        margin_bottom: i32 = 0,
        margin_left: i32 = 0,
    };

    pub fn createLayerSurface(self: *Client, tag: u32, opts: SurfaceOptions) !*Surface {
        const wl_surface = c.wl_compositor_create_surface(self.compositor) orelse return error.SurfaceFailed;
        const ls = c.zwlr_layer_shell_v1_get_layer_surface(self.layer_shell, wl_surface, opts.output, @backingInt(opts.layer), opts.namespace) orelse return error.LayerSurfaceFailed;
        const s = try self.alloc.create(Surface);
        s.* = .{
            .client = self,
            .tag = tag,
            .ui_scale = self.ui_scale,
            .buffer_scale = self.buffer_scale,
            .wl_surface = wl_surface,
            .layer_surface = ls,
            .logical_w = opts.width,
            .logical_h = opts.height,
            .width = opts.width * @max(1, self.buffer_scale),
            .height = opts.height * @max(1, self.buffer_scale),
            .mapped = true,
        };
        _ = c.zwlr_layer_surface_v1_add_listener(ls, &layer_listener, s);
        c.zwlr_layer_surface_v1_set_size(ls, @intCast(@max(0, opts.width)), @intCast(@max(0, opts.height)));
        c.zwlr_layer_surface_v1_set_anchor(ls, opts.anchor);
        c.zwlr_layer_surface_v1_set_exclusive_zone(ls, opts.exclusive_zone);
        c.zwlr_layer_surface_v1_set_margin(ls, opts.margin_top, opts.margin_right, opts.margin_bottom, opts.margin_left);
        var kb = opts.keyboard;
        if (kb == .on_demand and self.layer_shell_version < 4) kb = .exclusive;
        c.zwlr_layer_surface_v1_set_keyboard_interactivity(ls, @backingInt(kb));
        c.wl_surface_commit(wl_surface);
        try self.surfaces.append(self.alloc, s);
        return s;
    }

    pub fn destroySurface(self: *Client, s: *Surface) void {
        if (self.pointer_surface == s) self.pointer_surface = null;
        if (self.keyboard_surface == s) self.keyboard_surface = null;
        for (self.surfaces.items, 0..) |x, i| {
            if (x == s) {
                _ = self.surfaces.orderedRemove(i);
                break;
            }
        }
        s.destroy();
    }

    pub fn setKeyboard(self: *Client, s: *Surface, mode: KeyboardMode) void {
        var kb = mode;
        if (kb == .on_demand and self.layer_shell_version < 4) kb = .exclusive;
        c.zwlr_layer_surface_v1_set_keyboard_interactivity(s.layer_surface, @backingInt(kb));
        c.wl_surface_commit(s.wl_surface);
    }

    pub fn fd(self: *Client) c_int {
        return c.wl_display_get_fd(self.display);
    }

    pub fn setBufferScale(self: *Client, buf_scale: i32, render_scale: f32) void {
        const bs = @max(1, buf_scale);
        self.buffer_scale = bs;
        self.ui_scale = render_scale;
        for (self.surfaces.items) |s| {
            s.buffer_scale = bs;
            s.ui_scale = render_scale;
            if (s.logical_w > 0 and s.logical_h > 0) {
                s.ensureSize(@max(1, s.logical_w * bs), @max(1, s.logical_h * bs)) catch {};
            }
            s.dirty = true;
        }
    }

    /// Returns a short diagnostic string describing the Wayland display error, if any.
    pub fn formatDisconnectReason(self: *const Client, buf: []u8) []const u8 {
        const err = c.wl_display_get_error(self.display);
        if (err == 0) return "compositor closed connection";
        if (err == @backingInt(std.posix.E.PROTO)) {
            var iface: ?*const c.wl_interface = null;
            var obj_id: u32 = 0;
            const code = c.wl_display_get_protocol_error(self.display, &iface, &obj_id);
            const name: []const u8 = if (iface) |inf| std.mem.span(@as([*:0]const u8, @ptrCast(inf.*.name))) else "unknown";
            return std.fmt.bufPrint(buf, "Wayland protocol error on {s}@{d} code={d}", .{ name, obj_id, code }) catch "Wayland protocol error";
        }
        return std.fmt.bufPrint(buf, "Wayland display error errno={d}", .{err}) catch "Wayland display error";
    }

    /// Prepares to poll: flush outgoing requests. Returns false on disconnect.
    pub fn prepareRead(self: *Client) bool {
        while (c.wl_display_prepare_read(self.display) != 0) {
            if (c.wl_display_dispatch_pending(self.display) < 0) {
                self.disconnected = true;
                return false;
            }
        }
        if (c.wl_display_flush(self.display) < 0) {
            const e = std.c._errno().*;
            if (e != @backingInt(std.posix.E.AGAIN) and e != @backingInt(std.posix.E.PIPE)) {
                c.wl_display_cancel_read(self.display);
                self.disconnected = true;
                return false;
            }
        }
        return true;
    }

    pub fn readAndDispatch(self: *Client) void {
        if (c.wl_display_read_events(self.display) < 0) self.disconnected = true;
        if (c.wl_display_dispatch_pending(self.display) < 0) self.disconnected = true;
    }

    pub fn cancelRead(self: *Client) void {
        c.wl_display_cancel_read(self.display);
    }

    pub fn flush(self: *Client) void {
        _ = c.wl_display_flush(self.display);
    }

    pub fn renderDirty(self: *Client) void {
        for (self.surfaces.items) |s| {
            if (s.dirty) s.render();
        }
    }

    pub fn redrawAll(self: *Client) void {
        for (self.surfaces.items) |s| s.dirty = true;
    }

    fn surfaceFromWl(self: *Client, ws: ?*c.wl_surface) ?*Surface {
        const target = ws orelse return null;
        for (self.surfaces.items) |s| if (s.wl_surface == target) return s;
        return null;
    }
};

// ---- registry ----

const registry_listener = c.wl_registry_listener{
    .global = registryGlobal,
    .global_remove = registryRemove,
};

fn registryGlobal(data: ?*anyopaque, registry: ?*c.wl_registry, name: u32, iface: [*c]const u8, version: u32) callconv(.c) void {
    const self: *Client = @ptrCast(@alignCast(data.?));
    const iname = std.mem.span(@as([*:0]const u8, @ptrCast(iface)));
    if (std.mem.eql(u8, iname, "wl_compositor")) {
        self.compositor = @ptrCast(c.wl_registry_bind(registry, name, &c.wl_compositor_interface, @min(version, 4)));
    } else if (std.mem.eql(u8, iname, "wl_shm")) {
        self.shm = @ptrCast(c.wl_registry_bind(registry, name, &c.wl_shm_interface, 1));
        _ = c.wl_shm_add_listener(self.shm, &shm_listener, self);
    } else if (std.mem.eql(u8, iname, "wl_seat")) {
        if (self.seat == null) {
            self.seat = @ptrCast(c.wl_registry_bind(registry, name, &c.wl_seat_interface, @min(version, 5)));
            _ = c.wl_seat_add_listener(self.seat, &seat_listener, self);
        }
    } else if (std.mem.eql(u8, iname, "wl_output")) {
        const out: *c.wl_output = @ptrCast(c.wl_registry_bind(registry, name, &c.wl_output_interface, @min(version, 3)));
        const info = self.alloc.create(OutputInfo) catch return;
        info.* = .{ .output = out, .name = name };
        self.outputs.append(self.alloc, info) catch {
            self.alloc.destroy(info);
            return;
        };
        _ = c.wl_output_add_listener(out, &output_listener, info);
    } else if (std.mem.eql(u8, iname, "zwlr_layer_shell_v1")) {
        const v = @min(version, 4);
        self.layer_shell = @ptrCast(c.wl_registry_bind(registry, name, &c.zwlr_layer_shell_v1_interface, v));
        self.layer_shell_version = v;
    }
}

fn registryRemove(_: ?*anyopaque, _: ?*c.wl_registry, _: u32) callconv(.c) void {}

const shm_listener = c.wl_shm_listener{ .format = shmFormat };

fn shmFormat(data: ?*anyopaque, _: ?*c.wl_shm, format: u32) callconv(.c) void {
    const self: *Client = @ptrCast(@alignCast(data.?));
    if (format == c.WL_SHM_FORMAT_ARGB8888) self.argb_supported = true;
}

// ---- seat / pointer / keyboard ----

const seat_listener = c.wl_seat_listener{
    .capabilities = seatCapabilities,
    .name = seatName,
};

fn seatCapabilities(data: ?*anyopaque, seat: ?*c.wl_seat, caps: u32) callconv(.c) void {
    const self: *Client = @ptrCast(@alignCast(data.?));
    if (caps & c.WL_SEAT_CAPABILITY_POINTER != 0 and self.pointer == null) {
        self.pointer = c.wl_seat_get_pointer(seat);
        _ = c.wl_pointer_add_listener(self.pointer, &pointer_listener, self);
    }
    if (caps & c.WL_SEAT_CAPABILITY_KEYBOARD != 0 and self.keyboard == null) {
        self.keyboard = c.wl_seat_get_keyboard(seat);
        _ = c.wl_keyboard_add_listener(self.keyboard, &keyboard_listener, self);
    }
}

fn seatName(_: ?*anyopaque, _: ?*c.wl_seat, _: [*c]const u8) callconv(.c) void {}

const pointer_listener = c.wl_pointer_listener{
    .enter = pointerEnter,
    .leave = pointerLeave,
    .motion = pointerMotion,
    .button = pointerButton,
    .axis = pointerAxis,
    .frame = pointerFrame,
    .axis_source = pointerAxisSource,
    .axis_stop = pointerAxisStop,
    .axis_discrete = pointerAxisDiscrete,
};

fn fixedToInt(v: c.wl_fixed_t) i32 {
    return @divTrunc(v, 256);
}

fn pointerEnter(data: ?*anyopaque, _: ?*c.wl_pointer, _: u32, surface: ?*c.wl_surface, x: c.wl_fixed_t, y: c.wl_fixed_t) callconv(.c) void {
    const self: *Client = @ptrCast(@alignCast(data.?));
    self.pointer_surface = self.surfaceFromWl(surface);
    self.pointer_x = fixedToInt(x);
    self.pointer_y = fixedToInt(y);
    if (self.pointer_surface) |s| self.events.pointer_motion(self.events.ctx, s.tag, self.pointer_x, self.pointer_y);
}

fn pointerLeave(data: ?*anyopaque, _: ?*c.wl_pointer, _: u32, _: ?*c.wl_surface) callconv(.c) void {
    const self: *Client = @ptrCast(@alignCast(data.?));
    if (self.pointer_surface) |s| self.events.pointer_leave(self.events.ctx, s.tag);
    self.pointer_surface = null;
}

fn pointerMotion(data: ?*anyopaque, _: ?*c.wl_pointer, _: u32, x: c.wl_fixed_t, y: c.wl_fixed_t) callconv(.c) void {
    const self: *Client = @ptrCast(@alignCast(data.?));
    self.pointer_x = fixedToInt(x);
    self.pointer_y = fixedToInt(y);
    if (self.pointer_surface) |s| self.events.pointer_motion(self.events.ctx, s.tag, self.pointer_x, self.pointer_y);
}

fn pointerButton(data: ?*anyopaque, _: ?*c.wl_pointer, _: u32, _: u32, button: u32, state: u32) callconv(.c) void {
    const self: *Client = @ptrCast(@alignCast(data.?));
    const b: Button = switch (button) {
        0x110 => .left,
        0x111 => .right,
        0x112 => .middle,
        else => .other,
    };
    if (self.pointer_surface) |s| self.events.pointer_button(self.events.ctx, s.tag, self.pointer_x, self.pointer_y, b, state == c.WL_POINTER_BUTTON_STATE_PRESSED);
}

fn pointerAxis(data: ?*anyopaque, _: ?*c.wl_pointer, _: u32, axis: u32, value: c.wl_fixed_t) callconv(.c) void {
    const self: *Client = @ptrCast(@alignCast(data.?));
    if (axis != c.WL_POINTER_AXIS_VERTICAL_SCROLL) return;
    if (self.pointer_surface) |s| self.events.pointer_axis(self.events.ctx, s.tag, @as(f64, @floatFromInt(value)) / 256.0);
}

fn pointerFrame(_: ?*anyopaque, _: ?*c.wl_pointer) callconv(.c) void {}
fn pointerAxisSource(_: ?*anyopaque, _: ?*c.wl_pointer, _: u32) callconv(.c) void {}
fn pointerAxisStop(_: ?*anyopaque, _: ?*c.wl_pointer, _: u32, _: u32) callconv(.c) void {}
fn pointerAxisDiscrete(_: ?*anyopaque, _: ?*c.wl_pointer, _: u32, _: i32) callconv(.c) void {}

const keyboard_listener = c.wl_keyboard_listener{
    .keymap = keyboardKeymap,
    .enter = keyboardEnter,
    .leave = keyboardLeave,
    .key = keyboardKey,
    .modifiers = keyboardModifiers,
    .repeat_info = keyboardRepeatInfo,
};

fn keyboardKeymap(data: ?*anyopaque, _: ?*c.wl_keyboard, format: u32, fd: i32, size: u32) callconv(.c) void {
    const self: *Client = @ptrCast(@alignCast(data.?));
    defer _ = sys.c.close(fd);
    if (format != c.WL_KEYBOARD_KEYMAP_FORMAT_XKB_V1) return;
    const ctx = self.xkb_ctx orelse return;
    const mem = sys.c.mmap(null, size, 1, 2, fd, 0); // PROT_READ, MAP_PRIVATE
    if (@intFromPtr(mem) == std.math.maxInt(usize)) return;
    defer _ = sys.c.munmap(@ptrCast(@alignCast(mem)), size);
    const str: [*:0]const u8 = @ptrCast(mem);
    const keymap = c.xkb_keymap_new_from_string(ctx, str, c.XKB_KEYMAP_FORMAT_TEXT_V1, c.XKB_KEYMAP_COMPILE_NO_FLAGS) orelse return;
    const state = c.xkb_state_new(keymap) orelse {
        c.xkb_keymap_unref(keymap);
        return;
    };
    if (self.xkb_state) |s| c.xkb_state_unref(s);
    if (self.xkb_keymap) |k| c.xkb_keymap_unref(k);
    self.xkb_keymap = keymap;
    self.xkb_state = state;
}

fn keyboardEnter(data: ?*anyopaque, _: ?*c.wl_keyboard, _: u32, surface: ?*c.wl_surface, _: ?*c.wl_array) callconv(.c) void {
    const self: *Client = @ptrCast(@alignCast(data.?));
    self.keyboard_surface = self.surfaceFromWl(surface);
}

fn keyboardLeave(data: ?*anyopaque, _: ?*c.wl_keyboard, _: u32, _: ?*c.wl_surface) callconv(.c) void {
    const self: *Client = @ptrCast(@alignCast(data.?));
    self.keyboard_surface = null;
}

fn keyboardKey(data: ?*anyopaque, _: ?*c.wl_keyboard, _: u32, _: u32, key: u32, state: u32) callconv(.c) void {
    const self: *Client = @ptrCast(@alignCast(data.?));
    if (state != c.WL_KEYBOARD_KEY_STATE_PRESSED) return;
    const xs = self.xkb_state orelse return;
    const keycode = key + 8;
    const sym = c.xkb_state_key_get_one_sym(xs, keycode);
    var buf: [32]u8 = undefined;
    const n = c.xkb_state_key_get_utf8(xs, keycode, &buf, buf.len);
    const text: []const u8 = if (n > 0) buf[0..@intCast(@min(n, buf.len - 1))] else "";
    const ctrl = c.xkb_state_mod_name_is_active(xs, c.XKB_MOD_NAME_CTRL, c.XKB_STATE_MODS_EFFECTIVE) > 0;
    const target = self.keyboard_surface orelse return;
    self.events.key(self.events.ctx, target.tag, sym, text, ctrl);
}

fn keyboardModifiers(data: ?*anyopaque, _: ?*c.wl_keyboard, _: u32, depressed: u32, latched: u32, locked: u32, group: u32) callconv(.c) void {
    const self: *Client = @ptrCast(@alignCast(data.?));
    if (self.xkb_state) |s| _ = c.xkb_state_update_mask(s, depressed, latched, locked, 0, 0, group);
}

fn keyboardRepeatInfo(_: ?*anyopaque, _: ?*c.wl_keyboard, _: i32, _: i32) callconv(.c) void {}

fn outputGeometry(_: ?*anyopaque, _: ?*c.wl_output, _: i32, _: i32, _: i32, _: i32, _: i32, _: [*c]const u8, _: [*c]const u8, _: i32) callconv(.c) void {}
fn outputMode(data: ?*anyopaque, _: ?*c.wl_output, flags: u32, width: i32, height: i32, _: i32) callconv(.c) void {
    const o: *OutputInfo = @ptrCast(@alignCast(data.?));
    if (flags & c.WL_OUTPUT_MODE_CURRENT != 0 or o.width == 0) {
        o.width = width;
        o.height = height;
    }
}
fn outputDone(_: ?*anyopaque, _: ?*c.wl_output) callconv(.c) void {}
fn outputScale(data: ?*anyopaque, _: ?*c.wl_output, factor: i32) callconv(.c) void {
    const o: *OutputInfo = @ptrCast(@alignCast(data.?));
    o.scale = @max(1, factor);
}
const output_listener = c.wl_output_listener{
    .geometry = outputGeometry,
    .mode = outputMode,
    .done = outputDone,
    .scale = outputScale,
};
