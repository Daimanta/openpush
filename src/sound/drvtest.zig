//! Test tool: runs the translated AdLib driver and prints every OPL
//! register write as "tick register value", for comparison with the
//! original driver code (tools/verify/drvtest.c).
//!   openpush-drvtest <unpacked driver file> <song> <ticks> [effect@tick ...]
const std = @import("std");
const adlib = @import("adlib.zig");

var tick_no: usize = 0;
var out: *std.Io.Writer = undefined;

fn log(_: *anyopaque, reg: u8, val: u8) void {
    out.print("{d} {x:0>2} {x:0>2}\n", .{ tick_no, reg, val }) catch {};
}

pub fn main(init: std.process.Init) !void {
    const arena = init.arena.allocator();
    const io = init.io;
    const args = try init.minimal.args.toSlice(arena);
    const image = try std.Io.Dir.cwd().readFileAlloc(io, args[1], arena, .limited(1 << 20));
    var buf: [1 << 16]u8 = undefined;
    var fw = std.Io.File.stdout().writer(io, &buf);
    out = &fw.interface;
    var dummy: u8 = 0;
    var d = try adlib.Driver.init(arena, image, .{ .ctx = &dummy, .func = log });
    const song = try std.fmt.parseInt(u8, args[2], 10);
    const ticks = try std.fmt.parseInt(usize, args[3], 10);
    d.requestSong(song);
    while (tick_no < ticks) : (tick_no += 1) {
        for (args[4..]) |a| {
            var it = std.mem.splitScalar(u8, a, '@');
            const s = try std.fmt.parseInt(u8, it.next().?, 10);
            const t = try std.fmt.parseInt(usize, it.next().?, 10);
            if (t == tick_no) _ = d.requestEffect(s);
        }
        d.tick();
    }
    try out.flush();
}
