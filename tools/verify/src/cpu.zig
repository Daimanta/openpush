//! A small 8086 interpreter, just enough to run the original game's
//! routines (ANT.EXE, the THEME.DAT overlay, the AdLib driver) so their
//! results can be compared with the Zig port.
const std = @import("std");

pub const AX = 0;
pub const CX = 1;
pub const DX = 2;
pub const BX = 3;
pub const SP = 4;
pub const BP = 5;
pub const SI = 6;
pub const DI = 7;
pub const ES = 0;
pub const CS = 1;
pub const SS = 2;
pub const DS = 3;

const CF: u16 = 0x1;
const PF: u16 = 0x4;
const AF: u16 = 0x10;
const ZF: u16 = 0x40;
const SF: u16 = 0x80;
const DF: u16 = 0x400;
const OF: u16 = 0x800;

/// 1 MiB plus the 64 KiB above it that segment:offset can reach.
pub var M: [0x110000]u8 = @splat(0);
pub var R: [8]u16 = @splat(0); // ax cx dx bx sp bp si di
pub var S: [4]u16 = @splat(0); // es cs ss ds
pub var IP: u16 = 0;
pub var FL: u16 = 0;
pub var icount: u64 = 0;

/// Native replacements for routines at CS 0x1000; return true if the
/// hook did the routine's work including its return.
pub const HookFn = *const fn () bool;
pub var hooks: [65536]?HookFn = @splat(null);
pub var int_hook: ?*const fn (u8) bool = null;
pub var out_hook: ?*const fn (u16, u8) void = null;

pub fn lin(s: u16, o: u16) u32 {
    return (@as(u32, s) << 4) + o;
}
pub fn rb(s: u16, o: u16) u8 {
    return M[lin(s, o)];
}
pub fn rw(s: u16, o: u16) u16 {
    return @as(u16, M[lin(s, o)]) | (@as(u16, M[lin(s, o +% 1)]) << 8);
}
pub fn wb(s: u16, o: u16, v: u8) void {
    M[lin(s, o)] = v;
}
pub fn ww(s: u16, o: u16, v: u16) void {
    M[lin(s, o)] = @truncate(v);
    M[lin(s, o +% 1)] = @truncate(v >> 8);
}
fn fetchb() u8 {
    const v = rb(S[CS], IP);
    IP +%= 1;
    return v;
}
fn fetchw() u16 {
    const v = rw(S[CS], IP);
    IP +%= 2;
    return v;
}
pub fn push(v: u16) void {
    R[SP] -%= 2;
    ww(S[SS], R[SP], v);
}
pub fn pop() u16 {
    const v = rw(S[SS], R[SP]);
    R[SP] +%= 2;
    return v;
}
fn r8(r: u3) u8 {
    return if (r < 4) @truncate(R[r]) else @truncate(R[r - 4] >> 8);
}
fn s8r(r: u3, v: u8) void {
    if (r < 4) R[r] = (R[r] & 0xff00) | v else R[r - 4] = (R[r - 4] & 0xff) | (@as(u16, v) << 8);
}

var seg_ovr: ?u2 = null;
var mod_: u2 = 0;
var reg_: u3 = 0;
var rm_: u3 = 0;
var ea_off: u16 = 0;
var ea_seg: u16 = 0;

fn modrm() void {
    const m = fetchb();
    mod_ = @intCast(m >> 6);
    reg_ = @intCast((m >> 3) & 7);
    rm_ = @intCast(m & 7);
    if (mod_ == 3) return;
    var o: u16 = 0;
    var defseg: u2 = DS;
    switch (rm_) {
        0 => o = R[BX] +% R[SI],
        1 => o = R[BX] +% R[DI],
        2 => {
            o = R[BP] +% R[SI];
            defseg = SS;
        },
        3 => {
            o = R[BP] +% R[DI];
            defseg = SS;
        },
        4 => o = R[SI],
        5 => o = R[DI],
        6 => if (mod_ == 0) {
            o = fetchw();
        } else {
            o = R[BP];
            defseg = SS;
        },
        7 => o = R[BX],
    }
    if (mod_ == 1) {
        o +%= @bitCast(@as(i16, @as(i8, @bitCast(fetchb()))));
    } else if (mod_ == 2) o +%= fetchw();
    ea_off = o;
    ea_seg = S[seg_ovr orelse defseg];
}
fn getrm8() u8 {
    return if (mod_ == 3) r8(rm_) else rb(ea_seg, ea_off);
}
fn getrm16() u16 {
    return if (mod_ == 3) R[rm_] else rw(ea_seg, ea_off);
}
fn setrm8(v: u8) void {
    if (mod_ == 3) s8r(rm_, v) else wb(ea_seg, ea_off, v);
}
fn setrm16(v: u16) void {
    if (mod_ == 3) R[rm_] = v else ww(ea_seg, ea_off, v);
}
fn parity(v0: u8) bool {
    var v = v0;
    v ^= v >> 4;
    v ^= v >> 2;
    v ^= v >> 1;
    return v & 1 == 0;
}
fn szp(r: u32, w: bool) void {
    FL &= ~(ZF | SF | PF);
    const m: u32 = if (w) 0xffff else 0xff;
    if (r & m == 0) FL |= ZF;
    if (r & @as(u32, if (w) 0x8000 else 0x80) != 0) FL |= SF;
    if (parity(@truncate(r))) FL |= PF;
}

/// The eight arithmetic operations of opcodes 00-3F / 80-83.
fn alu(op: u3, a: u32, b: u32, w: bool) u32 {
    const m: u32 = if (w) 0xffff else 0xff;
    const sb: u32 = if (w) 0x8000 else 0x80;
    const c: u32 = FL & CF;
    var r: u32 = 0;
    switch (op) {
        0, 2 => {
            r = a + b + (if (op == 2) c else 0);
            FL &= ~(CF | OF | AF);
            if (r > m) FL |= CF;
            if ((~(a ^ b)) & (a ^ r) & sb != 0) FL |= OF;
            if ((a ^ b ^ r) & 0x10 != 0) FL |= AF;
        },
        1 => {
            r = a | b;
            FL &= ~(CF | OF);
        },
        3 => {
            r = a -% b -% c;
            FL &= ~(CF | OF | AF);
            if (b + c > a) FL |= CF;
            if ((a ^ b) & (a ^ r) & sb != 0) FL |= OF;
            if ((a ^ b ^ r) & 0x10 != 0) FL |= AF;
        },
        4 => {
            r = a & b;
            FL &= ~(CF | OF);
        },
        5, 7 => {
            r = a -% b;
            FL &= ~(CF | OF | AF);
            if (b > a) FL |= CF;
            if ((a ^ b) & (a ^ r) & sb != 0) FL |= OF;
            if ((a ^ b ^ r) & 0x10 != 0) FL |= AF;
        },
        6 => {
            r = a ^ b;
            FL &= ~(CF | OF);
        },
    }
    r &= m;
    szp(r, w);
    return r;
}

/// Rotates and shifts (D0-D3).
fn shift(op: u3, v0: u32, cnt: u32, w: bool) u32 {
    const m: u32 = if (w) 0xffff else 0xff;
    const sb: u32 = if (w) 0x8000 else 0x80;
    var v = v0;
    if (cnt == 0) return v;
    var i: u32 = 0;
    while (i < cnt) : (i += 1) {
        var c: u16 = 0;
        switch (op) {
            0 => { // rol
                c = @intFromBool(v & sb != 0);
                v = ((v << 1) | c) & m;
            },
            1 => { // ror
                c = @intCast(v & 1);
                v = (v >> 1) | (if (c != 0) sb else 0);
            },
            2 => { // rcl
                c = @intFromBool(v & sb != 0);
                v = ((v << 1) | (FL & CF)) & m;
            },
            3 => { // rcr
                c = @intCast(v & 1);
                v = (v >> 1) | (if (FL & CF != 0) sb else 0);
            },
            4, 6 => { // shl
                c = @intFromBool(v & sb != 0);
                v = (v << 1) & m;
            },
            5 => { // shr
                c = @intCast(v & 1);
                v >>= 1;
            },
            7 => { // sar
                c = @intCast(v & 1);
                v = (v >> 1) | (v & sb);
            },
        }
        FL = (FL & ~CF) | c;
    }
    if (op >= 4) szp(v, w);
    // OF for a count of 1
    if (cnt == 1) {
        FL &= ~OF;
        if (op == 0 or op == 2 or op == 4 or op == 6) {
            if (@intFromBool(v & sb != 0) ^ (FL & CF) != 0) FL |= OF;
        } else if (op == 1 or op == 3) {
            if (((v << 1) ^ v) & sb != 0) FL |= OF;
        }
    }
    return v;
}

fn cond(c: u4) bool {
    const r = switch (c >> 1) {
        0 => FL & OF != 0,
        1 => FL & CF != 0,
        2 => FL & ZF != 0,
        3 => FL & CF != 0 or FL & ZF != 0,
        4 => FL & SF != 0,
        5 => FL & PF != 0,
        6 => (FL & SF != 0) != (FL & OF != 0),
        else => FL & ZF != 0 or ((FL & SF != 0) != (FL & OF != 0)),
    };
    return if (c & 1 != 0) !r else r;
}

fn fail(comptime fmt: []const u8, args: anytype) noreturn {
    std.debug.print(fmt ++ "\n", args);
    std.process.exit(1);
}

fn doInt(n: u8) void {
    push(FL);
    push(S[CS]);
    push(IP);
    FL &= ~@as(u16, 0x100 | 0x200);
    IP = @as(u16, M[@as(u32, n) * 4]) | (@as(u16, M[@as(u32, n) * 4 + 1]) << 8);
    S[CS] = @as(u16, M[@as(u32, n) * 4 + 2]) | (@as(u16, M[@as(u32, n) * 4 + 3]) << 8);
}

fn rel8() u16 {
    return @bitCast(@as(i16, @as(i8, @bitCast(fetchb()))));
}

/// One instruction (with the trap flag honoured).
pub fn step() void {
    const tf = FL & 0x100;
    stepInner();
    if (tf != 0 and FL & 0x100 != 0) doInt(1);
}

fn stepInner() void {
    seg_ovr = null;
    var rep: u2 = 0;
    var op: u8 = undefined;
    while (true) {
        op = fetchb();
        switch (op) {
            0x26 => seg_ovr = ES,
            0x2e => seg_ovr = CS,
            0x36 => seg_ovr = SS,
            0x3e => seg_ovr = DS,
            0xf3 => rep = 1,
            0xf2 => rep = 2,
            else => break,
        }
    }
    icount += 1;
    if (op < 0x40 and op & 7 < 6) {
        const a: u3 = @intCast(op >> 3);
        switch (op & 7) {
            0 => {
                modrm();
                const r = alu(a, getrm8(), r8(reg_), false);
                if (a != 7) setrm8(@truncate(r));
            },
            1 => {
                modrm();
                const r = alu(a, getrm16(), R[reg_], true);
                if (a != 7) setrm16(@truncate(r));
            },
            2 => {
                modrm();
                const r = alu(a, r8(reg_), getrm8(), false);
                if (a != 7) s8r(reg_, @truncate(r));
            },
            3 => {
                modrm();
                const r = alu(a, R[reg_], getrm16(), true);
                if (a != 7) R[reg_] = @truncate(r);
            },
            4 => {
                const bv = fetchb();
                const r = alu(a, R[AX] & 0xff, bv, false);
                if (a != 7) s8r(0, @truncate(r));
            },
            5 => {
                const wv = fetchw();
                const r = alu(a, R[AX], wv, true);
                if (a != 7) R[AX] = @truncate(r);
            },
            else => unreachable,
        }
        return;
    }
    const ovr = S[seg_ovr orelse DS];
    switch (op) {
        0x06 => push(S[ES]),
        0x07 => S[ES] = pop(),
        0x0e => push(S[CS]),
        0x16 => push(S[SS]),
        0x17 => S[SS] = pop(),
        0x1e => push(S[DS]),
        0x1f => S[DS] = pop(),
        0x40...0x47 => {
            const c = FL & CF;
            R[op & 7] = @truncate(alu(0, R[op & 7], 1, true));
            FL = (FL & ~CF) | c;
        },
        0x48...0x4f => {
            const c = FL & CF;
            R[op & 7] = @truncate(alu(5, R[op & 7], 1, true));
            FL = (FL & ~CF) | c;
        },
        0x50...0x57 => push(R[op & 7]),
        0x58...0x5f => R[op & 7] = pop(),
        0x70...0x7f => {
            const d = rel8();
            if (cond(@intCast(op & 0xf))) IP +%= d;
        },
        0x80, 0x82 => {
            modrm();
            const bv = fetchb();
            const r = alu(reg_, getrm8(), bv, false);
            if (reg_ != 7) setrm8(@truncate(r));
        },
        0x81 => {
            modrm();
            const wv = fetchw();
            const r = alu(reg_, getrm16(), wv, true);
            if (reg_ != 7) setrm16(@truncate(r));
        },
        0x83 => {
            modrm();
            const wv = rel8();
            const r = alu(reg_, getrm16(), wv, true);
            if (reg_ != 7) setrm16(@truncate(r));
        },
        0x84 => {
            modrm();
            _ = alu(4, getrm8(), r8(reg_), false);
        },
        0x85 => {
            modrm();
            _ = alu(4, getrm16(), R[reg_], true);
        },
        0x86 => {
            modrm();
            const a = getrm8();
            setrm8(r8(reg_));
            s8r(reg_, a);
        },
        0x87 => {
            modrm();
            const a = getrm16();
            setrm16(R[reg_]);
            R[reg_] = a;
        },
        0x88 => {
            modrm();
            setrm8(r8(reg_));
        },
        0x89 => {
            modrm();
            setrm16(R[reg_]);
        },
        0x8a => {
            modrm();
            s8r(reg_, getrm8());
        },
        0x8b => {
            modrm();
            R[reg_] = getrm16();
        },
        0x8c => {
            modrm();
            setrm16(S[reg_ & 3]);
        },
        0x8d => {
            modrm();
            R[reg_] = ea_off;
        },
        0x8e => {
            modrm();
            S[reg_ & 3] = getrm16();
        },
        0x8f => {
            modrm();
            setrm16(pop());
        },
        0x90 => {},
        0x91...0x97 => {
            const t = R[AX];
            R[AX] = R[op & 7];
            R[op & 7] = t;
        },
        0x98 => R[AX] = @bitCast(@as(i16, @as(i8, @bitCast(@as(u8, @truncate(R[AX])))))),
        0x99 => R[DX] = if (R[AX] & 0x8000 != 0) 0xffff else 0,
        0x9c => push(FL),
        0x9d => FL = pop(),
        0xa0 => {
            const o = fetchw();
            s8r(0, rb(ovr, o));
        },
        0xa1 => {
            const o = fetchw();
            R[AX] = rw(ovr, o);
        },
        0xa2 => {
            const o = fetchw();
            wb(ovr, o, @truncate(R[AX]));
        },
        0xa3 => {
            const o = fetchw();
            ww(ovr, o, R[AX]);
        },
        0xa4, 0xa5, 0xa6, 0xa7, 0xaa, 0xab, 0xac, 0xad, 0xae, 0xaf => strOp(op, rep, ovr),
        0xa8 => _ = alu(4, R[AX] & 0xff, fetchb(), false),
        0xa9 => _ = alu(4, R[AX], fetchw(), true),
        0xb0...0xb7 => s8r(@intCast(op & 7), fetchb()),
        0xb8...0xbf => R[op & 7] = fetchw(),
        0xc2 => {
            const n = fetchw();
            IP = pop();
            R[SP] +%= n;
        },
        0xc3 => IP = pop(),
        0xc4 => {
            modrm();
            R[reg_] = rw(ea_seg, ea_off);
            S[ES] = rw(ea_seg, ea_off +% 2);
        },
        0xc5 => {
            modrm();
            R[reg_] = rw(ea_seg, ea_off);
            S[DS] = rw(ea_seg, ea_off +% 2);
        },
        0xc6 => {
            modrm();
            setrm8(fetchb());
        },
        0xc7 => {
            modrm();
            setrm16(fetchw());
        },
        0xca => {
            const n = fetchw();
            IP = pop();
            S[CS] = pop();
            R[SP] +%= n;
        },
        0xcb => {
            IP = pop();
            S[CS] = pop();
        },
        0xcc => doInt(3),
        0xcd => {
            const n = fetchb();
            if (int_hook) |h| {
                if (h(n)) return;
            }
            doInt(n);
        },
        0xce => if (FL & OF != 0) doInt(4),
        0xcf => {
            IP = pop();
            S[CS] = pop();
            FL = pop();
        },
        0xd0 => {
            modrm();
            setrm8(@truncate(shift(reg_, getrm8(), 1, false)));
        },
        0xd1 => {
            modrm();
            setrm16(@truncate(shift(reg_, getrm16(), 1, true)));
        },
        0xd2 => {
            modrm();
            setrm8(@truncate(shift(reg_, getrm8(), R[CX] & 0x1f, false)));
        },
        0xd3 => {
            modrm();
            setrm16(@truncate(shift(reg_, getrm16(), R[CX] & 0x1f, true)));
        },
        0xe0, 0xe1, 0xe2 => {
            const d = rel8();
            R[CX] -%= 1;
            const go = R[CX] != 0 and switch (op) {
                0xe0 => FL & ZF == 0,
                0xe1 => FL & ZF != 0,
                else => true,
            };
            if (go) IP +%= d;
        },
        0xe3 => {
            const d = rel8();
            if (R[CX] == 0) IP +%= d;
        },
        0xe4 => {
            _ = fetchb();
            s8r(0, 0);
        },
        0xe6 => {
            const p = fetchb();
            if (out_hook) |h| h(p, @truncate(R[AX]));
        },
        0xec => s8r(0, 0),
        0xee => if (out_hook) |h| h(R[DX], @truncate(R[AX])),
        0xe8 => {
            const d = fetchw();
            push(IP);
            IP +%= d;
        },
        0xe9 => {
            const d = fetchw();
            IP +%= d;
        },
        0xea => {
            const o = fetchw();
            const s = fetchw();
            IP = o;
            S[CS] = s;
        },
        0xeb => {
            const d = rel8();
            IP +%= d;
        },
        0xf5 => FL ^= CF,
        0xf8 => FL &= ~CF,
        0xf9 => FL |= CF,
        0xfa, 0xfb => {},
        0xfc => FL &= ~DF,
        0xfd => FL |= DF,
        0xf6, 0xf7 => group3(op & 1 != 0),
        0xfe => {
            modrm();
            const c = FL & CF;
            const v = getrm8();
            switch (reg_) {
                0 => setrm8(@truncate(alu(0, v, 1, false))),
                1 => setrm8(@truncate(alu(5, v, 1, false))),
                else => fail("unimpl op {x:0>2} at {x:0>4}:{x:0>4}", .{ op, S[CS], IP }),
            }
            FL = (FL & ~CF) | c;
        },
        0xff => {
            modrm();
            switch (reg_) {
                0, 1 => {
                    const c = FL & CF;
                    setrm16(@truncate(alu(if (reg_ == 0) 0 else 5, getrm16(), 1, true)));
                    FL = (FL & ~CF) | c;
                },
                2 => {
                    const t = getrm16();
                    push(IP);
                    IP = t;
                },
                3 => {
                    const o = rw(ea_seg, ea_off);
                    const s = rw(ea_seg, ea_off +% 2);
                    push(S[CS]);
                    push(IP);
                    IP = o;
                    S[CS] = s;
                },
                4 => IP = getrm16(),
                5 => {
                    IP = rw(ea_seg, ea_off);
                    S[CS] = rw(ea_seg, ea_off +% 2);
                },
                6 => push(getrm16()),
                else => fail("unimpl op {x:0>2} at {x:0>4}:{x:0>4}", .{ op, S[CS], IP }),
            }
        },
        else => fail("unimpl op {x:0>2} at {x:0>4}:{x:0>4}", .{ op, S[CS], IP -% 1 }),
    }
}

/// MOVS, CMPS, STOS, LODS, SCAS with their REP prefixes.
fn strOp(op: u8, rep: u2, ss: u16) void {
    const w = op & 1 != 0;
    const d: u16 = if (FL & DF != 0) (if (w) 0xfffe else 0xffff) else (if (w) 2 else 1);
    while (true) {
        if (rep != 0 and R[CX] == 0) break;
        switch (op & ~@as(u8, 1)) {
            0xa4 => {
                if (w) ww(S[ES], R[DI], rw(ss, R[SI])) else wb(S[ES], R[DI], rb(ss, R[SI]));
                R[SI] +%= d;
                R[DI] +%= d;
            },
            0xaa => {
                if (w) ww(S[ES], R[DI], R[AX]) else wb(S[ES], R[DI], @truncate(R[AX]));
                R[DI] +%= d;
            },
            0xac => {
                if (w) R[AX] = rw(ss, R[SI]) else s8r(0, rb(ss, R[SI]));
                R[SI] +%= d;
            },
            0xa6 => {
                if (w) _ = alu(7, rw(ss, R[SI]), rw(S[ES], R[DI]), true) else _ = alu(7, rb(ss, R[SI]), rb(S[ES], R[DI]), false);
                R[SI] +%= d;
                R[DI] +%= d;
            },
            0xae => {
                if (w) _ = alu(7, R[AX], rw(S[ES], R[DI]), true) else _ = alu(7, R[AX] & 0xff, rb(S[ES], R[DI]), false);
                R[DI] +%= d;
            },
            else => unreachable,
        }
        if (rep == 0) break;
        R[CX] -%= 1;
        const k = op & ~@as(u8, 1);
        if (k == 0xa6 or k == 0xae) {
            if (rep == 1 and FL & ZF == 0) break;
            if (rep == 2 and FL & ZF != 0) break;
        }
    }
}

/// F6/F7: TEST, NOT, NEG, MUL, IMUL, DIV, IDIV.
fn group3(w: bool) void {
    modrm();
    const v: u32 = if (w) getrm16() else getrm8();
    switch (reg_) {
        0, 1 => _ = if (w) alu(4, v, fetchw(), true) else alu(4, v, fetchb(), false),
        2 => if (w) setrm16(@truncate(~v)) else setrm8(@truncate(~v)),
        3 => {
            const r = alu(5, 0, v, w);
            if (w) setrm16(@truncate(r)) else setrm8(@truncate(r));
        },
        4 => if (w) {
            const r: u32 = @as(u32, R[AX]) * v;
            R[AX] = @truncate(r);
            R[DX] = @truncate(r >> 16);
            FL &= ~(CF | OF);
            if (R[DX] != 0) FL |= CF | OF;
        } else {
            const r: u16 = @intCast((R[AX] & 0xff) * v);
            R[AX] = r;
            FL &= ~(CF | OF);
            if (r >> 8 != 0) FL |= CF | OF;
        },
        5 => if (w) {
            const r: i32 = @as(i32, @as(i16, @bitCast(R[AX]))) * @as(i16, @bitCast(@as(u16, @truncate(v))));
            R[AX] = @truncate(@as(u32, @bitCast(r)));
            R[DX] = @truncate(@as(u32, @bitCast(r)) >> 16);
            FL &= ~(CF | OF);
            if (r != @as(i16, @truncate(r))) FL |= CF | OF;
        } else {
            const r: i16 = @as(i16, @as(i8, @bitCast(@as(u8, @truncate(R[AX]))))) * @as(i8, @bitCast(@as(u8, @truncate(v))));
            R[AX] = @bitCast(r);
            FL &= ~(CF | OF);
            if (r != @as(i8, @truncate(r))) FL |= CF | OF;
        },
        6 => if (w) {
            const n: u32 = (@as(u32, R[DX]) << 16) | R[AX];
            if (v == 0) fail("div0 at {x:0>4}", .{IP});
            R[AX] = @truncate(n / v);
            R[DX] = @truncate(n % v);
        } else {
            const n: u16 = R[AX];
            if (v == 0) fail("div0", .{});
            s8r(0, @truncate(n / v));
            s8r(4, @truncate(n % v));
        },
        7 => if (w) {
            const n: i32 = @bitCast((@as(u32, R[DX]) << 16) | R[AX]);
            const dv: i32 = @as(i16, @bitCast(@as(u16, @truncate(v))));
            if (dv == 0) fail("idiv0 at {x:0>4}", .{IP});
            R[AX] = @truncate(@as(u32, @bitCast(@divTrunc(n, dv))));
            R[DX] = @truncate(@as(u32, @bitCast(@rem(n, dv))));
        } else {
            const n: i16 = @bitCast(R[AX]);
            const dv: i16 = @as(i8, @bitCast(@as(u8, @truncate(v))));
            if (dv == 0) fail("idiv0", .{});
            s8r(0, @truncate(@as(u16, @bitCast(@divTrunc(n, dv)))));
            s8r(4, @truncate(@as(u16, @bitCast(@rem(n, dv)))));
        },
    }
}

/// Runs until CS:IP reaches the given address; routines at CS 0x1000 with
/// a hook run natively.
pub fn runUntil(cs: u16, ip: u16) void {
    while (!(S[CS] == cs and IP == ip)) {
        if (S[CS] == 0x1000) {
            if (hooks[IP]) |h| {
                if (h()) continue;
            }
        }
        step();
    }
}

/// Calls the near routine at 0x1000:`addr` with C (cdecl) arguments.
pub fn callFn(addr: u16, args: []const u16) void {
    var i = args.len;
    while (i > 0) {
        i -= 1;
        push(args[i]);
    }
    push(0xffff);
    S[CS] = 0x1000;
    IP = addr;
    runUntil(0x1000, 0xffff);
    R[SP] +%= @intCast(2 * args.len);
}
