//! RNC ProPack method 1 unpacker for the tools (the game's files XOR
//! their literals with a rotating key: 0x1984 for data files, a key stored
//! in the stream for ANT.EXE).
const std = @import("std");

pub const Key = union(enum) { fixed: u16, in_stream };

const Entry = struct { code: u32, len: u5, val: u5 };
const Table = struct { n: usize = 0, e: [32]Entry = undefined };

const Reader = struct {
    d: []const u8,
    p: usize = 18,
    buf: u32 = 0,
    cnt: u5 = 16,

    fn lw(r: *const Reader, i: usize) u32 {
        const a: u32 = if (i < r.d.len) r.d[i] else 0;
        const b: u32 = if (i + 1 < r.d.len) r.d[i + 1] else 0;
        return a | (b << 8);
    }
    fn adv(r: *Reader, n: u5) void {
        r.buf >>= n;
        r.cnt -= n;
        if (r.cnt < 16) {
            r.p += 2;
            r.buf |= r.lw(r.p) << r.cnt;
            r.cnt += 16;
        }
    }
    fn rd(r: *Reader, mask: u32, n: u5) u32 {
        const v = r.buf & mask;
        r.adv(n);
        return v;
    }
    /// After raw bytes were taken from the stream, refill the bit buffer.
    fn fix(r: *Reader) void {
        r.cnt -= 16;
        r.buf &= (@as(u32, 1) << r.cnt) - 1;
        r.buf |= r.lw(r.p) << r.cnt;
        r.cnt += 16;
    }
    fn table(r: *Reader, t: *Table) void {
        const num = r.rd(0x1f, 5);
        t.n = 0;
        if (num == 0) return;
        var ll: [32]u32 = undefined;
        for (0..num) |i| ll[i] = r.rd(15, 4);
        var cb: u32 = 0;
        var i: u32 = 1;
        while (i <= 16) : (i += 1) {
            for (0..num) |j| {
                if (ll[j] == i) {
                    t.e[t.n] = .{ .code = mirror(cb, i), .len = @intCast(i), .val = @intCast(j) };
                    t.n += 1;
                    cb += 1;
                }
            }
            cb <<= 1;
        }
    }
    fn huff(r: *Reader, t: *const Table) !u32 {
        for (t.e[0..t.n]) |e| {
            if (r.buf & ((@as(u32, 1) << e.len) - 1) == e.code) {
                r.adv(e.len);
                if (e.val >= 2) {
                    const bit = @as(u32, 1) << (e.val - 1);
                    return bit | r.rd(bit - 1, e.val - 1);
                }
                return e.val;
            }
        }
        return error.BadData;
    }
};

fn mirror(x0: u32, n0: u32) u32 {
    var x = x0;
    var n = n0;
    var r: u32 = 0;
    while (n > 0) : (n -= 1) {
        r = (r << 1) | (x & 1);
        x >>= 1;
    }
    return r;
}

pub fn unpackedSize(d: []const u8) u32 {
    return std.mem.readInt(u32, d[4..8], .big);
}

pub fn isPacked(d: []const u8) bool {
    return d.len >= 18 and std.mem.eql(u8, d[0..4], "RNC\x01");
}

/// Unpacks `d` into `out`; returns the number of bytes written.
pub fn unpack(d: []const u8, out: []u8, key_mode: Key) !usize {
    const us = unpackedSize(d);
    if (us > out.len) return error.TooBig;
    var r: Reader = .{ .d = d };
    r.buf = r.lw(r.p);
    r.adv(2);
    var key: u16 = switch (key_mode) {
        .fixed => |k| k,
        .in_stream => @truncate(r.rd(0xffff, 16)),
    };
    var o: usize = 0;
    var raw: Table = .{};
    var pos: Table = .{};
    var len: Table = .{};
    while (o < us) {
        r.table(&raw);
        r.table(&pos);
        r.table(&len);
        var cc = r.rd(0xffff, 16);
        while (true) {
            const l = try r.huff(&raw);
            if (l != 0) {
                if (o + l > us or r.p + l > d.len) return error.BadData;
                for (0..l) |_| {
                    out[o] = d[r.p] ^ @as(u8, @truncate(key));
                    o += 1;
                    r.p += 1;
                }
                key = (key >> 1) | ((key & 1) << 15);
                r.fix();
            }
            cc -%= 1;
            if (cc == 0 or cc > 0xffff) break;
            const po = (try r.huff(&pos)) + 1;
            var ll = (try r.huff(&len)) + 2;
            if (po > o or o + ll > us) return error.BadData;
            while (ll > 0) : (ll -= 1) {
                out[o] = out[o - po];
                o += 1;
            }
        }
    }
    return us;
}

/// The CRC-16 RNC stores for the unpacked data.
pub fn crc(b: []const u8) u16 {
    var c: u16 = 0;
    for (b) |x| {
        c ^= x;
        for (0..8) |_| c = if (c & 1 != 0) (c >> 1) ^ 0xA001 else c >> 1;
    }
    return c;
}

/// Reads a game file, unpacking it if it is packed (data-file key).
pub fn loadFile(io: std.Io, gpa: std.mem.Allocator, path: []const u8) ![]u8 {
    const d = try std.Io.Dir.cwd().readFileAlloc(io, path, gpa, .limited(1 << 20));
    if (!isPacked(d)) return d;
    defer gpa.free(d);
    const out = try gpa.alloc(u8, unpackedSize(d));
    _ = try unpack(d, out, .{ .fixed = 0x1984 });
    return out;
}
