//! The original game keeps all of its state in one 64 KiB data segment
//! (MS C small model). The port keeps that layout: game logic reads and writes
//! the same offsets the DOS executable did, so tables can be taken straight
//! from ANT.EXE and behaviour (including edge cases that read outside a
//! structure) matches the original exactly.
const std = @import("std");

pub var ds: [0x10000]u8 = @splat(0);

pub inline fn ub(a: u16) u8 {
    return ds[a];
}
pub inline fn b(a: u16) i8 {
    return @bitCast(ds[a]);
}
pub inline fn setb(a: u16, val: i32) void {
    ds[a] = @truncate(@as(u32, @bitCast(val)));
}
pub inline fn uw(a: u16) u16 {
    return @as(u16, ds[a]) | (@as(u16, ds[a +% 1]) << 8);
}
pub inline fn w(a: u16) i16 {
    return @bitCast(uw(a));
}
pub inline fn setw(a: u16, val: i32) void {
    const x: u32 = @bitCast(val);
    ds[a] = @truncate(x);
    ds[a +% 1] = @truncate(x >> 8);
}
pub inline fn incw(a: u16) void {
    setw(a, w(a) +% 1);
}
pub inline fn decw(a: u16) void {
    setw(a, w(a) -% 1);
}
/// Offset arithmetic on DS addresses (16-bit wrap like the original pointers).
pub inline fn off(base: u16, d: anytype) u16 {
    return base +% @as(u16, @bitCast(@as(i16, @truncate(@as(i32, d)))));
}

// ---------------------------------------------------------------- level grid
// 20 x 13 cells of 8 bytes at DS:0x4AF8:
//   +0 u16 background tile, +2 foreground (platform/ladder/door),
//   +3 domino type, +4 domino state (8 = upright), +5..+7 per-domino scratch.
pub const GRID: u16 = 0x4af8;
pub const COLS = 20;
pub const ROWS = 13;
pub const ROW: i16 = 0xa0;
pub const FG = 2;
pub const DOM = 3;
pub const ST = 4;

pub inline fn cell(x: i16, y: i16) u16 {
    return off(GRID, @as(i32, x) * 8 + @as(i32, y) * ROW);
}
pub inline fn fg(c: u16) i8 {
    return b(c +% 2);
}
pub inline fn dom(c: u16) i8 {
    return b(c +% 3);
}
pub inline fn st(c: u16) i8 {
    return b(c +% 4);
}
pub inline fn left(c: u16) u16 {
    return c -% 8;
}
pub inline fn right(c: u16) u16 {
    return c +% 8;
}
pub inline fn up(c: u16) u16 {
    return c -% 0xa0;
}
pub inline fn down(c: u16) u16 {
    return c +% 0xa0;
}
