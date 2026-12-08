//! Tabulates the level-code routines of the THEMES\THEME.DAT overlay
//! (0xD1A encode, 0xD36 decode) by running them in the 8086 interpreter.
//!   verify-tab <unpacked ANT image> <relocs.txt> <decrypted THEME.DAT> <0=encode|1=decode> <from> <to>
const std = @import("std");
const cpu = @import("cpu.zig");

const BASE: u16 = 0x1000;
const DSEG: u16 = BASE + 0xc84;
const OVL: u16 = 0x5000;

fn intHook(n: u8) bool {
    return n == 0x21 or n == 0x10 or n == 0x16;
}

pub fn main(init: std.process.Init) !void {
    const io = init.io;
    const gpa = init.arena.allocator();
    const args = try init.minimal.args.toSlice(gpa);
    if (args.len < 7) {
        std.debug.print("usage: verify-tab <ANT image> <relocs> <THEME.DAT> <0|1> <from> <to>\n", .{});
        std.process.exit(1);
    }
    const cwd = std.Io.Dir.cwd();
    const base: u32 = @as(u32, BASE) << 4;
    const img = try cwd.readFileAlloc(io, args[1], gpa, .limited(1 << 20));
    @memcpy(cpu.M[base..][0..@min(img.len, 0xf000)], img[0..@min(img.len, 0xf000)]);
    const rel = try cwd.readFileAlloc(io, args[2], gpa, .limited(1 << 16));
    var it = std.mem.tokenizeAny(u8, rel, " \r\n\t");
    while (it.next()) |t| {
        const a = base + try std.fmt.parseInt(u32, t, 16);
        const v = std.mem.readInt(u16, cpu.M[a..][0..2], .little) +% BASE;
        std.mem.writeInt(u16, cpu.M[a..][0..2], v, .little);
    }
    const ovl_base: u32 = @as(u32, OVL) << 4;
    const ovl = try cwd.readFileAlloc(io, args[3], gpa, .limited(0x10000));
    @memcpy(cpu.M[ovl_base..][0..ovl.len], ovl);
    const ds: u32 = @as(u32, DSEG) << 4;
    const o1 = std.mem.readInt(u16, cpu.M[ovl_base..][0..2], .little);
    const o2 = std.mem.readInt(u16, cpu.M[ovl_base + 2 ..][0..2], .little);
    std.mem.writeInt(u16, cpu.M[ds + 0x4e ..][0..2], o1, .little);
    std.mem.writeInt(u16, cpu.M[ds + 0x50 ..][0..2], OVL, .little);
    std.mem.writeInt(u16, cpu.M[ds + 0x52 ..][0..2], o2, .little);
    std.mem.writeInt(u16, cpu.M[ds + 0x54 ..][0..2], OVL, .little);
    cpu.int_hook = intHook;
    cpu.S[cpu.CS] = BASE;
    cpu.S[cpu.DS] = DSEG;
    cpu.S[cpu.SS] = DSEG;
    cpu.S[cpu.ES] = DSEG;

    const which = try std.fmt.parseInt(u32, args[4], 10);
    const lo = try std.fmt.parseInt(u32, args[5], 10);
    const hi = try std.fmt.parseInt(u32, args[6], 10);
    // every call starts from the same memory
    const save_ovl = try gpa.dupe(u8, cpu.M[ovl_base..][0..0x10000]);
    const save_ds = try gpa.dupe(u8, cpu.M[ds..][0..0x10000]);

    var buf: [1 << 16]u8 = undefined;
    var fw = std.Io.File.stdout().writer(io, &buf);
    const out = &fw.interface;
    var i = lo;
    while (i <= hi) : (i += 1) {
        @memcpy(cpu.M[ovl_base..][0..0x10000], save_ovl);
        @memcpy(cpu.M[ds..][0..0x10000], save_ds);
        cpu.R[cpu.SP] = 0xfff0;
        cpu.FL = 0x202;
        cpu.icount = 0;
        cpu.callFn(if (which != 0) 0xd36 else 0xd1a, &.{@truncate(i)});
        try out.print("{d} {d}\n", .{ i, @as(i16, @bitCast(cpu.R[cpu.AX])) });
    }
    try out.flush();
}
