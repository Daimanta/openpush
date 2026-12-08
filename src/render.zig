//! Software renderer: draws into a 320x200 8-bit framebuffer exactly like
//! the original VGA code did. Palette index = shade * 32 + colour.
const std = @import("std");
const m = @import("mem.zig");
const v = @import("vars.zig");
const sprites = @import("sprites.zig");

pub const W = 320;
pub const H = 200;

pub var fb: [W * H]u8 = @splat(0);
pub var palette: [256][3]u8 = @splat(.{ 0, 0, 0 });

/// Theme graphics: background tiles (BCX) and platform tiles (PLX),
/// 160 bytes per 16x16 tile (5 bit-planes of 16 words).
pub var bcx: []const u8 = &.{};
pub var plx: []const u8 = &.{};

pub const pal_addr: u16 = 0x686c; // 32 words, 0x0RGB

/// 0x8A2C: builds the 8 shades of the 32-colour palette. `step` darkens
/// shade n by n*step (used for the diagonal fade between screens).
pub fn buildPalette(step: i16) void {
    for (0..32) |i| {
        const word = m.uw(pal_addr + @as(u16, @intCast(i)) * 2);
        const r: i16 = @intCast(((word >> 8) & 0xf) << 2);
        const g: i16 = @intCast(((word >> 4) & 0xf) << 2);
        const bl: i16 = @intCast((word & 0xf) << 2);
        for (0..8) |e| {
            const d: i16 = @as(i16, @intCast(e)) * step;
            const comps = [3]i16{ r - d, g - d, bl - d };
            for (0..3) |k| {
                const c6: u16 = @intCast(@max(comps[k], 0));
                palette[e * 32 + i][k] = @intCast(@min(255, (c6 * 255 + 31) / 63));
            }
        }
    }
}

/// 0x8BC6: shade for a grid cell, distance from the top-left corner.
pub fn cellShade(x: i16, y: i16) u8 {
    const a = @divTrunc(x * 2, 3);
    const s = if (a > y) (y >> 2) + a else (a >> 2) + y;
    return @intCast(@as(u16, @bitCast(s >> 1)) & 7);
}

/// 0xA761: draw a 16x16 tile at grid cell (cx, cy).
pub fn drawTile(data: []const u8, index: usize, cx: i16, cy: i16, shade: u8, solid: bool) void {
    const base = index * 160;
    if (base + 160 > data.len) return;
    const t = data[base..][0..160];
    const rows: usize = if (cy == 12) 8 else 16;
    const ox: usize = @intCast(cx * 16);
    const oy: usize = @intCast(cy * 16);
    for (0..rows) |row| {
        for (0..16) |col| {
            const byte = row * 2 + col / 8;
            const bit: u3 = @intCast(7 - col % 8);
            var c: u8 = 0;
            for (0..5) |p| c |= ((t[p * 32 + byte] >> bit) & 1) << @intCast(p);
            if (solid or c != 0) fb[(oy + row) * W + ox + col] = (shade << 5) | c;
        }
    }
}

/// 0xA849: draw the sprite of descriptor `desc` centred at x, bottom at y.
pub fn drawSprite(desc: u16, x: i16, y: i16) void {
    const sp = sprites.spriteAt(desc) orelse return;
    const h: i16 = sp.h;
    const top = y - h;
    const left = x - 40;
    var row: i16 = 0;
    while (row < h) : (row += 1) {
        const sy = top + row;
        if (sy < 0 or sy >= H) continue;
        const src = sp.pix[@as(usize, @intCast(row)) * 80 ..][0..80];
        for (src, 0..) |c, i| {
            if (c == 0) continue;
            const sx = left + @as(i16, @intCast(i));
            if (sx < 0 or sx >= W) continue;
            fb[@as(usize, @intCast(sy)) * W + @as(usize, @intCast(sx))] = c;
        }
    }
}

/// 0xBE22 / 0xC134: draw one character of a proportional bitmap font.
/// Font layout: [height] then per character [width][height row bytes].
/// Returns the character width. `bg` 0xff = transparent.
pub fn drawChar(font: u16, ch: u8, x: i16, y: i16, fg: u8, bg: u8) i16 {
    const fh: u16 = m.ub(font);
    const g = font + 1 + @as(u16, ch) * (fh + 1);
    const width: i16 = m.ub(g);
    var r: u16 = 0;
    while (r < fh) : (r += 1) {
        const bits = m.ub(g + 1 + r);
        const sy = y + @as(i16, @intCast(r));
        if (sy < 0 or sy >= H) continue;
        for (0..8) |i| {
            const sx = x + @as(i16, @intCast(i));
            if (sx < 0 or sx >= W) continue;
            const on = (bits << @intCast(i)) & 0x80 != 0;
            const p = &fb[@as(usize, @intCast(sy)) * W + @as(usize, @intCast(sx))];
            if (on) p.* = fg else if (bg != 0xff) p.* = bg;
        }
    }
    return width;
}

/// 0xB9D6: draw a string with the 7-pixel font (characters from 0x20).
pub fn drawText(font: u16, text: []const u8, x0: i16, y: i16, fg: u8, bg: u8) i16 {
    var x = x0;
    for (text) |c| {
        if (c == 0) break;
        if (c < 0x20) continue;
        x += drawChar(font, c - 0x20, x, y, fg, bg);
    }
    return x;
}

/// 0xB988: width of a string.
pub fn textWidth(font: u16, text: []const u8) i16 {
    const fh: u16 = m.ub(font);
    var wsum: i16 = 0;
    for (text) |c| {
        if (c == 0) break;
        if (c < 0x20) continue;
        wsum += m.ub(font + 1 + @as(u16, c - 0x20) * (fh + 1));
    }
    return wsum;
}

pub const font_text: u16 = 0x1ca2;
pub const font_clock: u16 = 0x1fde;

/// 0x1A78: a character with a black outline.
pub fn outlinedChar(font: u16, ch: u8, x: i16, y: i16, colour: u8) void {
    _ = drawChar(font, ch, x - 1, y - 1, 0, 0xff);
    _ = drawChar(font, ch, x - 1, y + 1, 0, 0xff);
    _ = drawChar(font, ch, x + 1, y - 1, 0, 0xff);
    _ = drawChar(font, ch, x + 1, y + 1, 0, 0xff);
    _ = drawChar(font, ch, x, y, colour, 0xff);
}

fn outlinedDigit(d: u8, x: i16, y: i16, colour: u8) void {
    outlinedChar(font_clock, d, x, y, colour);
}

/// 0x1B32: the countdown clock in the bottom-left corner. Turns into an
/// overtime counter in a different colour once the limit is exceeded.
pub fn drawClock(blink: *bool, last_sec: *i8) void {
    var mins: i8 = m.b(v.time_min) -% m.b(v.clk_min);
    var secs: i8 = undefined;
    var colour: u8 = undefined;
    if (mins < 0) {
        mins = -mins - 1;
        secs = m.b(v.clk_sec);
        colour = if (m.w(v.level_flags) & 0x100 != 0) 0xa else 0xf;
    } else {
        secs = 0x3b -% m.b(v.clk_sec);
        colour = 0xd;
    }
    const mm: u8 = @intCast(@as(i16, mins));
    const ss: u8 = @intCast(@as(i16, secs));
    if (ss % 10 != @as(u8, @bitCast(last_sec.*))) blink.* = !blink.*;
    last_sec.* = @bitCast(ss % 10);
    outlinedDigit(mm % 10, 0x19, 0xba, colour);
    outlinedDigit(mm / 10, 0x11, 0xba, colour);
    outlinedDigit(ss / 10, 0x29, 0xba, colour);
    outlinedDigit(ss % 10, 0x31, 0xba, colour);
    if (blink.*) outlinedDigit(10, 0x21, 0xba, colour);
}

fn dominoDesc(t: i8, s: i8) u16 {
    const tab = m.uw(0x8ea + @as(u16, @intCast(t)) * 2);
    return tab +% @as(u16, @bitCast(@as(i16, s) * 8 - 8));
}

/// Ascender sliding along the ceiling uses extra frames (tables at 0x206).
fn ascenderExtra(c: u16, s: i8, px: i16, py: i16, dx: i16) void {
    const i: u16 = @intCast(s - 1);
    const fr = m.w(0x246 + i * 2);
    const desc = m.uw(0x90c) +% @as(u16, @bitCast(fr * 8));
    drawSprite(desc, m.w(0x206 + i * 2) + px + dx, @as(i16, m.b(c + 6)) + m.w(0x226 + i * 2) + py);
}

/// Background (tiles + platforms) for one cell, as built in 0x0918.
pub fn drawCellBackground(x: i16, y: i16) void {
    const c = m.cell(x, y);
    const t = m.w(c);
    if (t < 0) return;
    const sh = cellShade(x, y);
    drawTile(bcx, @intCast(t), x, y, sh, true);
    const f = m.fg(c);
    if (f > 0) drawTile(plx, @intCast(f), x, y, sh, false);
}

fn drawLadderTiles(x: i16, y: i16) void {
    if (x < 0 or x > 0x13 or y < 0 or y > 0xc) return;
    const f = m.fg(m.cell(x, y));
    if (f == 6) drawTile(plx, 17, x, y, cellShade(x, y), false);
    if (f == 5 or f == 4) drawTile(plx, 5, x, y, cellShade(x, y), false);
}

/// Dominoes, ladders over them (0x2170).
pub fn drawDominoes() void {
    var y: i16 = 0;
    while (y < 13) : (y += 1) {
        var x: i16 = 0;
        while (x < 20) : (x += 1) {
            const c = m.cell(x, y);
            const px = x * 16 + 8;
            const py = y * 16 + 4;
            const t = m.dom(c);
            const s = m.st(c);
            // a domino that fell onto a splitter is shown once, then cleared
            if (t == 3 and s == 6 and m.b(c + 7) != 0) {
                const k: u16 = @intCast(@as(i16, m.b(c + 7)));
                drawSprite(m.uw(0x8ea + k * 2) +% 0x38, px, py - 12);
                m.setb(c + 7, 0);
            }
            if (t == 0xa and m.b(c + 7) == 0x60 and s < 0x10 and s != 8) {
                ascenderExtra(c, s, px, py, 0);
                continue;
            }
            if (t == 0xa and s == 1 and m.b(c + 7) == 0 and m.fg(m.off(c, -0x140)) == 0) {
                ascenderExtra(c, s, px, py, 2);
                continue;
            }
            if (t == 0xa and s == 0xf and m.b(c + 7) == 0 and m.fg(m.off(c, -0x140 + 0x10)) == 0) {
                ascenderExtra(c, s, px, py, -2);
                continue;
            }
            if (t > 0) drawSprite(dominoDesc(t, s), px, @as(i16, m.b(c + 6)) + py);
        }
    }
    y = 0;
    while (y < 13) : (y += 1) {
        var x: i16 = 0;
        while (x < 20) : (x += 1) drawLadderTiles(x, y);
    }
}

/// The ant and anything it carries (0x283C).
pub fn drawAnt() void {
    const ax = m.w(v.ant_x);
    const ay = m.w(v.ant_y);
    const anim = m.w(v.ant_anim);
    const frame = m.w(v.ant_frame);
    const carry = m.b(v.carry);
    const ly = ay * 16 + m.w(v.ant_yoff) + 6;
    const lx = ax * 16 + 8;
    const kind: i16 = @rem(@as(i16, carry) - 1, 10);
    if (carry != 0 and anim >= 0x16 and anim <= 0x1f) {
        const e = m.uw(0xbe6 + @as(u16, @intCast(anim - 0x16)) * 2) +% @as(u16, @bitCast(frame * 4));
        const y = @as(i16, m.b(e + 1)) + ly;
        const x = @as(i16, m.b(e)) + lx;
        var f = m.w(e + 2);
        var desc: u16 = undefined;
        if (f < 0x20) {
            if (f != 7 and (carry == 2 or carry == 3 or carry == 4 or carry == 0xa)) f = 7;
            desc = m.uw(0x8ec + @as(u16, @bitCast(kind * 2))) +% @as(u16, @bitCast(f * 8));
        } else {
            desc = m.uw(0xa3e + @as(u16, @bitCast(f * 2))) +% @as(u16, @bitCast(kind * 8));
        }
        drawSprite(desc, x, y);
    }
    if (anim >= 0xa and anim <= 0x15) {
        const i: u16 = @intCast(anim - 0xa);
        const e = m.uw(0xa66 + i * 2) +% @as(u16, @bitCast(frame * 2));
        drawSprite(m.uw(0xa7e + i * 2) +% @as(u16, @bitCast(kind * 8)), @as(i16, m.b(e)) + lx, @as(i16, m.b(e + 1)) + ly);
    }
    if (anim >= 0 and anim < 0x42 and m.ub(v.anim_frames + @as(u16, @intCast(anim))) != 0) {
        drawSprite(m.uw(v.anim_tab + @as(u16, @intCast(anim)) * 2) +% @as(u16, @bitCast(frame * 10)), lx, ly);
    }
    const climbing = (anim >= 6 and anim <= 9) or (anim >= 0x10 and anim <= 0x13) or (anim >= 0x1a and anim <= 0x1d);
    if (climbing or ax < 0 or ay < 0) return;
    var dx: i16 = -1;
    while (dx <= 1) : (dx += 1) {
        drawLadderTiles(ax + dx, ay);
        if (ay > 0) {
            const f = m.fg(m.cell(ax + dx, ay - 1));
            if ((f == 4 or f == 5) and ax + dx >= 0 and ax + dx <= 0x13)
                drawTile(plx, 5, ax + dx, ay - 1, cellShade(ax + dx, ay - 1), false);
        }
    }
}

pub const ClockState = struct {
    blink: bool = false,
    last: i8 = -1,
};

/// One complete frame of the level screen.
pub fn drawLevel(clock: *ClockState) void {
    var y: i16 = 0;
    while (y < 13) : (y += 1) {
        var x: i16 = 0;
        while (x < 20) : (x += 1) drawCellBackground(x, y);
    }
    drawDominoes();
    drawAnt();
    drawClock(&clock.blink, &clock.last);
}
