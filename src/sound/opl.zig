//! Yamaha YM3812 (OPL2, the AdLib chip) emulator.
//!
//! Operators use the chip's log-sine / exponent tables (output = 2^-(logsin
//! + attenuation)), so levels, waveforms and FM modulation depth match the
//! hardware. The envelope generator follows the chip's rate tables (an
//! envelope counter stepped every sample, with per-rate shift and
//! increment patterns). Rhythm mode is not used by Pushover and is not
//! implemented.
const std = @import("std");

/// Native sample rate: 3.579545 MHz / 72.
pub const rate: u32 = 49716;

const logsin: [256]u16 = blk: {
    @setEvalBranchQuota(100000);
    var t: [256]u16 = undefined;
    for (0..256) |i| {
        const x = @sin((@as(f64, @floatFromInt(i)) + 0.5) * std.math.pi / 512.0);
        t[i] = @intFromFloat(@round(-std.math.log2(x) * 256.0));
    }
    break :blk t;
};

const exptab: [256]u16 = blk: {
    @setEvalBranchQuota(100000);
    var t: [256]u16 = undefined;
    for (0..256) |i| {
        const e = std.math.pow(f64, 2.0, @as(f64, @floatFromInt(255 - i)) / 256.0);
        t[i] = @intFromFloat(@round(e * 1024.0));
    }
    break :blk t;
};

fn calcExp(level0: u32) i32 {
    const level = @min(level0, 0x1fff);
    const shift: u5 = @intCast(level >> 8);
    return @intCast((@as(u32, exptab[level & 0xff]) << 1) >> shift);
}

/// One operator sample: `phase` is 10 bits (one cycle = 1024), `env` the
/// total attenuation in 0.1875 dB steps (0..511).
fn calcWave(wf: u2, phase0: u32, env: u32) i32 {
    const phase = phase0 & 0x3ff;
    const att = env << 3;
    const half_sine = (phase & 0x100) != 0;
    const ls: u32 = if (half_sine) logsin[(phase & 0xff) ^ 0xff] else logsin[phase & 0xff];
    switch (wf) {
        0 => {
            const v = calcExp(ls + att);
            return if (phase & 0x200 != 0) ~v else v;
        },
        1 => return if (phase & 0x200 != 0) 0 else calcExp(ls + att),
        2 => return calcExp(ls + att),
        3 => return if (phase & 0x100 != 0) 0 else calcExp(@as(u32, logsin[phase & 0xff]) + att),
    }
}

const mult_tab = [16]u32{ 1, 2, 4, 6, 8, 10, 12, 14, 16, 18, 20, 20, 24, 24, 30, 30 };
const ksl_rom = [16]i32{ 0, 32, 40, 45, 48, 51, 53, 55, 56, 58, 59, 60, 61, 62, 63, 64 };
const ksl_shift = [4]u5{ 31, 1, 2, 0 };

// Envelope rate tables (16 "infinite" rates, 64 rates, 16 padding).
const eg_inc = [15][8]u8{
    .{ 0, 1, 0, 1, 0, 1, 0, 1 }, .{ 0, 1, 0, 1, 1, 1, 0, 1 }, .{ 0, 1, 1, 1, 0, 1, 1, 1 }, .{ 0, 1, 1, 1, 1, 1, 1, 1 },
    .{ 1, 1, 1, 1, 1, 1, 1, 1 }, .{ 1, 1, 1, 2, 1, 1, 1, 2 }, .{ 1, 2, 1, 2, 1, 2, 1, 2 }, .{ 1, 2, 2, 2, 1, 2, 2, 2 },
    .{ 2, 2, 2, 2, 2, 2, 2, 2 }, .{ 2, 2, 2, 4, 2, 2, 2, 4 }, .{ 2, 4, 2, 4, 2, 4, 2, 4 }, .{ 2, 4, 4, 4, 2, 4, 4, 4 },
    .{ 4, 4, 4, 4, 4, 4, 4, 4 }, .{ 8, 8, 8, 8, 8, 8, 8, 8 }, .{ 0, 0, 0, 0, 0, 0, 0, 0 },
};

fn rateSelect(idx: usize) u8 {
    if (idx < 16) return 14;
    if (idx < 16 + 52) return @intCast((idx - 16) % 4);
    if (idx < 16 + 56) return @intCast(4 + (idx - 16 - 52));
    if (idx < 16 + 60) return @intCast(8 + (idx - 16 - 56));
    return 12;
}
fn rateShift(idx: usize) u5 {
    if (idx < 16 or idx >= 16 + 52) return 0;
    return @intCast(12 - (idx - 16) / 4);
}

const EgState = enum { off, attack, decay, sustain, release };

const Slot = struct {
    // registers
    am: bool = false,
    vib: bool = false,
    egt: bool = false,
    ksr: bool = false,
    mult: u4 = 0,
    ksl: u2 = 0,
    tl: u6 = 0,
    ar: u4 = 0,
    dr: u4 = 0,
    sl: u4 = 0,
    rr: u4 = 0,
    wf: u2 = 0,
    // state
    phase: u32 = 0,
    vol: i32 = 511,
    state: EgState = .off,
    out: i32 = 0,
    out_prev: i32 = 0,
};

const Channel = struct {
    fnum: u10 = 0,
    block: u3 = 0,
    key: bool = false,
    fb: u3 = 0,
    con: bool = false,
    slots: [2]Slot = .{ .{}, .{} },
};

pub const Opl = struct {
    ch: [9]Channel = @splat(.{}),
    wse: bool = false,
    dam: bool = false,
    dvb: bool = false,
    nts: bool = false,
    eg_cnt: u32 = 0,
    timer: u32 = 0,
    trem_pos: u32 = 0,
    vib_pos: u3 = 0,

    pub fn reset(o: *Opl) void {
        o.* = .{};
    }

    /// Maps an operator register offset (0..0x15) to (channel, operator).
    fn slotOf(o: *Opl, off: u8) ?*Slot {
        const map = [_]i8{ 0, 1, 2, 0, 1, 2, -1, -1, 3, 4, 5, 3, 4, 5, -1, -1, 6, 7, 8, 6, 7, 8 };
        if (off >= map.len or map[off] < 0) return null;
        const c: usize = @intCast(map[off]);
        const op: usize = if (off % 8 >= 3) 1 else 0;
        return &o.ch[c].slots[op];
    }

    pub fn write(o: *Opl, reg: u8, val: u8) void {
        switch (reg) {
            0x01 => o.wse = val & 0x20 != 0,
            0x08 => o.nts = val & 0x40 != 0,
            0xbd => {
                o.dam = val & 0x80 != 0;
                o.dvb = val & 0x40 != 0;
            },
            0x20...0x35 => if (o.slotOf(reg - 0x20)) |s| {
                s.am = val & 0x80 != 0;
                s.vib = val & 0x40 != 0;
                s.egt = val & 0x20 != 0;
                s.ksr = val & 0x10 != 0;
                s.mult = @truncate(val);
            },
            0x40...0x55 => if (o.slotOf(reg - 0x40)) |s| {
                s.ksl = @truncate(val >> 6);
                s.tl = @truncate(val);
            },
            0x60...0x75 => if (o.slotOf(reg - 0x60)) |s| {
                s.ar = @truncate(val >> 4);
                s.dr = @truncate(val);
            },
            0x80...0x95 => if (o.slotOf(reg - 0x80)) |s| {
                s.sl = @truncate(val >> 4);
                s.rr = @truncate(val);
            },
            0xe0...0xf5 => if (o.slotOf(reg - 0xe0)) |s| {
                s.wf = if (o.wse) @truncate(val) else 0;
            },
            0xa0...0xa8 => {
                const c = &o.ch[reg - 0xa0];
                c.fnum = (c.fnum & 0x300) | val;
            },
            0xb0...0xb8 => {
                const c = &o.ch[reg - 0xb0];
                c.fnum = (c.fnum & 0xff) | (@as(u10, val & 3) << 8);
                c.block = @truncate(val >> 2);
                const key = val & 0x20 != 0;
                if (key and !c.key) {
                    for (&c.slots) |*s| o.keyOn(c, s);
                } else if (!key and c.key) {
                    for (&c.slots) |*s| {
                        if (s.state != .off) s.state = .release;
                    }
                }
                c.key = key;
            },
            0xc0...0xc8 => {
                const c = &o.ch[reg - 0xc0];
                c.fb = @truncate(val >> 1);
                c.con = val & 1 != 0;
            },
            else => {},
        }
    }

    fn ksrValue(o: *const Opl, c: *const Channel, s: *const Slot) u32 {
        const bit: u32 = if (o.nts) (c.fnum >> 8) & 1 else (c.fnum >> 9) & 1;
        const k = (@as(u32, c.block) << 1) | bit;
        return if (s.ksr) k else k >> 2;
    }

    fn rateIndex(o: *const Opl, c: *const Channel, s: *const Slot, r: u4) usize {
        if (r == 0) return 0;
        const v = @min(63, @as(u32, r) * 4 + o.ksrValue(c, s));
        return 16 + @as(usize, v);
    }

    fn keyOn(o: *Opl, c: *const Channel, s: *Slot) void {
        s.phase = 0;
        if (o.rateIndex(c, s, s.ar) >= 16 + 60) {
            s.vol = 0;
            s.state = .decay;
        } else {
            s.state = .attack;
        }
    }

    fn envStep(o: *Opl, c: *const Channel, s: *Slot) void {
        const r: u4 = switch (s.state) {
            .off => return,
            .attack => s.ar,
            .decay => s.dr,
            .sustain => if (s.egt) return else s.rr,
            .release => s.rr,
        };
        const idx = o.rateIndex(c, s, r);
        const sh = rateShift(idx);
        const mask = (@as(u32, 1) << sh) - 1;
        if (o.eg_cnt & mask != 0) return;
        const inc: i32 = eg_inc[rateSelect(idx)][(o.eg_cnt >> sh) & 7];
        switch (s.state) {
            .attack => {
                if (idx >= 16 + 60) {
                    s.vol = 0;
                } else {
                    s.vol += (~s.vol * inc) >> 3;
                }
                if (s.vol <= 0) {
                    s.vol = 0;
                    s.state = .decay;
                }
            },
            .decay => {
                s.vol += inc;
                const sl: i32 = if (s.sl == 15) 31 * 16 else @as(i32, s.sl) * 16;
                if (s.vol >= sl) s.state = .sustain;
            },
            .sustain => {
                s.vol = @min(511, s.vol + inc);
            },
            .release => {
                s.vol += inc;
                if (s.vol >= 511) {
                    s.vol = 511;
                    s.state = .off;
                }
            },
            .off => {},
        }
    }

    fn slotSample(o: *Opl, c: *const Channel, s: *Slot, mod: i32) i32 {
        // phase generator (with vibrato)
        var f: i32 = c.fnum;
        if (s.vib) {
            var range: i32 = (f >> 7) & 7;
            const vp = o.vib_pos;
            if (vp & 3 == 0) {
                range = 0;
            } else if (vp & 1 != 0) range >>= 1;
            if (!o.dvb) range >>= 1;
            if (vp & 4 != 0) range = -range;
            f += range;
        }
        const base: u32 = (@as(u32, @intCast(f & 0x3ff)) << c.block) >> 1;
        const pin = s.phase >> 9;
        s.phase +%= (base * mult_tab[s.mult]) >> 1;
        // attenuation
        var ksl: i32 = (ksl_rom[c.fnum >> 6] << 2) - (@as(i32, 8 - @as(i32, c.block)) << 5);
        if (ksl < 0) ksl = 0;
        var att: i32 = s.vol + (@as(i32, s.tl) << 2) + (ksl >> ksl_shift[s.ksl]);
        if (s.am) att += @intCast(o.tremolo());
        if (att > 511) att = 511;
        const p: u32 = @bitCast(@as(i32, @bitCast(pin)) +% mod);
        return calcWave(s.wf, p, @intCast(att));
    }

    fn tremolo(o: *const Opl) u32 {
        const v = if (o.trem_pos < 105) o.trem_pos else 210 - o.trem_pos;
        return v >> (if (o.dam) @as(u5, 2) else 4);
    }

    /// Produces one mono sample.
    pub fn sample(o: *Opl) i32 {
        o.eg_cnt +%= 1;
        o.timer +%= 1;
        if (o.timer & 0x3f == 0) o.trem_pos = (o.trem_pos + 1) % 210;
        if (o.timer & 0x3ff == 0) o.vib_pos +%= 1;
        var mix: i32 = 0;
        for (&o.ch) |*c| {
            const m = &c.slots[0];
            const k = &c.slots[1];
            o.envStep(c, m);
            o.envStep(c, k);
            if (m.state == .off and k.state == .off) {
                m.out = 0;
                m.out_prev = 0;
                k.out = 0;
                continue;
            }
            const fbmod: i32 = if (c.fb != 0) (m.out + m.out_prev) >> @intCast(9 - @as(u32, c.fb)) else 0;
            m.out_prev = m.out;
            m.out = o.slotSample(c, m, fbmod);
            if (c.con) {
                k.out = o.slotSample(c, k, 0);
                mix += m.out + k.out;
            } else {
                k.out = o.slotSample(c, k, m.out);
                mix += k.out;
            }
        }
        return mix;
    }
};
