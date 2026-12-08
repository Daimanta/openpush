//! Runs the original AdLib driver code in the 8086 interpreter and prints
//! its OPL register writes as "tick register value", like openpush-drvtest
//! does for the Zig port.
//!   verify-drvtest <unpacked driver file> <song> <ticks> [effect@tick ...]
const std = @import("std");
const cpu = @import("cpu.zig");

const SEG: u16 = 0x2000;
var reg: u8 = 0;
var tick_no: u32 = 0;
var out: *std.Io.Writer = undefined;

fn outHook(port: u16, v: u8) void {
    if (port == 0x388) {
        reg = v;
    } else if (port == 0x389) {
        out.print("{d} {x:0>2} {x:0>2}\n", .{ tick_no, reg, v }) catch {};
    }
}

pub fn main(init: std.process.Init) !void {
    const io = init.io;
    const gpa = init.arena.allocator();
    const args = try init.minimal.args.toSlice(gpa);
    if (args.len < 4) {
        std.debug.print("usage: verify-drvtest <driver> <song> <ticks> [effect@tick ...]\n", .{});
        std.process.exit(1);
    }
    const base: u32 = @as(u32, SEG) << 4;
    const img = try std.Io.Dir.cwd().readFileAlloc(io, args[1], gpa, .limited(0x10000));
    @memcpy(cpu.M[base..][0..img.len], img);
    var buf: [1 << 16]u8 = undefined;
    var fw = std.Io.File.stdout().writer(io, &buf);
    out = &fw.interface;
    cpu.out_hook = outHook;
    cpu.S[cpu.SS] = 0x5000;
    cpu.R[cpu.SP] = 0xfff0;
    const m = cpu.M[base..];
    const song = try std.fmt.parseInt(u8, args[2], 10);
    const ticks = try std.fmt.parseInt(u32, args[3], 10);
    m[9] = 0;
    m[8] = song;
    while (tick_no < ticks) : (tick_no += 1) {
        for (args[4..]) |a| {
            var sp = std.mem.splitScalar(u8, a, '@');
            const s = try std.fmt.parseInt(u8, sp.next().?, 10);
            const t = try std.fmt.parseInt(u32, sp.next().?, 10);
            if (t == tick_no and m[0xa] == 0) m[0xa] = s;
        }
        // a far call of the driver's entry, returning to 0xFFFF:0xFFFE
        cpu.push(0xffff);
        cpu.push(0xfffe);
        cpu.S[cpu.CS] = SEG;
        cpu.IP = 0;
        cpu.S[cpu.DS] = SEG;
        cpu.S[cpu.ES] = SEG;
        cpu.runUntil(0xffff, 0xfffe);
        cpu.S[cpu.CS] = SEG;
    }
    try out.flush();
}
