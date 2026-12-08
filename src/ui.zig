//! Message boxes and menus drawn with the game's own 7-pixel font.
const std = @import("std");
const render = @import("render.zig");

const font = render.font_text;

pub fn fillRect(x0: i16, y0: i16, w: i16, h: i16, c: u8) void {
    var y = @max(y0, 0);
    while (y < @min(y0 + h, render.H)) : (y += 1) {
        var x = @max(x0, 0);
        while (x < @min(x0 + w, render.W)) : (x += 1) render.fb[@as(usize, @intCast(y)) * render.W + @as(usize, @intCast(x))] = c;
    }
}

pub fn centred(text: []const u8, y: i16, fg: u8) void {
    const wd = render.textWidth(font, text);
    _ = render.drawText(font, text, @divTrunc(render.W - wd, 2), y, fg, 0xff);
}

pub const Colours = struct {
    box: u8 = 0,
    border: u8 = 7,
    text: u8 = 13,
    hi: u8 = 15,
};

/// A centred box with lines of text; `sel` highlights a menu line.
pub fn box(lines: []const []const u8, sel: ?usize, col: Colours) void {
    var wmax: i16 = 0;
    for (lines) |l| wmax = @max(wmax, render.textWidth(font, l));
    const w = wmax + 24;
    const h: i16 = @as(i16, @intCast(lines.len)) * 10 + 14;
    const x = @divTrunc(render.W - w, 2);
    const y = @divTrunc(render.H - h, 2);
    fillRect(x, y, w, h, col.border);
    fillRect(x + 2, y + 2, w - 4, h - 4, col.box);
    for (lines, 0..) |l, i| {
        const ly = y + 8 + @as(i16, @intCast(i)) * 10;
        const is_sel = sel != null and sel.? == i;
        if (is_sel) fillRect(x + 6, ly - 2, w - 12, 10, col.border);
        centred(l, ly, if (is_sel) col.hi else col.text);
    }
}
