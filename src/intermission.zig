//! The snack intermissions (0xA18A). Finishing certain levels
//! in time on the first try wins a packet of Colin's snacks: a message, then a
//! picture (DATA\ANI??.PIX) with a short animation (DATA\ANI??.DLX)
//! played over it. The levels come from THEMES\THEME.KEY. The ninth
//! "packet" ends the 99 puzzles with a text instead of an animation, and
//! only a player holding all nine is let into the bonus level 100.
const std = @import("std");
const assets = @import("assets.zig");
const render = @import("render.zig");
const m = @import("mem.zig");

/// Level numbers that carry a packet (0x279E, from THEME.KEY offset 0x20).
pub var levels: [16]u16 = @splat(0);

pub fn load() void {
    const key = assets.load("THEMES\\THEME.KEY") catch return;
    defer assets.gpa.free(key);
    if (key.len < 0x40) return;
    for (&levels, 0..) |*l, i| l.* = std.mem.readInt(u16, key[0x20 + i * 2 ..][0..2], .big);
}

pub const Prize = struct {
    index: usize,
    /// the bonus level (the entry after it is 0): no message box
    bonus: bool,
    /// the last puzzle before the bonus level: text instead of animation
    finale: bool,
};

/// The packet won by finishing `level`, if any.
pub fn find(level: usize) ?Prize {
    var found: ?usize = null;
    for (levels, 0..) |l, i| {
        if (l == level) found = i;
    }
    const i = found orelse return null;
    const next = if (i + 1 < 16) levels[i + 1] else 0;
    const after = if (i + 2 < 16) levels[i + 2] else 0;
    return .{ .index = i, .bonus = next == 0, .finale = next != 0 and after == 0 };
}

/// Draws a Degas picture (palette + 4 interleaved bit-planes) and makes
/// its 16 colours the current palette (0x8EAA / 0xABBF).
pub fn drawPicture(d: []const u8) bool {
    if (d.len < 34 + 32000) return false;
    for (0..16) |i| m.setw(render.pal_addr + @as(u16, @intCast(i * 2)), std.mem.readInt(u16, d[2 + i * 2 ..][0..2], .big));
    render.buildPalette(0);
    for (0..4000) |g| {
        const o = 34 + g * 8;
        for (0..16) |x| {
            var c: u8 = 0;
            for (0..4) |p| {
                const wv = std.mem.readInt(u16, d[o + p * 2 ..][0..2], .big);
                c |= @as(u8, @intCast((wv >> @intCast(15 - x)) & 1)) << @intCast(p);
            }
            render.fb[g * 16 + x] = c;
        }
    }
    return true;
}

/// DLX animation (0x8E2C / 0xAC2C): frames of 6-byte records that XOR
/// 16-pixel groups of the picture. Each frame lasts four VGA retraces.
pub const Anim = struct {
    data: []const u8,
    pos: usize = 0,

    pub const frame_ns: i96 = 4 * 1_000_000_000 * 1000 / 70086;

    fn word(a: *Anim, at: usize) u16 {
        return if (at + 2 <= a.data.len) std.mem.readInt(u16, a.data[at..][0..2], .big) else 0;
    }

    /// Applies the next frame. Returns false at the end.
    pub fn next(a: *Anim) bool {
        const n0 = a.word(a.pos);
        a.pos += 2;
        if (n0 == 0 or n0 >= 0x8000) return false;
        var n: u32 = n0;
        var p = a.pos;
        while (n > 0) {
            const head = a.word(p);
            const off = @as(usize, head & 0x7ff8) * 2;
            var planes = [4]u16{ 0, 0, 0, 0 };
            p += 2;
            if (head & 4 == 0) {
                planes[0] = a.word(p);
                planes[1] = a.word(p + 2);
                p += 4;
                n -= 1;
                // planes 2 and 3 of the same group may follow
                if (n > 0 and a.word(p) & 0x7ff8 == head & 0x7ff8) {
                    planes[2] = a.word(p + 2);
                    planes[3] = a.word(p + 4);
                    p += 6;
                    n -= 1;
                }
            } else {
                planes[2] = a.word(p);
                planes[3] = a.word(p + 2);
                p += 4;
                n -= 1;
            }
            for (0..16) |x| {
                var c: u8 = 0;
                for (0..4) |pl| c |= @as(u8, @intCast((planes[pl] >> @intCast(15 - x)) & 1)) << @intCast(pl);
                if (off + x < render.fb.len) render.fb[off + x] ^= c;
            }
        }
        a.pos += @as(usize, n0) * 6;
        return true;
    }
};
