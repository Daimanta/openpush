//! Language files (DATA\LANG0..3.DAX): CRLF-separated lines, '~' = space.
const std = @import("std");
const assets = @import("assets.zig");

pub const names = [4][]const u8{ "ENGLISH", "FRANCAIS", "DEUTSCH", "ESPANOL" };

pub var lines: [96][]const u8 = @splat("");
var data: []u8 = &.{};

pub fn load(lang: usize) !void {
    var buf: [32]u8 = undefined;
    const raw = try assets.load(try std.fmt.bufPrint(&buf, "DATA\\LANG{d}.DAX", .{lang}));
    defer assets.gpa.free(raw);
    const d = try assets.gpa.alloc(u8, raw.len);
    if (data.len != 0) assets.gpa.free(data);
    data = d[0..renameSnacks(raw, d)];
    for (data) |*c| if (c.* == '~') {
        c.* = ' ';
    };
    var it = std.mem.splitSequence(u8, data, "\r\n");
    var i: usize = 0;
    while (it.next()) |l| : (i += 1) {
        if (i >= lines.len) break;
        lines[i] = l;
    }
}

/// The brand name of the snack in the texts (with its ')' = (R) sign, and
/// German "QUAVER-CHIPS") becomes "SNACKS". Returns the new length; the
/// result is never longer than the input.
fn renameSnacks(src: []const u8, dst: []u8) usize {
    const subs = [_][2][]const u8{
        .{ "QUAVER-CHIPS", "SNACKS" },
        .{ "QUAVERS)", "SNACKS" },
        .{ "QUAVERS", "SNACKS" },
        .{ "QUAVER", "SNACK" },
    };
    var i: usize = 0;
    var n: usize = 0;
    outer: while (i < src.len) {
        for (subs) |sub| {
            if (i + sub[0].len <= src.len and std.ascii.eqlIgnoreCase(src[i..][0..sub[0].len], sub[0])) {
                @memcpy(dst[n..][0..sub[1].len], sub[1]);
                n += sub[1].len;
                i += sub[0].len;
                continue :outer;
            }
        }
        dst[n] = src[i];
        n += 1;
        i += 1;
    }
    return n;
}

pub fn line(i: usize) []const u8 {
    return if (i < lines.len) lines[i] else "";
}

/// Message table built by 0xBAB2: three lines per result code.
const msg = [_]u8{ 38, 41, 0, 42, 0, 36, 43, 44, 36, 45, 46, 36, 47, 48, 36, 49, 50, 36, 0, 51, 36, 0, 52, 36, 0, 53, 37, 54, 55, 56, 0, 37, 57 };

pub fn message(code: usize, out: *[3][]const u8) void {
    for (0..3) |k| {
        const i = code + k;
        out[k] = if (i < msg.len and msg[i] != 0) line(msg[i]) else "";
    }
}
