//! Sprite data (dominoes and the ant) and the loaders that build the
//! original animation descriptor tables in the data segment.
//!
//! A sprite frame is stored as: byte `cols` (bits 7..3 say which of five
//! 16-pixel columns are present, bits 2..0 their count), byte height, then
//! five bit-planes of `height * count` big-endian words each. Pixels use
//! colours 0..31; 0 is transparent. Frames are drawn bottom-centred.
const std = @import("std");
const m = @import("mem.zig");
const assets = @import("assets.zig");

pub const Sprite = struct {
    cols: u8,
    h: u8,
    /// Decoded pixels, 80 x h (colour 0 = transparent).
    pix: []u8,
};

pub var pool: std.ArrayList(Sprite) = .empty;

fn decode(cols: u8, h: u8, data: []const u8) !u32 {
    const ncol: usize = cols & 7;
    const pix = try assets.gpa.alloc(u8, 80 * @as(usize, h));
    @memset(pix, 0);
    const plane = ncol * h * 2;
    var src: usize = 0;
    var y: usize = 0;
    while (y < h) : (y += 1) {
        var bit: u8 = 0x80;
        var col: usize = 0;
        while (col < 5) : (col += 1) {
            defer bit >>= 1;
            if (cols & bit == 0) continue;
            var p: [5]u16 = undefined;
            for (0..5) |k| p[k] = std.mem.readInt(u16, data[src + k * plane ..][0..2], .big);
            src += 2;
            for (0..16) |x| {
                const s: u4 = @intCast(15 - x);
                var c: u8 = 0;
                for (0..5) |k| c |= @as(u8, @intCast((p[k] >> s) & 1)) << @intCast(k);
                pix[y * 80 + col * 16 + x] = c;
            }
        }
    }
    try pool.append(assets.gpa, .{ .cols = cols, .h = h, .pix = pix });
    return @intCast(pool.items.len - 1);
}

fn frameBytes(cols: u8, h: u8) usize {
    return @as(usize, cols & 7) * h * 2 * 5;
}

/// Descriptor layout in DS: +0 cols, +1 height, +2..5 sprite id
/// (a far pointer in the original), [+6..7], ANX only: +8 y offset.
pub fn spriteAt(desc: u16) ?*const Sprite {
    const id = std.mem.readInt(u32, m.ds[desc + 2 ..][0..4], .little);
    if (id == 0 or id > pool.items.len) return null;
    return &pool.items[id - 1];
}

/// 0x8826: read `count` frames into 8-byte descriptors at `desc`.
fn loadSpx(data: []const u8, pos: *usize, desc0: u16, count: usize) !void {
    var desc = desc0;
    for (0..count) |_| {
        const cols = data[pos.*];
        const h = data[pos.* + 1];
        pos.* += 2;
        const id = try decode(cols, h, data[pos.*..]);
        m.ds[desc] = cols;
        m.ds[desc + 1] = h;
        std.mem.writeInt(u32, m.ds[desc + 2 ..][0..4], id + 1, .little);
        pos.* += frameBytes(cols, h);
        desc += 8;
    }
}

/// 0x870E: read an ANX animation into 10-byte descriptors.
fn loadAnx(data: []const u8, pos: *usize, desc0: u16, anim: u16) !void {
    const count = std.mem.readInt(u16, data[pos.*..][0..2], .big);
    const offsets = data[pos.* + 2 ..];
    pos.* += 2 + ((count + 1) & 0xfffe);
    var desc = desc0;
    var j: u16 = 0;
    while (j < count) : (j += 1) {
        if (@as(i16, m.b(0x910 + anim)) <= @as(i16, @intCast(j))) break;
        const cols = data[pos.*];
        const h = data[pos.* + 1];
        pos.* += 2;
        m.ds[desc] = cols;
        m.ds[desc + 1] = h;
        m.setw(desc + 8, @as(i16, @as(i8, @bitCast(offsets[j]))));
        const id = try decode(cols, h, data[pos.*..]);
        std.mem.writeInt(u32, m.ds[desc + 2 ..][0..4], id + 1, .little);
        pos.* += frameBytes(cols, h);
        desc += 10;
    }
    m.ds[0x910 + anim] = @intCast(j);
}

fn copyDesc(dst: u16, src: u16, size: u16) void {
    std.mem.copyForwards(u8, m.ds[dst..][0..size], m.ds[src..][0..size]);
}

fn animTab(i: u16) u16 {
    return m.uw(0x954 + i * 2);
}

/// 0x3084 (sprite part): domino sprites.
pub fn loadDominoes() !void {
    const d0 = try assets.load("DATA\\DOMINOE0.SPX");
    defer assets.gpa.free(d0);
    var p: usize = 0;
    for (0..11) |t| try loadSpx(d0, &p, m.uw(@intCast(0x8ec + t * 2)), m.ub(@intCast(0x8da + t)));
    const d1 = try assets.load("DATA\\DOMINOE1.SPX");
    defer assets.gpa.free(d1);
    p = 0;
    for (11..18) |t| try loadSpx(d1, &p, m.uw(@intCast(0x8ec + t * 2)), m.ub(@intCast(0x8da + t)));
}

/// 0x321A: the ant animations, including the frame tables derived from
/// others by mirroring/reversing.
pub fn loadAnt() !void {
    var f = try assets.load("DATA\\ANT00_16.ANX");
    var p: usize = 0;
    var i: u16 = 0;
    while (i <= 0x10) : (i += 1) try loadAnx(f, &p, animTab(i), i);
    assets.gpa.free(f);

    f = try assets.load("DATA\\ANT17_30.ANX");
    p = 0;
    i = 0x11;
    while (i <= 0x1b) : (i += 1) try loadAnx(f, &p, animTab(i), i);
    i = 0x1c;
    while (i <= 0x1d) : (i += 1) {
        // reversed copy of animation i-2
        const n: i16 = m.b(0x90e + i);
        var src = animTab(i - 2) +% @as(u16, @bitCast(n *% 10 -% 10));
        var dst = animTab(i);
        var k = n;
        while (k > 0) : (k -= 1) {
            copyDesc(dst, src, 10);
            dst +%= 10;
            src -%= 10;
        }
    }
    try loadAnx(f, &p, m.uw(0x990), 0x1e);
    assets.gpa.free(f);

    f = try assets.load("DATA\\ANT31_46.ANX");
    p = 0;
    try loadAnx(f, &p, m.uw(0x992), 0x1f);
    i = 0x21;
    while (i <= 0x23) : (i += 1) try loadAnx(f, &p, animTab(i), i);
    {
        // animation 0x23 plays back and forth: append frames 4..1
        var dst = m.uw(0x99a) +% 0x32;
        var src = m.uw(0x99a) +% 0x28;
        var k: i16 = m.b(0x933);
        while (k <= 8) : (k += 1) {
            copyDesc(dst, src, 10);
            dst +%= 10;
            src -%= 10;
        }
        m.ds[0x910 + 0x23] = 8;
    }
    i = 0x24;
    while (i <= 0x2b) : (i += 1) try loadAnx(f, &p, animTab(i), i);
    i = 0x2c;
    while (i <= 0x2d) : (i += 1) {
        var src = m.uw(0x94c + i * 2);
        var dst = animTab(i);
        var k: i16 = 0;
        while (@as(i16, m.b(0x910 + i)) > k and @as(i16, m.b(0x90c + i)) > k) : (k += 1) {
            copyDesc(dst, src, 10);
            dst +%= 10;
            src +%= 10;
        }
    }
    try loadAnx(f, &p, m.uw(0x9b0), 0x2e);
    assets.gpa.free(f);

    f = try assets.load("DATA\\ANT47_65.ANX");
    p = 0;
    i = 0x2f;
    while (i <= 0x31) : (i += 1) try loadAnx(f, &p, animTab(i), i);
    {
        // 0x32 is the last frame of 0x31
        const n: i16 = m.b(0x90f + 0x32);
        const src = m.uw(0x952 + 0x32 * 2) +% @as(u16, @bitCast(n *% 10 -% 10));
        copyDesc(animTab(0x32), src, 10);
    }
    i = 0x33;
    while (i <= 0x41) : (i += 1) try loadAnx(f, &p, animTab(i), i);
    assets.gpa.free(f);

    // ANT10B29.SPX: the ant's carried-domino overlays (8-byte descriptors).
    f = try assets.load("DATA\\ANT10B29.SPX");
    defer assets.gpa.free(f);
    p = 0;
    i = 0;
    while (i < 7) : (i += 1) try loadSpx(f, &p, m.uw(0xa7e + i * 2), 10);
    while (i < 0xa) : (i += 1) copyDesc(m.uw(0xa7e + i * 2), m.uw(0xa7c + i * 2), 80);
    while (i < 0xc) : (i += 1) copyDesc(m.uw(0xa7e + i * 2), m.uw(0xa7e + (i & 1) * 2), 80);
    while (i < 0x10) : (i += 1) try loadSpx(f, &p, m.uw(0xa7e + i * 2), 10);
}
