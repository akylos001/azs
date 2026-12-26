//! Small libc-backed OS helpers shared by all AZS modules.
//! Using libc directly keeps the code independent of std.Io API churn.
const std = @import("std");

pub const c = struct {
    pub extern "c" fn getenv(name: [*:0]const u8) ?[*:0]u8;
    pub extern "c" fn fork() c_int;
    pub extern "c" fn get_current_dir_name() ?[*:0]u8;
    pub extern "c" fn free(ptr: ?*anyopaque) void;
    pub extern "c" fn setsid() c_int;
    pub extern "c" fn execvp(file: [*:0]const u8, argv: [*:null]const ?[*:0]const u8) c_int;
    pub extern "c" fn _exit(code: c_int) noreturn;
    pub extern "c" fn getuid() u32;
    pub extern "c" fn time(t: ?*i64) i64;
    pub extern "c" fn localtime_r(t: *const i64, tm: *Tm) ?*Tm;
    pub extern "c" fn signal(sig: c_int, handler: usize) usize;
    pub extern "c" fn close(fd: c_int) c_int;
    pub extern "c" fn read(fd: c_int, buf: [*]u8, n: usize) isize;
    pub extern "c" fn write(fd: c_int, buf: [*]const u8, n: usize) isize;
    pub extern "c" fn open(path: [*:0]const u8, flags: c_int, ...) c_int;
    pub extern "c" fn pipe(fds: *[2]c_int) c_int;
    pub extern "c" fn dup2(a: c_int, b: c_int) c_int;
    pub extern "c" fn waitpid(pid: c_int, status: ?*c_int, options: c_int) c_int;
    pub extern "c" fn socket(domain: c_int, t: c_int, proto: c_int) c_int;
    pub extern "c" fn connect(fd: c_int, addr: *const anyopaque, len: u32) c_int;
    pub extern "c" fn memfd_create(name: [*:0]const u8, flags: c_uint) c_int;
    pub extern "c" fn ftruncate(fd: c_int, len: i64) c_int;
    pub extern "c" fn mmap(addr: ?*anyopaque, len: usize, prot: c_int, flags: c_int, fd: c_int, off: i64) *anyopaque;
    pub extern "c" fn munmap(addr: *anyopaque, len: usize) c_int;
    pub extern "c" fn poll(fds: [*]PollFd, n: usize, timeout: c_int) c_int;
    pub extern "c" fn mkdir(path: [*:0]const u8, mode: c_uint) c_int;
    pub extern "c" fn access(path: [*:0]const u8, mode: c_int) c_int;
    pub extern "c" fn opendir(path: [*:0]const u8) ?*anyopaque;
    pub extern "c" fn readdir(dir: *anyopaque) ?*Dirent;
    pub extern "c" fn closedir(dir: *anyopaque) c_int;
    pub extern "c" fn chdir(path: [*:0]const u8) c_int;
};

pub const Tm = extern struct {
    sec: c_int,
    min: c_int,
    hour: c_int,
    mday: c_int,
    mon: c_int,
    year: c_int,
    wday: c_int,
    yday: c_int,
    isdst: c_int,
    gmtoff: c_long,
    zone: ?[*:0]const u8,
};

pub const Dirent = extern struct {
    ino: u64,
    off: i64,
    reclen: u16,
    type: u8,
    name: [256]u8,
};

pub const PollFd = extern struct {
    fd: c_int,
    events: i16,
    revents: i16,
};

pub const POLLIN: i16 = 1;
pub const POLLHUP: i16 = 0x10;
pub const POLLERR: i16 = 8;

pub fn getenv(name: [*:0]const u8) ?[]const u8 {
    const v = c.getenv(name) orelse return null;
    const s = std.mem.span(v);
    if (s.len == 0) return null;
    return s;
}

/// Reads a whole file (works for sysfs files whose size is reported as 0).
pub fn readFile(alloc: std.mem.Allocator, path: []const u8, max: usize) ![]u8 {
    var buf: [std.fs.max_path_bytes]u8 = undefined;
    if (path.len >= buf.len) return error.NameTooLong;
    @memcpy(buf[0..path.len], path);
    buf[path.len] = 0;
    const fd = c.open(@ptrCast(&buf), 0); // O_RDONLY
    if (fd < 0) return error.FileNotFound;
    defer _ = c.close(fd);
    var list: std.ArrayList(u8) = .empty;
    errdefer list.deinit(alloc);
    var chunk: [4096]u8 = undefined;
    while (list.items.len < max) {
        const n = c.read(fd, &chunk, chunk.len);
        if (n < 0) return error.ReadFailed;
        if (n == 0) break;
        try list.appendSlice(alloc, chunk[0..@intCast(n)]);
    }
    return list.toOwnedSlice(alloc);
}

/// Reads a file and returns trimmed contents in a caller buffer, or null.
pub fn readSmall(path: []const u8, buf: []u8) ?[]const u8 {
    var pbuf: [std.fs.max_path_bytes]u8 = undefined;
    if (path.len >= pbuf.len) return null;
    @memcpy(pbuf[0..path.len], path);
    pbuf[path.len] = 0;
    const fd = c.open(@ptrCast(&pbuf), 0);
    if (fd < 0) return null;
    defer _ = c.close(fd);
    var total: usize = 0;
    while (total < buf.len) {
        const n = c.read(fd, buf[total..].ptr, buf.len - total);
        if (n <= 0) break;
        total += @intCast(n);
    }
    return std.mem.trim(u8, buf[0..total], " \t\r\n");
}

pub fn writeFile(path: []const u8, data: []const u8) !void {
    var pbuf: [std.fs.max_path_bytes]u8 = undefined;
    if (path.len >= pbuf.len) return error.NameTooLong;
    @memcpy(pbuf[0..path.len], path);
    pbuf[path.len] = 0;
    const fd = c.open(@ptrCast(&pbuf), 1 | 0o100 | 0o1000, @as(c_uint, 0o644)); // WRONLY|CREAT|TRUNC
    if (fd < 0) return error.CannotOpen;
    defer _ = c.close(fd);
    var off: usize = 0;
    while (off < data.len) {
        const n = c.write(fd, data[off..].ptr, data.len - off);
        if (n <= 0) return error.WriteFailed;
        off += @intCast(n);
    }
}

pub fn exists(path: []const u8) bool {
    var pbuf: [std.fs.max_path_bytes]u8 = undefined;
    if (path.len >= pbuf.len) return false;
    @memcpy(pbuf[0..path.len], path);
    pbuf[path.len] = 0;
    return c.access(@ptrCast(&pbuf), 0) == 0;
}

pub fn mkdirP(path: []const u8) void {
    var pbuf: [std.fs.max_path_bytes]u8 = undefined;
    if (path.len >= pbuf.len) return;
    @memcpy(pbuf[0..path.len], path);
    pbuf[path.len] = 0;
    var i: usize = 1;
    while (i <= path.len) : (i += 1) {
        if (i == path.len or pbuf[i] == '/') {
            const saved = pbuf[i];
            pbuf[i] = 0;
            _ = c.mkdir(@ptrCast(&pbuf), 0o755);
            pbuf[i] = saved;
        }
    }
}

/// Lists directory entry names (allocated copies). Missing dir -> empty list.
pub fn listDir(alloc: std.mem.Allocator, path: []const u8) ![][]u8 {
    var pbuf: [std.fs.max_path_bytes]u8 = undefined;
    if (path.len >= pbuf.len) return error.NameTooLong;
    @memcpy(pbuf[0..path.len], path);
    pbuf[path.len] = 0;
    var out: std.ArrayList([]u8) = .empty;
    errdefer {
        for (out.items) |s| alloc.free(s);
        out.deinit(alloc);
    }
    const d = c.opendir(@ptrCast(&pbuf)) orelse return out.toOwnedSlice(alloc);
    defer _ = c.closedir(d);
    while (c.readdir(d)) |e| {
        const name = std.mem.sliceTo(&e.name, 0);
        if (std.mem.eql(u8, name, ".") or std.mem.eql(u8, name, "..")) continue;
        try out.append(alloc, try alloc.dupe(u8, name));
    }
    std.mem.sort([]u8, out.items, {}, struct {
        fn lt(_: void, a: []u8, b: []u8) bool {
            return std.mem.lessThan(u8, a, b);
        }
    }.lt);
    return out.toOwnedSlice(alloc);
}

pub fn freeList(alloc: std.mem.Allocator, list: [][]u8) void {
    for (list) |s| alloc.free(s);
    alloc.free(list);
}

/// Runs a command, capturing stdout. Returns null if it cannot be spawned or fails.
pub fn runCapture(alloc: std.mem.Allocator, argv: []const []const u8, timeout_ms: i32) ?[]u8 {
    var fds: [2]c_int = undefined;
    if (c.pipe(&fds) != 0) return null;
    const pid = c.fork();
    if (pid < 0) {
        _ = c.close(fds[0]);
        _ = c.close(fds[1]);
        return null;
    }
    if (pid == 0) {
        _ = c.dup2(fds[1], 1);
        const devnull = c.open("/dev/null", 1);
        if (devnull >= 0) _ = c.dup2(devnull, 2);
        _ = c.close(fds[0]);
        _ = c.close(fds[1]);
        var args: [17]?[*:0]const u8 = undefined;
        var storage: [16][256]u8 = undefined;
        const n = @min(argv.len, 16);
        for (0..n) |i| {
            if (argv[i].len >= 256) c._exit(127);
            @memcpy(storage[i][0..argv[i].len], argv[i]);
            storage[i][argv[i].len] = 0;
            args[i] = @ptrCast(&storage[i]);
        }
        args[n] = null;
        _ = c.execvp(args[0].?, @ptrCast(&args));
        c._exit(127);
    }
    _ = c.close(fds[1]);
    var out: std.ArrayList(u8) = .empty;
    var chunk: [4096]u8 = undefined;
    var pfd = [_]PollFd{.{ .fd = fds[0], .events = POLLIN, .revents = 0 }};
    var waited: i32 = 0;
    while (true) {
        const step: i32 = 200;
        const pr = c.poll(&pfd, 1, step);
        if (pr > 0) {
            const n = c.read(fds[0], &chunk, chunk.len);
            if (n <= 0) break;
            out.appendSlice(alloc, chunk[0..@intCast(n)]) catch break;
            if (out.items.len > 1 << 20) break;
        } else {
            waited += step;
            if (waited >= timeout_ms) {
                _ = std.os.linux.kill(pid, .KILL);
                break;
            }
        }
    }
    _ = c.close(fds[0]);
    var status: c_int = 0;
    _ = c.waitpid(pid, &status, 0);
    const exited_ok = (status & 0x7f) == 0 and ((status >> 8) & 0xff) == 0;
    if (!exited_ok) {
        out.deinit(alloc);
        return null;
    }
    return out.toOwnedSlice(alloc) catch null;
}

/// Spawns a detached process (double fork + setsid) so it is reparented to init.
pub fn spawnDetached(argv: []const [:0]const u8) !void {
    if (argv.len == 0) return error.EmptyCommand;
    const pid = c.fork();
    if (pid < 0) return error.ForkFailed;
    if (pid == 0) {
        _ = c.setsid();
        const pid2 = c.fork();
        if (pid2 == 0) {
            var args: [65]?[*:0]const u8 = undefined;
            const n = @min(argv.len, 64);
            for (0..n) |i| args[i] = argv[i].ptr;
            args[n] = null;
            const devnull = c.open("/dev/null", 2);
            if (devnull >= 0) {
                _ = c.dup2(devnull, 0);
            }
            _ = c.execvp(argv[0].ptr, @ptrCast(&args));
            c._exit(127);
        }
        c._exit(0);
    }
    var status: c_int = 0;
    _ = c.waitpid(pid, &status, 0);
}

pub fn nowLocal() Tm {
    var t: i64 = c.time(null);
    var tm: Tm = std.mem.zeroes(Tm);
    _ = c.localtime_r(&t, &tm);
    return tm;
}

pub fn monotonicMs() i64 {
    var ts: std.os.linux.timespec = undefined;
    _ = std.os.linux.clock_gettime(.MONOTONIC, &ts);
    return @as(i64, ts.sec) * 1000 + @divTrunc(ts.nsec, 1_000_000);
}
