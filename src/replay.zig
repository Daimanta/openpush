//! Test tool: plays a level's recorded demo and dumps the data segment
//! after every tick, for comparison against the original executable.
const std = @import("std");
const m = @import("mem.zig");
const v = @import("vars.zig");
const assets = @import("assets.zig");
const sprites = @import("sprites.zig");
const level = @import("level.zig");
const sys = @import("sys.zig");
const render = @import("render.zig");
const theme = @import("theme.zig");

pub fn main(init: std.process.Init) !void {
    const arena = init.arena.allocator();
    const args = try init.minimal.args.toSlice(arena);
    const io = init.io;
    const dir = try std.Io.Dir.cwd().openDir(io, args[1], .{ .iterate = true });
    assets.init(io, arena, dir);
    try assets.loadExeData();
    m.setw(0x63c, 5);
    try sprites.loadDominoes();
    try sprites.loadAnt();
    const name = try std.fmt.allocPrint(arena, "SCREENS\\{s}.SCR", .{args[2]});
    const scr = try assets.load(name);
    level.install(scr);
    m.setw(v.rng, 0x1234);
    m.setw(v.demo_mode, 1);
    try theme.load(level.themeName());
    render.buildPalette(0);
    level.start();
    const shot: ?usize = if (args.len > 6) try std.fmt.parseInt(usize, args[5], 10) else null;
    var clock: render.ClockState = .{};
    const ticks = try std.fmt.parseInt(usize, args[3], 10);
    var out = try std.Io.Dir.cwd().createFile(io, args[4], .{});
    defer out.close(io);
    var buf: [4096]u8 = undefined;
    var fw = out.writer(io, &buf);
    for (0..ticks) |t| {
        sys.sfx_count = 0;
        level.tick();
        level.clockTick();
        if (shot) |st| if (t == st) {
            render.drawLevel(&clock);
            var f = try std.Io.Dir.cwd().createFile(io, args[6], .{});
            defer f.close(io);
            var b2: [4096]u8 = undefined;
            var w2 = f.writer(io, &b2);
            try w2.interface.print("P6\n320 200\n255\n", .{});
            for (render.fb) |px| try w2.interface.writeAll(&render.palette[px]);
            try w2.interface.flush();
        };
        const regions = [_][2]usize{ .{ 0, 0x100 }, .{ 0x200, 0x400 }, .{ 0x4af8, 0x5318 }, .{ 0x3400, 0x3500 }, .{ 0x2480, 0x24a0 }, .{ 0x6220, 0x6240 }, .{ 0x740, 0x780 } };
        for (regions) |r| try fw.interface.writeAll(m.ds[r[0]..r[1]]);
        if (m.w(0x64) != 0 or m.ds[0x75c] != 0) {
            std.debug.print("end {d} {d} at tick {d}\n", .{ m.w(0x64), m.ds[0x75c], t });
            break;
        }
    }
    try fw.interface.flush();
}
