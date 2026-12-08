//! Rob Northen Compression (RNC ProPack) method 1 decompressor.
//!
//! Pushover's data files are RNC1-packed with literal bytes XOR-encrypted
//! using a 16-bit key that rotates right after every literal run. Data files
//! use the fixed key 0x1984; the packed executables store their key in the
//! bitstream right after the two header flag bits.
const std = @import("std");

pub const data_key: u16 = 0x1984;

pub const Error = error{ NotRnc, Corrupt, OutOfMemory };

pub const KeyMode = union(enum) {
    fixed: u16,
    /// Key is stored as 16 bits in the stream (packed EXE images).
    in_stream,
};

pub fn isPacked(data: []const u8) bool {
    return data.len >= 18 and std.mem.eql(u8, data[0..3], "RNC") and data[3] == 1;
}

pub fn unpackedSize(data: []const u8) u32 {
    return std.mem.readInt(u32, data[4..8], .big);
}

const BitReader = struct {
    src: []const u8,
    pos: usize,
    buf: u32 = 0,
    count: u5 = 0,

    fn word(self: *const BitReader, i: usize) u32 {
        const a: u32 = if (i < self.src.len) self.src[i] else 0;
        const b: u32 = if (i + 1 < self.src.len) self.src[i + 1] else 0;
        return a | (b << 8);
    }
    fn init(src: []const u8, pos: usize) BitReader {
        var r = BitReader{ .src = src, .pos = pos };
        r.buf = r.word(pos);
        r.count = 16;
        return r;
    }
    fn advance(self: *BitReader, n: u5) void {
        self.buf >>= n;
        self.count -= n;
        if (self.count < 16) {
            self.pos += 2;
            self.buf |= self.word(self.pos) << self.count;
            self.count += 16;
        }
    }
    fn read(self: *BitReader, n: u5) u32 {
        const mask: u32 = (@as(u32, 1) << n) - 1;
        const v = self.buf & mask;
        self.advance(n);
        return v;
    }
    /// Re-synchronise after literal bytes were consumed directly from the stream.
    fn fix(self: *BitReader) void {
        self.count -= 16;
        self.buf &= (@as(u32, 1) << self.count) - 1;
        self.buf |= self.word(self.pos) << self.count;
        self.count += 16;
    }
};

const Huff = struct {
    n: usize = 0,
    code: [32]u32 = undefined,
    len: [32]u5 = undefined,
    val: [32]u8 = undefined,

    fn read(r: *BitReader) Huff {
        var h = Huff{};
        const num = r.read(5);
        if (num == 0) return h;
        var lens: [32]u5 = undefined;
        for (0..num) |i| lens[i] = @intCast(r.read(4));
        var code: u32 = 0;
        var bits: u5 = 1;
        while (true) : (bits += 1) {
            for (0..num) |j| {
                if (lens[j] == bits) {
                    h.code[h.n] = mirror(code, bits);
                    h.len[h.n] = bits;
                    h.val[h.n] = @intCast(j);
                    h.n += 1;
                    code += 1;
                }
            }
            code <<= 1;
            if (bits == 16) break;
        }
        return h;
    }
    fn mirror(x0: u32, n: u5) u32 {
        var x = x0;
        var r: u32 = 0;
        var i: u5 = 0;
        while (i < n) : (i += 1) {
            r = (r << 1) | (x & 1);
            x >>= 1;
        }
        return r;
    }
    fn decode(h: *const Huff, r: *BitReader) Error!u32 {
        for (0..h.n) |i| {
            const mask = (@as(u32, 1) << h.len[i]) - 1;
            if (r.buf & mask == h.code[i]) {
                r.advance(h.len[i]);
                const v = h.val[i];
                if (v < 2) return v;
                const top = @as(u32, 1) << @intCast(v - 1);
                return top | r.read(@intCast(v - 1));
            }
        }
        return error.Corrupt;
    }
};

/// Unpack an RNC1 block into a newly allocated buffer.
pub fn unpack(gpa: std.mem.Allocator, src: []const u8, key_mode: KeyMode) Error![]u8 {
    if (!isPacked(src)) return error.NotRnc;
    const size = unpackedSize(src);
    const out = try gpa.alloc(u8, size);
    errdefer gpa.free(out);
    var r = BitReader.init(src, 18);
    r.advance(2); // lock + key flags
    var key: u16 = switch (key_mode) {
        .fixed => |k| k,
        .in_stream => @intCast(r.read(16)),
    };
    var o: usize = 0;
    while (o < size) {
        const raw = Huff.read(&r);
        const pos = Huff.read(&r);
        const len = Huff.read(&r);
        var chunks = r.read(16);
        while (true) {
            const lit = try raw.decode(&r);
            if (lit != 0) {
                if (o + lit > size or r.pos + lit > src.len) return error.Corrupt;
                for (0..lit) |_| {
                    out[o] = src[r.pos] ^ @as(u8, @truncate(key));
                    o += 1;
                    r.pos += 1;
                }
                key = std.math.rotr(u16, key, 1);
                r.fix();
            }
            chunks -%= 1;
            if (chunks == 0 or chunks > 0xffff) break;
            const dist = (try pos.decode(&r)) + 1;
            const count = (try len.decode(&r)) + 2;
            if (dist > o or o + count > size) return error.Corrupt;
            for (0..count) |_| {
                out[o] = out[o - dist];
                o += 1;
            }
        }
    }
    return out;
}

/// CRC-16 used in the RNC header (for verification).
pub fn crc16(data: []const u8) u16 {
    var c: u16 = 0;
    for (data) |b| {
        c ^= b;
        for (0..8) |_| c = if (c & 1 != 0) (c >> 1) ^ 0xA001 else c >> 1;
    }
    return c;
}
