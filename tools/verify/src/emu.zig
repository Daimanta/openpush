//! Runs the original game logic of ANT.EXE in the 8086 interpreter: plays
//! a level's recorded demo and dumps the game state after every tick, for
//! comparison with openpush-replay (compare.py).
//!   verify-emu <game dir> <level> <ticks> <dump file> <unpacked ANT image> <relocs.txt>
const std = @import("std");
const cpu = @import("cpu.zig");
const rnc = @import("rnc.zig");

const BASE: u16 = 0x1000;
const DSEG: u16 = BASE + 0xc84;

var io: std.Io = undefined;
var gpa: std.mem.Allocator = undefined;
var game: []const u8 = "";

fn dsp(off: u16) u32 {
    return (@as(u32, DSEG) << 4) + off;
}
fn dsw(off: u16) u16 {
    return std.mem.readInt(u16, cpu.M[dsp(off)..][0..2], .little);
}
fn setDsw(off: u16, v: u16) void {
    std.mem.writeInt(u16, cpu.M[dsp(off)..][0..2], v, .little);
}
/// Argument `i` of a hooked cdecl routine (above its return address).
fn arg(i: u16) u16 {
    return cpu.rw(cpu.S[cpu.SS], cpu.R[cpu.SP] +% 2 +% 2 * i);
}
fn retAx(v: u16) bool {
    cpu.R[cpu.AX] = v;
    cpu.IP = cpu.pop();
    return true;
}
fn ret0() bool {
    return retAx(0);
}

var heap: u32 = 0x30000; // linear
/// 0xBDCA / 0xAF49: far allocation.
fn hAlloc() bool {
    const n: u32 = arg(0);
    const seg: u16 = @intCast(heap >> 4);
    heap += (n + 15) & ~@as(u32, 15);
    cpu.R[cpu.DX] = seg;
    return retAx(0);
}

fn gamePath(buf: []u8, name: []const u8) ![]const u8 {
    const p = try std.fmt.bufPrint(buf, "{s}/{s}", .{ game, name });
    for (p[game.len..]) |*c| if (c.* == '\\') {
        c.* = '/';
    };
    return p;
}

/// 0x83A4(name, off, seg): load a (packed) file to a far address.
fn hLoad() bool {
    var name_buf: [64]u8 = undefined;
    const p = arg(0);
    var i: usize = 0;
    while (i < 63 and cpu.M[dsp(p +% @as(u16, @intCast(i)))] != 0) : (i += 1) name_buf[i] = cpu.M[dsp(p +% @as(u16, @intCast(i)))];
    const off = arg(1);
    const seg = arg(2);
    var pb: [512]u8 = undefined;
    const path = gamePath(&pb, name_buf[0..i]) catch fatal("path too long", .{});
    const data = rnc.loadFile(io, gpa, path) catch fatal("load fail {s}", .{path});
    defer gpa.free(data);
    const dst = (@as(u32, seg) << 4) + off;
    @memcpy(cpu.M[dst..][0..data.len], data);
    cpu.R[cpu.DX] = seg;
    return retAx(off);
}

var input_val: u16 = 0;
fn hInput() bool {
    return retAx(input_val);
}

fn fatal(comptime fmt: []const u8, args: anytype) noreturn {
    std.debug.print(fmt ++ "\n", args);
    std.process.exit(1);
}

/// Memory regions dumped after every tick (same as compare.py).
const regions = [_][2]u16{ .{ 0, 0x100 }, .{ 0x200, 0x400 }, .{ 0x4af8, 0x5318 }, .{ 0x3400, 0x3500 }, .{ 0x2480, 0x24a0 }, .{ 0x6220, 0x6240 }, .{ 0x740, 0x780 } };

pub fn main(init: std.process.Init) !void {
    io = init.io;
    gpa = init.arena.allocator();
    const args = try init.minimal.args.toSlice(gpa);
    if (args.len < 7) fatal("usage: verify-emu <game dir> <level> <ticks> <dump> <ANT image> <relocs>", .{});
    game = args[1];
    const level = args[2];
    const ticks = try std.fmt.parseInt(u32, args[3], 10);
    const cwd = std.Io.Dir.cwd();

    const img = try cwd.readFileAlloc(io, args[5], gpa, .limited(1 << 20));
    const base: u32 = @as(u32, BASE) << 4;
    @memcpy(cpu.M[base..][0..@min(img.len, 0xf000)], img[0..@min(img.len, 0xf000)]);
    // relocations
    const rel = try cwd.readFileAlloc(io, args[6], gpa, .limited(1 << 16));
    var it = std.mem.tokenizeAny(u8, rel, " \r\n\t");
    while (it.next()) |t| {
        const a = base + try std.fmt.parseInt(u32, t, 16);
        const v = std.mem.readInt(u16, cpu.M[a..][0..2], .little) +% BASE;
        std.mem.writeInt(u16, cpu.M[a..][0..2], v, .little);
    }
    cpu.S[cpu.CS] = BASE;
    cpu.S[cpu.DS] = DSEG;
    cpu.S[cpu.SS] = DSEG;
    cpu.S[cpu.ES] = DSEG;
    cpu.R[cpu.SP] = 0xfff0;

    // native replacements
    cpu.hooks[0x83a4] = hLoad;
    cpu.hooks[0xbdca] = hAlloc;
    cpu.hooks[0xaf49] = hAlloc;
    for ([_]u16{ 0xa6fe, 0x81a, 0x83e, 0x82fe, 0x82aa, 0x5100, 0xacd2, 0x1a78, 0x0022, 0xa761, 0xa7f7, 0x88e6, 0xae0a, 0xb918 }) |a| cpu.hooks[a] = ret0;
    cpu.hooks[0xb06b] = hInput;
    setDsw(0x63c, 5); // planes

    // sprite tables
    cpu.callFn(0x3084, &.{});
    cpu.callFn(0x321a, &.{});

    // the level (0x7F9A, done natively)
    {
        var pb: [512]u8 = undefined;
        const path = try std.fmt.bufPrint(&pb, "{s}/SCREENS/{s}.SCR", .{ game, level });
        const scr = rnc.loadFile(io, gpa, path) catch fatal("no level", .{});
        for (0..260) |i| {
            const c = dsp(@intCast(0x4af8 + i * 8));
            cpu.M[c] = scr[i * 6 + 1];
            cpu.M[c + 1] = scr[i * 6];
            cpu.M[c + 2] = scr[i * 6 + 2];
            cpu.M[c + 3] = scr[i * 6 + 3];
            cpu.M[c + 4] = 8;
            cpu.M[c + 5] = 0;
            cpu.M[c + 6] = 0;
            cpu.M[c + 7] = 0;
        }
        @memcpy(cpu.M[dsp(0xcc0)..][0..0x95e], scr[0x618..][0..0x95e]);
    }
    setDsw(0x2490, 0x1234); // rng seed
    setDsw(0xbfa, 1); // demo mode
    cpu.callFn(0x141c, &.{});

    var out: std.ArrayList(u8) = .empty;
    var t: u32 = 0;
    while (t < ticks) : (t += 1) {
        cpu.callFn(0x57f6, &.{});
        cpu.callFn(0x7c54, &.{});
        // the clock interrupt
        if (cpu.M[dsp(0x248f)] != 0) {
            const c = dsp(0x248c);
            cpu.M[c + 2] +%= 1;
            if (cpu.M[c + 2] >= 0x12) {
                cpu.M[c + 2] = 0;
                cpu.M[c + 1] +%= 1;
                if (cpu.M[c + 1] >= 0x3c) {
                    cpu.M[c + 1] = 0;
                    cpu.M[c] +%= 1;
                }
            }
        }
        for (regions) |r| try out.appendSlice(gpa, cpu.M[dsp(r[0])..dsp(r[1])]);
        const ed: i16 = @bitCast(dsw(0x64));
        if (ed != 0 or cpu.M[dsp(0x75c)] != 0) {
            std.debug.print("end {d} {d} at tick {d}\n", .{ ed, cpu.M[dsp(0x75c)], t });
            break;
        }
    }
    try cwd.writeFile(io, .{ .sub_path = args[4], .data = out.items });
    std.debug.print("icount {d}\n", .{cpu.icount});
}
