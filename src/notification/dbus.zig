//! freedesktop.org Desktop Notifications server (org.freedesktop.Notifications)
//! implemented with libdbus on the session bus.
const std = @import("std");
const c = @import("c");
const store_mod = @import("store.zig");

pub const Server = struct {
    conn: ?*c.DBusConnection = null,
    store: *store_mod.Store,
    owned: bool = false,
    dirty: bool = false,

    pub fn start(store: *store_mod.Store) Server {
        var self = Server{ .store = store };
        var err_storage: [64]u8 align(8) = undefined;
        const err: *c.DBusError = @ptrCast(&err_storage);
        c.dbus_error_init(err);
        defer c.dbus_error_free(err);
        const conn = c.dbus_bus_get_private(c.DBUS_BUS_SESSION, err) orelse return self;
        c.dbus_connection_set_exit_on_disconnect(conn, 0);
        self.conn = conn;
        return self;
    }

    /// Registers the object path. Must be called once the Server is at its
    /// final memory location, because libdbus stores the pointer as user data.
    pub fn bind(self: *Server) void {
        const conn = self.conn orelse return;
        const vt = c.DBusObjectPathVTable{
            .unregister_function = null,
            .message_function = handleMessage,
        };
        if (c.dbus_connection_register_object_path(conn, "/org/freedesktop/Notifications", &vt, self) == 0) return;
        var err_storage: [64]u8 align(8) = undefined;
        const err: *c.DBusError = @ptrCast(&err_storage);
        c.dbus_error_init(err);
        defer c.dbus_error_free(err);
        const rc = c.dbus_bus_request_name(conn, "org.freedesktop.Notifications", c.DBUS_NAME_FLAG_DO_NOT_QUEUE, err);
        self.owned = rc == c.DBUS_REQUEST_NAME_REPLY_PRIMARY_OWNER or rc == c.DBUS_REQUEST_NAME_REPLY_ALREADY_OWNER;
    }

    pub fn stop(self: *Server) void {
        if (self.conn) |conn| {
            if (self.owned) {
                var err_storage: [64]u8 align(8) = undefined;
                const err: *c.DBusError = @ptrCast(&err_storage);
                c.dbus_error_init(err);
                _ = c.dbus_bus_release_name(conn, "org.freedesktop.Notifications", err);
                c.dbus_error_free(err);
            }
            c.dbus_connection_close(conn);
            c.dbus_connection_unref(conn);
        }
        self.conn = null;
    }

    pub fn fd(self: *Server) ?c_int {
        const conn = self.conn orelse return null;
        var f: c_int = -1;
        if (c.dbus_connection_get_unix_fd(conn, &f) == 0) return null;
        return f;
    }

    /// Dispatches pending D-Bus messages. Returns true if notifications changed.
    pub fn dispatch(self: *Server) bool {
        const conn = self.conn orelse return false;
        self.dirty = false;
        _ = c.dbus_connection_read_write(conn, 0);
        while (c.dbus_connection_dispatch(conn) == c.DBUS_DISPATCH_DATA_REMAINS) {}
        self.emitClosed();
        return self.dirty;
    }

    fn emitClosed(self: *Server) void {
        const conn = self.conn orelse return;
        for (self.store.closed.items) |cl| {
            const sig = c.dbus_message_new_signal("/org/freedesktop/Notifications", "org.freedesktop.Notifications", "NotificationClosed") orelse continue;
            var id: u32 = cl.id;
            var reason: u32 = @backingInt(cl.reason);
            _ = c.dbus_message_append_args(sig, @as(c_int, c.DBUS_TYPE_UINT32), &id, @as(c_int, c.DBUS_TYPE_UINT32), &reason, @as(c_int, c.DBUS_TYPE_INVALID));
            _ = c.dbus_connection_send(conn, sig, null);
            c.dbus_message_unref(sig);
        }
        self.store.closed.clearRetainingCapacity();
        _ = c.dbus_connection_flush(conn);
    }

    pub fn flushClosed(self: *Server) void {
        self.emitClosed();
    }
};

fn replyError(conn: ?*c.DBusConnection, msg: ?*c.DBusMessage, name: [*:0]const u8, text: [*:0]const u8) void {
    const r = c.dbus_message_new_error(msg, name, text) orelse return;
    _ = c.dbus_connection_send(conn, r, null);
    c.dbus_message_unref(r);
}

fn appendString(msg: ?*c.DBusMessage, s: [*:0]const u8) void {
    var p: [*:0]const u8 = s;
    _ = c.dbus_message_append_args(msg, @as(c_int, c.DBUS_TYPE_STRING), &p, @as(c_int, c.DBUS_TYPE_INVALID));
}

fn handleNotify(self: *Server, conn: ?*c.DBusConnection, msg: ?*c.DBusMessage) void {
    var it: c.DBusMessageIter = undefined;
    if (c.dbus_message_iter_init(msg, &it) == 0) return replyError(conn, msg, "org.freedesktop.DBus.Error.InvalidArgs", "missing arguments");
    var app_name: [*c]const u8 = "";
    var replaces: u32 = 0;
    var summary: [*c]const u8 = "";
    var body: [*c]const u8 = "";
    var timeout: i32 = -1;
    if (c.dbus_message_iter_get_arg_type(&it) != c.DBUS_TYPE_STRING) return replyError(conn, msg, "org.freedesktop.DBus.Error.InvalidArgs", "bad signature");
    c.dbus_message_iter_get_basic(&it, @ptrCast(&app_name));
    if (c.dbus_message_iter_next(&it) == 0 or c.dbus_message_iter_get_arg_type(&it) != c.DBUS_TYPE_UINT32) return replyError(conn, msg, "org.freedesktop.DBus.Error.InvalidArgs", "bad signature");
    c.dbus_message_iter_get_basic(&it, @ptrCast(&replaces));
    _ = c.dbus_message_iter_next(&it); // app_icon
    if (c.dbus_message_iter_next(&it) == 0 or c.dbus_message_iter_get_arg_type(&it) != c.DBUS_TYPE_STRING) return replyError(conn, msg, "org.freedesktop.DBus.Error.InvalidArgs", "bad signature");
    c.dbus_message_iter_get_basic(&it, @ptrCast(&summary));
    if (c.dbus_message_iter_next(&it) == 0 or c.dbus_message_iter_get_arg_type(&it) != c.DBUS_TYPE_STRING) return replyError(conn, msg, "org.freedesktop.DBus.Error.InvalidArgs", "bad signature");
    c.dbus_message_iter_get_basic(&it, @ptrCast(&body));
    _ = c.dbus_message_iter_next(&it); // actions
    var urgency: store_mod.Urgency = .normal;
    if (c.dbus_message_iter_next(&it) != 0 and c.dbus_message_iter_get_arg_type(&it) == c.DBUS_TYPE_ARRAY) {
        var dict: c.DBusMessageIter = undefined;
        c.dbus_message_iter_recurse(&it, &dict);
        while (c.dbus_message_iter_get_arg_type(&dict) == c.DBUS_TYPE_DICT_ENTRY) {
            var entry: c.DBusMessageIter = undefined;
            c.dbus_message_iter_recurse(&dict, &entry);
            var key: [*c]const u8 = "";
            if (c.dbus_message_iter_get_arg_type(&entry) == c.DBUS_TYPE_STRING) {
                c.dbus_message_iter_get_basic(&entry, @ptrCast(&key));
                const key_s: []const u8 = if (key != null) std.mem.span(@as([*:0]const u8, @ptrCast(key))) else "";
                if (std.mem.eql(u8, key_s, "urgency")) {
                    _ = c.dbus_message_iter_next(&entry);
                    if (c.dbus_message_iter_get_arg_type(&entry) == c.DBUS_TYPE_VARIANT) {
                        var v: c.DBusMessageIter = undefined;
                        c.dbus_message_iter_recurse(&entry, &v);
                        if (c.dbus_message_iter_get_arg_type(&v) == c.DBUS_TYPE_BYTE) {
                            var u: u8 = 1;
                            c.dbus_message_iter_get_basic(&v, @ptrCast(&u));
                            urgency = switch (u) {
                                0 => .low,
                                2 => .critical,
                                else => .normal,
                            };
                        }
                    }
                }
            }
            _ = c.dbus_message_iter_next(&dict);
        }
    }
    if (c.dbus_message_iter_next(&it) != 0 and c.dbus_message_iter_get_arg_type(&it) == c.DBUS_TYPE_INT32) {
        c.dbus_message_iter_get_basic(&it, @ptrCast(&timeout));
    }
    const t: i64 = if (timeout < 0) 0 else if (timeout == 0) -1 else timeout;
    const cstr = struct {
        fn f(p: [*c]const u8) []const u8 {
            return if (p != null) std.mem.span(@as([*:0]const u8, @ptrCast(p))) else "";
        }
    }.f;
    const id = self.store.notify(
        cstr(app_name),
        replaces,
        cstr(summary),
        cstr(body),
        urgency,
        t,
        @import("../sys.zig").monotonicMs(),
    ) catch return replyError(conn, msg, "org.freedesktop.DBus.Error.NoMemory", "out of memory");
    self.dirty = true;
    const reply = c.dbus_message_new_method_return(msg) orelse return;
    var rid: u32 = id;
    _ = c.dbus_message_append_args(reply, @as(c_int, c.DBUS_TYPE_UINT32), &rid, @as(c_int, c.DBUS_TYPE_INVALID));
    _ = c.dbus_connection_send(conn, reply, null);
    c.dbus_message_unref(reply);
}

fn handleMessage(conn: ?*c.DBusConnection, msg: ?*c.DBusMessage, data: ?*anyopaque) callconv(.c) c.DBusHandlerResult {
    const self: *Server = @ptrCast(@alignCast(data.?));
    if (c.dbus_message_get_type(msg) != c.DBUS_MESSAGE_TYPE_METHOD_CALL) return c.DBUS_HANDLER_RESULT_NOT_YET_HANDLED;
    if (c.dbus_message_has_interface(msg, "org.freedesktop.DBus.Introspectable") != 0 and c.dbus_message_has_member(msg, "Introspect") != 0) {
        const reply = c.dbus_message_new_method_return(msg) orelse return c.DBUS_HANDLER_RESULT_NEED_MEMORY;
        appendString(reply, introspect_xml);
        _ = c.dbus_connection_send(conn, reply, null);
        c.dbus_message_unref(reply);
        return c.DBUS_HANDLER_RESULT_HANDLED;
    }
    if (c.dbus_message_has_interface(msg, "org.freedesktop.DBus.Peer") != 0) {
        if (c.dbus_message_has_member(msg, "Ping") != 0) {
            const reply = c.dbus_message_new_method_return(msg) orelse return c.DBUS_HANDLER_RESULT_NEED_MEMORY;
            _ = c.dbus_connection_send(conn, reply, null);
            c.dbus_message_unref(reply);
            return c.DBUS_HANDLER_RESULT_HANDLED;
        }
    }
    if (c.dbus_message_has_member(msg, "GetServerInformation") != 0) {
        const reply = c.dbus_message_new_method_return(msg) orelse return c.DBUS_HANDLER_RESULT_NEED_MEMORY;
        appendString(reply, "azs");
        appendString(reply, "AZRNOS");
        appendString(reply, (@import("build_options").version ++ .{0})[0..@import("build_options").version.len :0]);
        appendString(reply, "1.2");
        _ = c.dbus_connection_send(conn, reply, null);
        c.dbus_message_unref(reply);
        return c.DBUS_HANDLER_RESULT_HANDLED;
    }
    if (c.dbus_message_has_member(msg, "GetCapabilities") != 0) {
        const reply = c.dbus_message_new_method_return(msg) orelse return c.DBUS_HANDLER_RESULT_NEED_MEMORY;
        var arr: c.DBusMessageIter = undefined;
        var sub: c.DBusMessageIter = undefined;
        c.dbus_message_iter_init_append(reply, &arr);
        _ = c.dbus_message_iter_open_container(&arr, c.DBUS_TYPE_ARRAY, "s", &sub);
        const caps = [_][*:0]const u8{ "body", "persistence", "actions" };
        for (caps) |cap| {
            var p: [*:0]const u8 = cap;
            _ = c.dbus_message_iter_append_basic(&sub, c.DBUS_TYPE_STRING, @ptrCast(&p));
        }
        _ = c.dbus_message_iter_close_container(&arr, &sub);
        _ = c.dbus_connection_send(conn, reply, null);
        c.dbus_message_unref(reply);
        return c.DBUS_HANDLER_RESULT_HANDLED;
    }
    if (c.dbus_message_has_member(msg, "CloseNotification") != 0) {
        var id: u32 = 0;
        var err_storage: [64]u8 align(8) = undefined;
        const err: *c.DBusError = @ptrCast(&err_storage);
        c.dbus_error_init(err);
        defer c.dbus_error_free(err);
        if (c.dbus_message_get_args(msg, err, @as(c_int, c.DBUS_TYPE_UINT32), &id, @as(c_int, c.DBUS_TYPE_INVALID)) == 0) {
            replyError(conn, msg, "org.freedesktop.DBus.Error.InvalidArgs", "expected uint32");
            return c.DBUS_HANDLER_RESULT_HANDLED;
        }
        _ = self.store.close(id, .closed_by_call);
        self.dirty = true;
        const reply = c.dbus_message_new_method_return(msg) orelse return c.DBUS_HANDLER_RESULT_NEED_MEMORY;
        _ = c.dbus_connection_send(conn, reply, null);
        c.dbus_message_unref(reply);
        return c.DBUS_HANDLER_RESULT_HANDLED;
    }
    if (c.dbus_message_has_member(msg, "Notify") != 0) {
        handleNotify(self, conn, msg);
        return c.DBUS_HANDLER_RESULT_HANDLED;
    }
    return c.DBUS_HANDLER_RESULT_NOT_YET_HANDLED;
}

const introspect_xml =
    \\<!DOCTYPE node PUBLIC "-//freedesktop//DTD D-BUS Object Introspection 1.0//EN" "http://www.freedesktop.org/standards/dbus/1.0/introspect.dtd">
    \\<node>
    \\  <interface name="org.freedesktop.Notifications">
    \\    <method name="GetCapabilities"><arg type="as" direction="out"/></method>
    \\    <method name="Notify">
    \\      <arg type="s" direction="in"/><arg type="u" direction="in"/><arg type="s" direction="in"/>
    \\      <arg type="s" direction="in"/><arg type="s" direction="in"/><arg type="as" direction="in"/>
    \\      <arg type="a{sv}" direction="in"/><arg type="i" direction="in"/><arg type="u" direction="out"/>
    \\    </method>
    \\    <method name="CloseNotification"><arg type="u" direction="in"/></method>
    \\    <method name="GetServerInformation">
    \\      <arg type="s" direction="out"/><arg type="s" direction="out"/><arg type="s" direction="out"/><arg type="s" direction="out"/>
    \\    </method>
    \\    <signal name="NotificationClosed"><arg type="u"/><arg type="u"/></signal>
    \\    <signal name="ActionInvoked"><arg type="u"/><arg type="s"/></signal>
    \\  </interface>
    \\</node>
;
