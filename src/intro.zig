//! The intro sequence played by the original FRNTEND.EXE before the game:
//! DATA\PUSHOVER.FLX followed by the story animations CC0..CC5.FLX.
//!
//! The files are Autodesk FLI animations (320x200, 256 colours), RNC
//! packed like every other data file. FRNTEND shows each frame for two
//! ticks of the 18.2 Hz PC timer (about 9 frames per second) and stops the
//! whole sequence when a key is pressed.
const std = @import("std");
const assets = @import("assets.zig");
const render = @import("render.zig");

pub const files = [_][]const u8{
    "DATA\\PUSHOVER.FLX",
    "DATA\\CC0.FLX",
    "DATA\\CC1.FLX",
    "DATA\\CC2.FLX",
    "DATA\\CC3.FLX",
    "DATA\\CC4.FLX",
    "DATA\\CC5.FLX",
};

/// Duration of one frame. FRNTEND reprograms the timer to 50 Hz for its
/// music driver, but counts the frame delay (2) down only when its
/// accumulator overflows, i.e. at the original 18.2 Hz BIOS tick rate
/// (65536 / 1193182 s). This is the timing with a sound card configured;
/// without one it falls back to a CPU-speed dependent delay loop.
pub const frame_ns: i96 = 2 * 65536 * 1_000_000_000 / 1_193_182;

pub const Error = error{BadFli};

/// Iterates over the frames of an FLI file, decoding into `render.fb` and
/// `render.palette`.
pub const Fli = struct {
    data: []const u8,
    frames: u16,
    pos: usize = 128,
    index: u16 = 0,

    pub fn init(data: []const u8) Error!Fli {
        if (data.len < 128) return error.BadFli;
        const magic = std.mem.readInt(u16, data[4..6], .little);
        const w = std.mem.readInt(u16, data[8..10], .little);
        const h = std.mem.readInt(u16, data[10..12], .little);
        if (magic != 0xaf11 or w != 320 or h != 200) return error.BadFli;
        return .{ .data = data, .frames = std.mem.readInt(u16, data[6..8], .little) };
    }

    /// Decodes the next frame. Returns false at the end of the animation.
    pub fn next(self: *Fli) Error!bool {
        if (self.index >= self.frames) return false;
        const d = self.data;
        if (self.pos + 16 > d.len) return error.BadFli;
        const size = std.mem.readInt(u32, d[self.pos..][0..4], .little);
        const magic = std.mem.readInt(u16, d[self.pos + 4 ..][0..2], .little);
        const chunks = std.mem.readInt(u16, d[self.pos + 6 ..][0..2], .little);
        if (magic != 0xf1fa or size < 16 or self.pos + size > d.len) return error.BadFli;
        var q = self.pos + 16;
        for (0..chunks) |_| {
            if (q + 6 > self.pos + size) return error.BadFli;
            const csize = std.mem.readInt(u32, d[q..][0..4], .little);
            const ctype = std.mem.readInt(u16, d[q + 4 ..][0..2], .little);
            if (csize < 6 or q + csize > self.pos + size) return error.BadFli;
            const body = d[q + 6 .. q + csize];
            switch (ctype) {
                11 => try colour64(body),
                12 => try deltaLc(body),
                13 => @memset(&render.fb, 0),
                15 => try byteRun(body),
                16 => {
                    if (body.len < render.fb.len) return error.BadFli;
                    @memcpy(&render.fb, body[0..render.fb.len]);
                },
                else => {}, // unused chunk types
            }
            q += csize;
        }
        self.pos += size;
        self.index += 1;
        return true;
    }
};

const Reader = struct {
    b: []const u8,
    i: usize = 0,
    fn byte(r: *Reader) Error!u8 {
        if (r.i >= r.b.len) return error.BadFli;
        r.i += 1;
        return r.b[r.i - 1];
    }
    fn word(r: *Reader) Error!u16 {
        const lo = try r.byte();
        return @as(u16, lo) | (@as(u16, try r.byte()) << 8);
    }
};

/// FLI_COLOR (64-level palette).
fn colour64(body: []const u8) Error!void {
    var r = Reader{ .b = body };
    var idx: usize = 0;
    const packets = try r.word();
    for (0..packets) |_| {
        idx += try r.byte();
        var n: usize = try r.byte();
        if (n == 0) n = 256;
        for (0..n) |_| {
            if (idx >= 256) return error.BadFli;
            for (0..3) |k| {
                const c: u16 = (try r.byte()) & 63;
                render.palette[idx][k] = @intCast((c * 255 + 31) / 63);
            }
            idx += 1;
        }
    }
}

/// FLI_BRUN: a complete frame, run-length encoded line by line.
fn byteRun(body: []const u8) Error!void {
    var r = Reader{ .b = body };
    for (0..200) |y| {
        _ = try r.byte(); // packet count (unused, the line width decides)
        var x: usize = 0;
        while (x < 320) {
            const n: i8 = @bitCast(try r.byte());
            if (n > 0) {
                const v = try r.byte();
                for (0..@intCast(n)) |_| put(x, y, v, &x);
            } else {
                for (0..@intCast(-@as(i16, n))) |_| put(x, y, try r.byte(), &x);
            }
        }
    }
}

/// FLI_LC: changes against the previous frame.
fn deltaLc(body: []const u8) Error!void {
    var r = Reader{ .b = body };
    const first = try r.word();
    const lines = try r.word();
    for (0..lines) |l| {
        const y = first + l;
        if (y >= 200) return error.BadFli;
        var x: usize = 0;
        const packets = try r.byte();
        for (0..packets) |_| {
            x += try r.byte();
            const n: i8 = @bitCast(try r.byte());
            if (n > 0) {
                for (0..@intCast(n)) |_| put(x, y, try r.byte(), &x);
            } else {
                const v = try r.byte();
                for (0..@intCast(-@as(i16, n))) |_| put(x, y, v, &x);
            }
        }
    }
}

inline fn put(x: usize, y: usize, v: u8, xp: *usize) void {
    if (x < 320) render.fb[y * 320 + x] = v;
    xp.* = x + 1;
}

/// Sound cues of FRNTEND.EXE: after frame `frame` of intro file `file`
/// (index into `files`) it requests AdLib effect `effect`.
pub const Cue = struct { file: u8, frame: u16, effect: u8 };
pub const cues = [_]Cue{
    .{ .file = 1, .frame = 5, .effect = 5 },
    .{ .file = 2, .frame = 5, .effect = 10 },
    .{ .file = 2, .frame = 31, .effect = 1 },
    .{ .file = 2, .frame = 42, .effect = 5 },
    .{ .file = 2, .frame = 52, .effect = 3 },
    .{ .file = 3, .frame = 7, .effect = 4 },
    .{ .file = 3, .frame = 27, .effect = 8 },
    .{ .file = 4, .frame = 5, .effect = 7 },
    .{ .file = 5, .frame = 5, .effect = 2 },
    .{ .file = 5, .frame = 9, .effect = 2 },
    .{ .file = 5, .frame = 12, .effect = 2 },
    .{ .file = 6, .frame = 4, .effect = 6 },
    .{ .file = 6, .frame = 6, .effect = 6 },
    .{ .file = 6, .frame = 8, .effect = 6 },
    .{ .file = 6, .frame = 10, .effect = 6 },
    .{ .file = 6, .frame = 12, .effect = 6 },
    .{ .file = 6, .frame = 14, .effect = 6 },
    .{ .file = 6, .frame = 38, .effect = 9 },
};
