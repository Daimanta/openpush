//! Test tool: renders a song through the OPL2 emulator and reports peak
//! and RMS levels (and optionally writes a WAV file).
//!   openpush-leveltest <unpacked driver file> <song> <seconds> [out.wav]
const std = @import("std");
const adlib = @import("adlib.zig");
const opl_mod = @import("opl.zig");

var opl: opl_mod.Opl = .{};

fn wr(_: *anyopaque, reg: u8, val: u8) void {
    opl.write(reg, val);
}

pub fn main(init: std.process.Init) !void {
    const arena = init.arena.allocator();
    const io = init.io;
    const args = try init.minimal.args.toSlice(arena);
    const image = try std.Io.Dir.cwd().readFileAlloc(io, args[1], arena, .limited(1 << 20));
    var dummy: u8 = 0;
    var d = try adlib.Driver.init(arena, image, .{ .ctx = &dummy, .func = wr });
    d.requestSong(try std.fmt.parseInt(u8, args[2], 10));
    const n: usize = try std.fmt.parseInt(usize, args[3], 10) * opl_mod.rate;
    const samples = try arena.alloc(i16, n);
    var acc: f64 = 0;
    var peak: i32 = 0;
    var sq: f64 = 0;
    for (samples) |*s| {
        acc += adlib.tick_hz / @as(f64, opl_mod.rate);
        if (acc >= 1) {
            acc -= 1;
            d.tick();
        }
        const v = opl.sample();
        peak = @max(peak, @as(i32, @intCast(@abs(v))));
        sq += @as(f64, @floatFromInt(v)) * @as(f64, @floatFromInt(v));
        s.* = @intCast(std.math.clamp(v * 2, -32768, 32767));
    }
    std.debug.print("peak {d} rms {d:.0}\n", .{ peak, @sqrt(sq / @as(f64, @floatFromInt(n))) });
    if (args.len > 4) {
        var hdr: [44]u8 = undefined;
        const bytes: u32 = @intCast(n * 2);
        @memcpy(hdr[0..4], "RIFF");
        std.mem.writeInt(u32, hdr[4..8], 36 + bytes, .little);
        @memcpy(hdr[8..16], "WAVEfmt ");
        std.mem.writeInt(u32, hdr[16..20], 16, .little);
        std.mem.writeInt(u16, hdr[20..22], 1, .little);
        std.mem.writeInt(u16, hdr[22..24], 1, .little);
        std.mem.writeInt(u32, hdr[24..28], opl_mod.rate, .little);
        std.mem.writeInt(u32, hdr[28..32], opl_mod.rate * 2, .little);
        std.mem.writeInt(u16, hdr[32..34], 2, .little);
        std.mem.writeInt(u16, hdr[34..36], 16, .little);
        @memcpy(hdr[36..40], "data");
        std.mem.writeInt(u32, hdr[40..44], bytes, .little);
        const f = try std.Io.Dir.cwd().createFile(io, args[4], .{});
        defer f.close(io);
        try f.writeStreamingAll(io, &hdr);
        try f.writeStreamingAll(io, std.mem.sliceAsBytes(samples));
    }
}
