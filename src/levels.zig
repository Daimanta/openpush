//! Level order and access codes. In the original these come from routines
//! in the encrypted overlay THEMES\THEME.DAT; the tables below were obtained
//! by running those routines for every level.
const intermission = @import("intermission.zig");

/// Screen file number (SCREENS\P#####.SCR) for level index 0..100.
/// Index 0 is the screen shown when the copy protection check fails;
/// the game proper is levels 1..100.
pub const screen = [101]u16{
    0,     4096,  12288, 8192,  24576, 28672, 20480, 16384, 16385, 20481,
    28673, 24577, 8193,  12289, 4097,  1,     2,     4098,  12290, 8194,
    24578, 28674, 20482, 16386, 16387, 20483, 28675, 24579, 8195,  12291,
    4099,  3,     4,     4100,  12292, 8196,  24580, 28676, 20484, 16388,
    16389, 20485, 28677, 24581, 8197,  12293, 4101,  5,     6,     4102,
    12294, 8198,  24582, 28678, 20486, 16390, 16391, 20487, 28679, 24583,
    8199,  12295, 4103,  7,     8,     4104,  12296, 8200,  24584, 28680,
    20488, 16392, 16393, 20489, 28681, 24585, 8201,  12297, 4105,  9,
    10,    4106,  12298, 8202,  24586, 28682, 20490, 16394, 16395, 20491,
    28683, 24587, 8203,  12299, 4107,  11,    12,    4108,  12300, 8204,
    24588,
};

/// The level codes (routines 0xD1A / 0xD36, kept in the encrypted
/// overlay THEMES\THEME.DAT). A code carries the level (bits 0-6) and the
/// first eight packets of snacks (bits 7-14) of a 15-bit value, put twice
/// through a linear map over GF(2); bit 15 is the ninth packet, which is
/// also the "hard" flag. The two maps are given by the images of the 15
/// single bits, obtained by running the overlay's routines; running them
/// for all 32768 values confirms that both are linear and inverse to each
/// other.
const enc_basis = [15]u16{ 0x1000, 0x3000, 0x6000, 0x4001, 0x2, 0x4, 0x8, 0x10, 0x20, 0x40, 0x80, 0x100, 0x200, 0x400, 0x800 };
const dec_basis = [15]u16{ 0xf, 0x10, 0x20, 0x40, 0x80, 0x100, 0x200, 0x400, 0x800, 0x1000, 0x2000, 0x4000, 0x1, 0x3, 0x7 };

fn apply(basis: [15]u16, x: u16) u16 {
    var r: u16 = 0;
    for (basis, 0..) |bv, i| {
        if (x >> @intCast(i) & 1 != 0) r ^= bv;
    }
    return r;
}

/// 0xD1A applied twice (0x19A7).
pub fn codeOf(level: usize, packets: u16) u32 {
    const val: u16 = (@as(u16, @intCast(level)) & 0x7f) | ((packets & 0xff) << 7);
    const c = apply(enc_basis, apply(enc_basis, val));
    return @as(u32, c) | (if (packets & 0x100 != 0) @as(u32, 0x8000) else 0);
}

pub const Decoded = struct { level: usize, packets: u16 };

/// A typed code (0x1870): 0xD36 twice. Null when it is not valid: no such
/// level, or a packet that is only won after that level (0x1901).
pub fn fromCode(c: u32) ?Decoded {
    if (c > 0xffff) return null;
    const val = apply(dec_basis, apply(dec_basis, @intCast(c & 0x7fff)));
    const level: usize = val & 0x7f;
    // index 0 is the anti-piracy screen, not a real level
    if (level < 1 or level > 100) return null;
    var pk: u16 = (val >> 7) & 0xff;
    // the highest packet must come from an earlier level
    var i: usize = 8;
    while (i > 0) : (i -= 1) {
        if (pk & (@as(u16, 1) << @intCast(i - 1)) != 0) {
            const from = intermission.levels[i - 1];
            if (from == 0 or from >= level) return null;
            break;
        }
    }
    if (c & 0x8000 != 0) pk |= 0x100;
    return .{ .level = level, .packets = pk };
}

/// The packets of `pk` that can be held at the start of `level`.
pub fn packetsBefore(level: usize, pk: u16) u16 {
    var r: u16 = 0;
    for (0..8) |i| {
        const from = intermission.levels[i];
        if (pk & (@as(u16, 1) << @intCast(i)) != 0 and from != 0 and from < level) r |= @as(u16, 1) << @intCast(i);
    }
    if (pk & 0x100 != 0 and level == 100) r |= 0x100;
    return r;
}
