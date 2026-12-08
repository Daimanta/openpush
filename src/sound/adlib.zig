//! The game's AdLib music and sound-effect driver ("AdLib Music by
//! K.TINMAN (c) 1992"), translated from the x86 code at the start of
//! MUSIC\OVER_AD.BIN (game) and MUSIC\CDEMO_AD.BIX (intro).
//!
//! The driver works on its own file image: a header with control bytes,
//! nine 20-byte channel blocks and the tables/song data. The port keeps
//! that image and those offsets. Both files contain the same code
//! assembled at different addresses, so the data addresses are read from
//! the instructions that use them.
//!
//! Control bytes written by the game:
//!   +8  song request (1..12, >= 13 stops)   +9  current song (0 = none)
//!   +A  sound effect request (1..19)          +C  tick countdown
//! The driver is called 50.16 times a second (PIT divisor 0x5CEC).
const std = @import("std");

pub const tick_hz: f64 = 1193182.0 / 23788.0;

pub const Writer = struct {
    ctx: *anyopaque,
    func: *const fn (*anyopaque, u8, u8) void,
};

// channel block fields
const NOTE = 0x0;
const DUR = 0x1;
const INSTR = 0x2; // word: pointer to instrument data
const INSTNUM = 0x4;
const OPMOD = 0x5;
const OPCAR = 0x6;
const CHNUM = 0x7;
const KEYREG = 0x8; // word: last B0 register (low) and value (high)
const PLIST = 0xa; // word: pattern list
const PTR = 0xc; // word: event pointer
const LEVEL1 = 0xe;
const LEVEL2 = 0xf;
const ACTIVE = 0x10; // 0 off, 1 music, 2 effect
const DEFDUR = 0x11;
const TRANSP = 0x12;
const SLIDE = 0x13;
const CHAN_SIZE = 0x14;

pub const Driver = struct {
    m: *[0x10000]u8,
    chan: u16,
    vol: u16,
    oct: u16,
    semi: u16,
    freq: u16,
    instr: u16,
    speed: u16,
    songs: u16,
    sfx: u16,
    /// Effects numbered at or above this are ignored (and stay pending):
    /// 20 in the game driver, 10 in the intro driver.
    sfx_limit: u8,
    out: Writer,

    pub const Error = error{ NotAdlibDriver, OutOfMemory };

    /// `image` is the unpacked driver file.
    pub fn init(gpa: std.mem.Allocator, image: []const u8, out: Writer) Error!Driver {
        if (image.len < 0x100 or std.mem.indexOf(u8, image[0..0x40], "AdLib Music") == null)
            return error.NotAdlibDriver;
        const m = try gpa.create([0x10000]u8);
        @memset(m, 0);
        @memcpy(m[0..@min(image.len, 0x10000)], image[0..@min(image.len, 0x10000)]);
        const code = image[0..@min(image.len, 0x600)];
        var d = Driver{
            .m = m,
            .chan = 0,
            .vol = 0,
            .oct = 0,
            .semi = 0,
            .freq = 0,
            .instr = 0,
            .speed = 0,
            .songs = 0,
            .sfx = 0,
            .sfx_limit = 0,
            .out = out,
        };
        d.chan = find(code, &.{0xbf}, 0, 0) orelse return error.NotAdlibDriver;
        const lim = @min(d.chan, code.len);
        d.vol = find(code[0..lim], &.{ 0x8a, 0xa7 }, 0, 0) orelse return error.NotAdlibDriver;
        d.oct = find(code[0..lim], &.{ 0x8a, 0x9c }, 0x100, 0) orelse return error.NotAdlibDriver;
        d.semi = find(code[0..lim], &.{ 0x8a, 0x84 }, 0x100, 0) orelse return error.NotAdlibDriver;
        d.speed = find(code[0..lim], &.{0xa0}, 0x100, 0) orelse return error.NotAdlibDriver;
        d.sfx = find(code[0..lim], &.{ 0x81, 0xc3 }, 0x100, 0) orelse return error.NotAdlibDriver;
        d.instr = find(code[0..lim], &.{0xbe}, d.chan, 0) orelse return error.NotAdlibDriver;
        d.freq = find(code[0..lim], &.{0xbe}, d.chan, 1) orelse return error.NotAdlibDriver;
        d.songs = d.speed + 1;
        // cmp bl, imm8 in the effect routine
        d.sfx_limit = for (0x39..lim - 2) |i| {
            if (code[i] == 0x80 and code[i + 1] == 0xfb) break code[i + 2];
        } else return error.NotAdlibDriver;
        if (d.freq >= image.len or d.instr >= image.len or d.sfx >= image.len) return error.NotAdlibDriver;
        return d;
    }

    /// Finds the n-th 16-bit operand >= `min` following opcode bytes `op`.
    fn find(code: []const u8, op: []const u8, min: u16, nth: usize) ?u16 {
        var n: usize = 0;
        var i: usize = 0x39;
        while (i + op.len + 2 <= code.len) : (i += 1) {
            if (!std.mem.eql(u8, code[i .. i + op.len], op)) continue;
            const v = std.mem.readInt(u16, code[i + op.len ..][0..2], .little);
            if (v < min or v >= code.len * 64) continue;
            if (n == nth) return v;
            n += 1;
        }
        return null;
    }

    inline fn b(d: *const Driver, a: u16) u8 {
        return d.m[a];
    }
    inline fn setb(d: *Driver, a: u16, v: u8) void {
        d.m[a] = v;
    }
    inline fn w(d: *const Driver, a: u16) u16 {
        return @as(u16, d.m[a]) | (@as(u16, d.m[a +% 1]) << 8);
    }
    inline fn setw(d: *Driver, a: u16, v: u16) void {
        d.m[a] = @truncate(v);
        d.m[a +% 1] = @truncate(v >> 8);
    }

    /// 0x495: OPL register write; `ax` = register (low) | value (high).
    fn opl(d: *Driver, ax: u16) void {
        d.out.func(d.out.ctx, @truncate(ax), @truncate(ax >> 8));
    }
    fn oplRV(d: *Driver, reg: u8, val: u8) void {
        d.out.func(d.out.ctx, reg, val);
    }

    fn ch(d: *const Driver, i: usize) u16 {
        return d.chan + @as(u16, @intCast(i)) * CHAN_SIZE;
    }

    // ------------------------------------------------------------ control
    pub fn requestSong(d: *Driver, n: u8) void {
        d.setb(9, 0);
        d.setb(8, n);
    }
    pub fn stop(d: *Driver) void {
        d.setb(8, 0xff);
        d.setb(9, 0);
    }
    /// Returns false if an effect is still pending (the game then drops it).
    pub fn requestEffect(d: *Driver, n: u8) bool {
        if (d.b(0xa) != 0) return false;
        d.setb(0xa, n);
        return true;
    }
    pub fn songPlaying(d: *const Driver) u8 {
        return d.b(9);
    }

    // --------------------------------------------------------------- tick
    /// Entry 0: one timer tick.
    pub fn tick(d: *Driver) void {
        d.songControl();
        d.effectControl();
        d.setb(0xc, d.b(0xc) -% 1);
        for (0..9) |i| d.channelTick(d.ch(i));
        if (d.b(0xc) == 0) d.setb(0xc, d.b(d.speed));
    }

    /// 0x9B
    fn channelTick(d: *Driver, di: u16) void {
        if (d.b(di + ACTIVE) == 0) return;
        const bx = d.w(di + PTR);
        if (d.b(di + ACTIVE) != 2 and d.b(0xc) != 0) return;
        d.setb(di + DUR, d.b(di + DUR) -% 1);
        if (d.b(di + DUR) == 0) return d.events(di, bx);
        d.slide(di);
        d.earlyKeyOff(di, bx);
    }

    /// 0xC2: interpret the channel's event stream until a note or rest.
    fn events(d: *Driver, di: u16, bx0: u16) void {
        var bx = bx0;
        while (true) {
            const al = d.b(bx);
            bx +%= 1;
            if (al < 0x80) {
                d.setb(di + NOTE, al);
                d.opl(d.w(di + KEYREG));
                d.setFreq(di);
                return d.hold(di, bx);
            }
            if (al >= 0xe0) {
                d.setb(di + DEFDUR, al - 0xdf);
                continue;
            }
            if (al >= 0xc0) {
                d.instrument(di, al - 0xc0);
                continue;
            }
            if (al >= 0xb0) {
                const v = d.b(bx);
                bx +%= 1;
                d.setb(di + LEVEL1, v);
                const si = d.w(di + INSTR);
                const k = d.b(si + 0xc);
                d.oplRV(d.b(di + OPCAR) +% 0x40, d.b(d.vol + (v & 0x7f)) | ((k << 2) & 0xc0));
                d.oplRV(d.b(di + OPMOD) +% 0x40, d.b(d.vol + (d.b(di + LEVEL2) & 0x7f)) | (std.math.rotr(u8, k, 2) & 0xc0));
                continue;
            }
            switch (al & 0x7f) {
                0 => { // next pattern (a zero entry loops back)
                    var p = d.w(di + PLIST);
                    var cx = d.w(p);
                    p +%= 2;
                    if (cx == 0) {
                        p = d.w(p);
                        cx = d.w(p);
                        p +%= 2;
                    }
                    d.setw(di + PLIST, p);
                    d.setw(di + PTR, cx);
                    bx = cx;
                },
                1 => { // rest: key off
                    d.opl(d.w(di + KEYREG));
                    return d.hold(di, bx);
                },
                2 => return d.hold(di, bx), // tie
                3 => return d.stopAll(),
                4 => {
                    d.setb(di + TRANSP, d.b(bx));
                    bx +%= 1;
                },
                5 => { // end of channel
                    d.opl(d.w(di + KEYREG));
                    d.setb(di + ACTIVE, 0);
                    return;
                },
                6 => d.setb(di + SLIDE, 1),
                7 => d.setb(di + SLIDE, 0xff),
                else => return, // not used by the music data
            }
        }
    }

    /// 0xD7
    fn hold(d: *Driver, di: u16, bx: u16) void {
        d.setw(di + PTR, bx);
        d.setb(di + DUR, d.b(di + DEFDUR));
    }

    /// 0x240: pitch slide.
    fn slide(d: *Driver, di: u16) void {
        const s = d.b(di + SLIDE);
        if (s == 0) return;
        d.setb(di + NOTE, d.b(di + NOTE) +% s);
        d.setFreq(di);
    }

    /// 0x250: write frequency and key on.
    fn setFreq(d: *Driver, di: u16) void {
        const idx: u16 = d.b(di + NOTE) +% d.b(di + TRANSP);
        var bl: i8 = @bitCast(d.b(d.oct + idx));
        const al = d.b(d.semi + idx);
        const off: u16 = @as(u16, al *% 16) * 2;
        var fq: i16 = @bitCast(d.w(d.freq + off));
        bl -%= 1;
        if (fq < 0) bl +%= 1;
        if (bl < 0) {
            bl +%= 1;
            fq >>= 1;
        }
        const f: u16 = @bitCast(fq);
        const chn = d.b(di + CHNUM);
        d.oplRV(chn +% 0xa0, @truncate(f));
        const ah: u8 = (@as(u8, @truncate(f >> 8)) & 3) | (@as(u8, @bitCast(bl)) *% 4);
        const reg = chn +% 0xb0;
        d.setw(di + KEYREG, @as(u16, reg) | (@as(u16, ah) << 8));
        d.oplRV(reg, ah | 0x20);
    }

    /// 0x2CF: key off early when the instrument says so.
    fn earlyKeyOff(d: *Driver, di: u16, bx: u16) void {
        if (d.b(bx) == 0x82) return;
        const si = d.w(di + INSTR);
        if (d.b(si + 0xe) != d.b(di + DUR)) return;
        d.opl(d.w(di + KEYREG));
        d.setb(di + SLIDE, 0);
    }

    /// 0x167: load instrument `n` into the channel's two operators.
    fn instrument(d: *Driver, di: u16, n: u8) void {
        d.setb(di + INSTNUM, n);
        const si = d.instr +% @as(u16, n *% 8) * 2;
        d.setw(di + INSTR, si);
        const dl = d.b(di + OPMOD);
        const dh = d.b(di + OPCAR);
        d.oplRV(dl +% 0x60, d.b(si + 0));
        d.oplRV(dh +% 0x60, d.b(si + 1));
        d.oplRV(dl +% 0x80, d.b(si + 2));
        d.oplRV(dh +% 0x80, d.b(si + 3));
        d.oplRV(dl +% 0xe0, d.b(si + 6));
        d.oplRV(dh +% 0xe0, d.b(si + 7));
        d.oplRV(d.b(di + CHNUM) +% 0xc0, d.b(si + 9));
        d.oplRV(dl +% 0x20, d.b(si + 4));
        d.oplRV(dh +% 0x20, d.b(si + 5));
        const k = d.b(si + 0xc);
        const l1 = d.b(si + 0xa);
        d.setb(di + LEVEL1, l1);
        d.oplRV(dh +% 0x40, d.b(d.vol + (l1 & 0x7f)) | ((k << 2) & 0xc0));
        const l2 = d.b(si + 0xb);
        d.setb(di + LEVEL2, l2);
        d.oplRV(dl +% 0x40, d.b(d.vol + (l2 & 0x7f)) | (std.math.rotr(u8, k, 2) & 0xc0));
        d.setb(di + TRANSP, d.b(si + 8));
    }

    /// 0x2AF: silence the song's channels and clear the song bytes.
    fn stopAll(d: *Driver) void {
        var cx = d.w(d.songs);
        var di = d.chan;
        while (true) {
            d.opl(d.w(di + KEYREG));
            d.setb(di + ACTIVE, 0);
            di +%= CHAN_SIZE;
            cx -%= 1;
            if (cx == 0) break;
        }
        d.setw(8, 0);
    }

    /// 0x350: start a requested song.
    fn songControl(d: *Driver) void {
        if (d.b(9) == 0) d.setb(0x18, d.b(8));
        const al = d.b(0x18);
        if (al == 0) return;
        d.setb(8, 0);
        d.setb(0x18, 0);
        if (al >= 0xd) return d.stopAll();
        d.setb(9, al);
        var si = d.w(d.songs + @as(u16, al *% 2));
        for (0..9) |i| d.setb(d.ch(i) + ACTIVE, 0);
        d.setb(d.speed, d.b(si));
        const n = d.b(si + 1);
        d.setw(d.songs, n);
        si +%= 2;
        var di = d.chan;
        var k: u16 = n;
        while (true) {
            const p = d.w(si);
            si +%= 2;
            d.setw(di + PLIST, p +% 2);
            d.setw(di + PTR, d.w(p));
            d.setb(di + DUR, 1);
            d.setb(di + ACTIVE, 1);
            di +%= CHAN_SIZE;
            k -%= 1;
            if (k == 0) break;
        }
        for (0..9) |i| d.opl(d.w(d.ch(i) + KEYREG));
        d.oplRV(0x01, 0x20);
        d.oplRV(0xbd, 0xc0);
        d.oplRV(0x08, 0x00);
        d.oplRV(0x04, 0x21);
        d.setb(0xc, 1);
    }

    /// 0x404: start a requested sound effect on the highest free channel.
    fn effectControl(d: *Driver) void {
        const bl = d.b(0xa);
        if (bl == 0 or bl >= d.sfx_limit) return;
        var i: usize = 9;
        while (i > 0) {
            i -= 1;
            const di = d.ch(i);
            if (d.b(di + ACTIVE) != 0) continue;
            d.setb(0xa, 0);
            d.setb(di + ACTIVE, 2);
            const bx = d.w(d.sfx + @as(u16, bl *% 2));
            d.setb(di + SLIDE, 0);
            return d.events(di, bx);
        }
    }
};
