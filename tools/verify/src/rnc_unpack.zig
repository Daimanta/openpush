//! Unpacks an RNC-packed game file, or finds its key.
//!   verify-rnc-unpack <file> <key> <out>   unpack (key ignored for ANT.EXE,
//!                                          whose key is in the stream)
//!   verify-rnc-unpack <file>               try all keys, print those whose
//!                                          CRC matches
const std = @import("std");
const rnc = @import("rnc.zig");

pub fn main(init: std.process.Init) !void {
    const io = init.io;
    const gpa = init.arena.allocator();
    const args = try init.minimal.args.toSlice(gpa);
    if (args.len < 2) {
        std.debug.print("usage: verify-rnc-unpack <file> [<key> <out>]\n", .{});
        std.process.exit(1);
    }
    const d = try std.Io.Dir.cwd().readFileAlloc(io, args[1], gpa, .limited(1 << 20));
    // an EXE: the packed data follows the 0x20-byte MZ header
    const exe = d[0] == 'M';
    const dd = if (exe) d[0x20..] else d;
    const want = std.mem.readInt(u16, dd[12..14], .big);
    const out = try gpa.alloc(u8, 1 << 20);
    var buf: [256]u8 = undefined;
    var fw = std.Io.File.stdout().writer(io, &buf);
    const w = &fw.interface;
    if (args.len > 3) {
        const key = try std.fmt.parseInt(u16, args[2], 0);
        const n = rnc.unpack(dd, out, if (exe) .in_stream else .{ .fixed = key }) catch 0;
        try w.print("crc {x} want {x}\n", .{ if (n > 0) rnc.crc(out[0..n]) else 0, want });
        try std.Io.Dir.cwd().writeFile(io, .{ .sub_path = args[3], .data = out[0..n] });
    } else {
        var k: u32 = 0;
        while (k < 65536) : (k += 1) {
            const n = rnc.unpack(dd, out, .{ .fixed = @intCast(k) }) catch continue;
            if (n > 0 and rnc.crc(out[0..n]) == want) try w.print("key {x:0>4}\n", .{k});
        }
    }
    try w.flush();
}
