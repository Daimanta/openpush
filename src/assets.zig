//! Access to the original Pushover data files.
const std = @import("std");
const Io = std.Io;
const rnc = @import("rnc.zig");
const m = @import("mem.zig");

pub var io: Io = undefined;
pub var gpa: std.mem.Allocator = undefined;
var root: Io.Dir = undefined;

pub fn init(the_io: Io, allocator: std.mem.Allocator, dir: Io.Dir) void {
    io = the_io;
    gpa = allocator;
    root = dir;
}

/// Finds `name` (DOS style, e.g. "DATA\\TITLE.PIX") ignoring case.
fn openCaseless(path: []const u8) ![]u8 {
    var dir = root;
    var opened: ?Io.Dir = null;
    defer if (opened) |d| d.close(io);
    var it = std.mem.tokenizeAny(u8, path, "\\/");
    var parts: [4][]const u8 = undefined;
    var n: usize = 0;
    while (it.next()) |p| : (n += 1) parts[n] = p;
    for (parts[0..n], 0..) |part, i| {
        const last = i + 1 == n;
        var found: ?[]const u8 = null;
        var iter = dir.iterate();
        var name_buf: [256]u8 = undefined;
        while (try iter.next(io)) |e| {
            if (std.ascii.eqlIgnoreCase(e.name, part)) {
                @memcpy(name_buf[0..e.name.len], e.name);
                found = name_buf[0..e.name.len];
                break;
            }
        }
        const real = found orelse return error.FileNotFound;
        if (last) return dir.readFileAlloc(io, real, gpa, .limited(16 << 20));
        const sub = try dir.openDir(io, real, .{ .iterate = true });
        if (opened) |d| d.close(io);
        opened = sub;
        dir = sub;
    }
    return error.FileNotFound;
}

/// Loads a data file, unpacking it if it is RNC-compressed.
pub fn load(path: []const u8) ![]u8 {
    const raw = try openCaseless(path);
    if (!rnc.isPacked(raw)) return raw;
    defer gpa.free(raw);
    return rnc.unpack(gpa, raw, .{ .fixed = rnc.data_key });
}

pub fn exists(path: []const u8) bool {
    const d = openCaseless(path) catch return false;
    gpa.free(d);
    return true;
}

/// Lists level files ("P?????.SCR") in SCREENS.
pub fn listDir(sub: []const u8, out: *std.ArrayList([]u8)) !void {
    var it_dir: ?Io.Dir = null;
    var iter = root.iterate();
    while (try iter.next(io)) |e| {
        if (std.ascii.eqlIgnoreCase(e.name, sub)) {
            it_dir = try root.openDir(io, e.name, .{ .iterate = true });
            break;
        }
    }
    var d = it_dir orelse return error.FileNotFound;
    defer d.close(io);
    var it = d.iterate();
    while (try it.next(io)) |e| {
        try out.append(gpa, try gpa.dupe(u8, e.name));
    }
}

pub const ds_base = 0xc840; // DGROUP of ANT.EXE (segment 0xC84)

/// Loads the initialised data segment of ANT.EXE into `mem.ds`.
/// The game's tables (animations, palettes, text) live there.
pub fn loadExeData() !void {
    const raw = try openCaseless("ANT.EXE");
    defer gpa.free(raw);
    if (raw.len < 0x40 or raw[0] != 'M' or raw[1] != 'Z') return error.BadExe;
    const hdr: usize = @as(usize, std.mem.readInt(u16, raw[8..10], .little)) * 16;
    const img = try rnc.unpack(gpa, raw[hdr..], .in_stream);
    defer gpa.free(img);
    if (img.len < ds_base + 0xc90) return error.BadExe;
    const sig = "@(#)V01.23R08-06-92";
    if (!std.mem.eql(u8, img[ds_base + 0xc7e ..][0..sig.len], sig)) return error.UnsupportedVersion;
    @memset(&m.ds, 0);
    const n = @min(img.len - ds_base, 0x10000);
    @memcpy(m.ds[0..n], img[ds_base..][0..n]);
}
