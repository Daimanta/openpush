//! Loads a level theme (THEMES\<name>.BCX/.PLX/.PAL), as 0x81D8 does.
const std = @import("std");
const m = @import("mem.zig");
const v = @import("vars.zig");
const assets = @import("assets.zig");
const render = @import("render.zig");

var cur_name: [16]u8 = undefined;
var cur_len: usize = 0;

pub fn load(name: []const u8) !void {
    var buf: [64]u8 = undefined;
    // The palette is always reloaded: other screens (the title, the
    // intermissions) overwrite it, also between two levels of one theme.
    try loadPalette(try std.fmt.bufPrint(&buf, "THEMES\\{s}.PAL", .{name}));
    if (cur_len == name.len and std.mem.eql(u8, cur_name[0..cur_len], name)) return;
    const old_bcx = render.bcx;
    const old_plx = render.plx;
    render.bcx = try assets.load(try std.fmt.bufPrint(&buf, "THEMES\\{s}.BCX", .{name}));
    render.plx = try assets.load(try std.fmt.bufPrint(&buf, "THEMES\\{s}.PLX", .{name}));
    if (old_bcx.len != 0) assets.gpa.free(old_bcx);
    if (old_plx.len != 0) assets.gpa.free(old_plx);
    @memcpy(cur_name[0..name.len], name);
    cur_len = name.len;
}

/// Theme palettes are 32 big-endian 0x0RGB words.
pub fn loadPalette(path: []const u8) !void {
    const pal = try assets.load(path);
    defer assets.gpa.free(pal);
    for (0..32) |i| {
        const wv: u16 = if (i * 2 + 1 < pal.len) std.mem.readInt(u16, pal[i * 2 ..][0..2], .big) else 0;
        m.setw(render.pal_addr + @as(u16, @intCast(i * 2)), wv);
    }
}

/// 0x1072: in the second set of levels the stoppers are disguised.
pub fn applyLevelPaletteTweaks() void {
    if (m.w(v.level_flags) & 0x100 != 0) {
        m.setw(render.pal_addr + 28, m.w(render.pal_addr + 24));
        m.setw(render.pal_addr + 30, m.w(render.pal_addr + 26));
    }
}
