//! The scene between two levels (0x9E6A): on SCREENS\OPTION1.SCR five
//! ants each fetch the domino of one digit of the next level's code and
//! carry it up into the middle column, so that the code reads from top to
//! bottom. They are extra ants (actor slots 0x10..0x14) driven by the
//! ordinary ant animation handlers, with a scripted decision routine
//! (0x58E0) instead of the player's input.
const std = @import("std");
const m = @import("mem.zig");
const v = @import("vars.zig");
const ant = @import("ant.zig");
const render = @import("render.zig");

const w = m.w;
const setw = m.setw;
const b = m.b;
const setb = m.setb;

pub const first_slot = 0x10;
pub const slots = 5;

// Per-actor state (0x5A5E / 0x5AF4 copy it to and from the ant variables).
const ctx_base: u16 = 0x34bc; // 10 bytes per actor: anim, frame, x, y, yoff
const ctx_state: u16 = 0x2752; // word: handler index
const ctx_carry: u16 = 0x32a; // byte
const ctx_dir: u16 = 0x6922; // word
const ctx_tx_loaded: u16 = 0x343a; // word: target x while carrying
const ctx_ty_loaded: u16 = 0x346e; // word: target y while carrying
const ctx_tx_empty: u16 = 0x6840; // word: x of the domino to fetch
const ctx_p6: u16 = 0x68ac; // word
const ctx_wait: u16 = 0x340; // byte
// The same values while an actor is loaded.
const tx_loaded: u16 = 0x3598;
const ty_loaded: u16 = 0x35a0;
const tx_empty: u16 = 0x2750;
const p6_cur: u16 = 0x28be;
/// Actor records, 16 bytes each: label character, active, label colour flag.
const actor_rec: u16 = 0xa6;

pub fn rec(i: u16) u16 {
    return actor_rec + i * 16;
}

pub fn active(i: u16) bool {
    return m.ub(rec(i) + 1) != 0;
}

/// 0x5A5E
fn load(i: u16) void {
    if (!active(i)) {
        setw(v.ant_x, -1);
        setw(v.ant_y, -1);
        return;
    }
    const c = ctx_base + i * 10;
    setw(v.ant_x, w(c + 4));
    setw(v.ant_y, w(c + 6));
    setw(v.ant_anim, w(c));
    setw(v.ant_yoff, w(c + 8));
    setw(v.ant_frame, w(c + 2));
    setw(v.ant_state, w(ctx_state + i * 2));
    setb(v.carry, b(ctx_carry + i));
    setw(v.ant_dir, w(ctx_dir + i * 2));
    setw(tx_loaded, w(ctx_tx_loaded + i * 2));
    setw(ty_loaded, w(ctx_ty_loaded + i * 2));
    setw(tx_empty, w(ctx_tx_empty + i * 2));
    setw(p6_cur, w(ctx_p6 + i * 2));
    setb(v.anim_wait, b(ctx_wait + i));
}

/// 0x5AF4
fn save(i: u16) void {
    if (!active(i)) return;
    const c = ctx_base + i * 10;
    setw(c + 4, w(v.ant_x));
    setw(c + 6, w(v.ant_y));
    setw(c, w(v.ant_anim));
    setw(c + 8, w(v.ant_yoff));
    setw(c + 2, w(v.ant_frame));
    setw(ctx_state + i * 2, w(v.ant_state));
    setb(ctx_carry + i, b(v.carry));
    setw(ctx_dir + i * 2, w(v.ant_dir));
    setw(ctx_tx_loaded + i * 2, w(tx_loaded));
    setw(ctx_ty_loaded + i * 2, w(ty_loaded));
    setw(ctx_tx_empty + i * 2, w(tx_empty));
    setw(ctx_p6 + i * 2, w(p6_cur));
    setb(ctx_wait + i, b(v.anim_wait));
}

/// Shows or hides an actor and sets the digit drawn on its domino.
pub fn setLabel(i: u16, ch: u8, on: bool) void {
    m.ds[rec(i)] = ch;
    m.ds[rec(i) + 1] = @intFromBool(on);
    m.ds[rec(i) + 2] = 1;
}

/// 0x5C7A: puts actor `i` at (x, y), carrying `carry`, with its targets,
/// and runs its first tick.
pub fn create(i: u16, x: i16, y: i16, carry: i8, fetch_x: i16, p6: i16, dest_x: i16, dest_y: i16) bool {
    const c = ctx_base + i * 10;
    setw(v.ant_yoff, 0);
    setw(c + 8, 0);
    setw(v.ant_frame, 0);
    setw(c + 2, 0);
    setw(v.ant_state, 0x42);
    setw(ctx_state + i * 2, 0x42);
    setb(v.carry, carry);
    setb(ctx_carry + i, carry);
    setw(c + 4, x);
    setw(c + 6, y);
    setw(ctx_tx_loaded + i * 2, dest_x);
    setw(ctx_ty_loaded + i * 2, dest_y);
    setw(ctx_tx_empty + i * 2, fetch_x);
    setw(ctx_p6 + i * 2, p6);
    setb(ctx_wait + i, 0);
    setw(v.ant_anim, 0x21);
    setw(c, 0x21);
    return tick(i);
}

/// 0x5B7A: one tick of actor `i`. Returns true once it has arrived.
pub fn tick(i: u16) bool {
    setw(v.ant_gone, 0);
    load(i);
    var s = w(v.ant_state);
    if (s == 0x42) {
        s = handler(0x42);
        setw(v.ant_state, s);
        if (s != 0x42) setw(v.ant_state, handler(s));
    } else {
        setw(v.ant_state, handler(s));
    }
    save(i);
    return w(v.ant_gone) != 0;
}

/// The actors' handler table (DS:0x356): the walking and climbing
/// handlers of the player's ant, and 0x58E0 for every decision.
fn handler(s: i16) i16 {
    return switch (s) {
        0...29, 33...35, 50 => ant.runHandler(s),
        else => decide(),
    };
}

/// 0x58E0: walk to the domino, pick it up, carry it to the destination.
fn decide() i16 {
    const x = w(v.ant_x);
    const y = w(v.ant_y);
    const here = m.cell(x, y);
    const above = m.off(here, -m.ROW);
    setw(v.ant_frame, 0);
    var r: i16 = 0x42;
    if (b(v.carry) != 0) {
        const dx = w(tx_loaded);
        const dy = w(ty_loaded);
        if (y < dy) {
            r = 8;
            setw(v.ant_anim, 8);
            setw(v.ant_dir, 0x14);
        } else if (x > dx) {
            r = 0;
            setw(v.ant_anim, 0);
            setw(v.ant_dir, -1);
        } else if (x < dx) {
            r = 1;
            setw(v.ant_anim, 1);
            setw(v.ant_dir, 1);
        } else if (y > dy) {
            const f = m.fg(here);
            r = 6;
            if (f == 6 or (f == 4 and m.fg(above) == 5)) {
                if (w(v.ant_dir) == -1) r = 0x1b else if (w(v.ant_dir) == 1) r = 0x1a;
            }
            setw(v.ant_anim, r);
            setw(v.ant_dir, -0x14);
        }
        if (y == dy and x == dx) {
            setw(v.ant_anim, 6);
            r = 0x42;
            setw(v.ant_gone, 1);
        }
    } else {
        const fx = w(tx_empty);
        if (x > fx) {
            r = 0;
            setw(v.ant_anim, 0);
            setw(v.ant_dir, -1);
        } else if (x < fx) {
            r = 1;
            setw(v.ant_anim, 1);
            setw(v.ant_dir, 1);
        } else if (m.dom(here) > 0) {
            ant.pickUp(here);
            r = if (w(v.ant_dir) == -1) 0x16 else 0x17;
            setw(v.ant_anim, r);
            setb(here + 3, 0);
        }
    }
    if (b(v.carry) != 0 and w(v.ant_anim) < 0xa) setw(v.ant_anim, w(v.ant_anim) + 0xa);
    return r;
}

/// Draws actor `i` (0x5A5E + 0x283C + 0x2DF8), if it is active.
pub fn drawActor(i: u16) void {
    load(i);
    if (!active(i)) return;
    render.drawAnt();
    drawLabel(i);
}

/// 0x2EFC: a domino with a letter on it at cell (x, y), as the options
/// screen shows its texts: standing on a floor, held up by an ant where
/// there is none (row 2, the top of the middle ladder), or lying flat for
/// the '<' placeholder. `colour` 1 is the white lettering, 2 the yellow.
pub fn drawLetter(x: i16, y: i16, ch: u8, colour: u8) void {
    if (ch == 0) return;
    setw(v.ant_x, x);
    setw(v.ant_y, y);
    setw(v.ant_frame, 0);
    setw(v.ant_yoff, 0);
    setb(v.carry, colour);
    if (y == 2 or (x == 9 and m.fg(m.cell(x, y)) == 5)) {
        setw(v.ant_anim, 0x10);
    } else if (ch == 0x3c) {
        setw(v.ant_anim, 0xa);
        setw(v.ant_frame, 5);
        setw(v.ant_x, x + 1);
    } else {
        setw(v.ant_anim, 0x3f);
    }
    const g = ch -% 0x20;
    const e = m.uw(0xa72) +% @as(u16, @bitCast(w(v.ant_frame) * 2));
    const px = w(v.ant_x) * 16 + 8 + @as(i16, b(e));
    const py = w(v.ant_y) * 16 + 6 + @as(i16, b(e + 1));
    if (w(v.ant_anim) == 0x3f) {
        const kind: u16 = @intCast(@mod(@as(i16, colour) - 1, 10));
        render.drawSprite(m.uw(0xa8a) +% kind * 8, px, py);
    }
    render.drawAnt();
    if (px <= 0 or px >= 320 or py <= 0 or py >= 200 or g == 0x1c) return;
    _ = render.drawChar(font_digits, g, px - 2, py - 15, if (colour == 1) 0xf else 0xd, 0xff);
}

/// 0x2DF8: the digit on the domino an actor holds up while climbing.
fn drawLabel(i: u16) void {
    const anim = w(v.ant_anim);
    if (anim != 0x10 and anim != 0x12) return;
    if (!active(i)) return;
    const ch = m.ub(rec(i)) -% 0x20;
    if (ch == 0) return;
    const colour: u8 = if (m.ub(rec(i) + 2) == 1) 0xf else 0xd;
    var y = w(v.ant_y) * 16 + w(v.ant_yoff) - 9;
    var x = w(v.ant_x) * 16 + 6;
    const e = m.uw(0xa66 + @as(u16, @intCast(anim - 0xa)) * 2) +% @as(u16, @bitCast(w(v.ant_frame) * 2));
    y += @as(i16, b(e + 1));
    x += @as(i16, b(e));
    _ = render.drawChar(font_digits, ch, x, y, colour, 0xff);
}

const font_digits: u16 = 0x206e;

/// Level number and code shown in the bottom corners (set by `setStatus`).
var status_level: u16 = 0;
var status_code: [5]u8 = @splat('0');

pub fn setStatus(level: usize, code: [5]u8) void {
    status_level = @intCast(level);
    status_code = code;
}

/// 0x1D4C: "LEVEL=nn" in the bottom-left corner and "CODE=nnnnn" in the
/// bottom-right one, outlined, in colour 13 of font 0x206E.
fn drawStatus() void {
    const y = 0xba;
    const colour = 0xd;
    var x: i16 = 0x10;
    const lv = status_level % 100;
    const left = [_]u8{ 'L', 'E', 'V', 'E', 'L', '=', @intCast('0' + lv / 10), @intCast('0' + lv % 10) };
    for (left) |c| {
        render.outlinedChar(font_digits, c - 0x20, x, y, colour);
        x += 8;
    }
    x = 0xf0;
    var right: [10]u8 = undefined;
    @memcpy(right[0..5], "CODE=");
    @memcpy(right[5..], &status_code);
    for (right) |c| {
        render.outlinedChar(font_digits, c - 0x20, x, y, colour);
        x += 8;
    }
}

/// 0x0A52 in game mode: the screen and the actors.
pub fn draw() void {
    var y: i16 = 0;
    while (y < 13) : (y += 1) {
        var x: i16 = 0;
        while (x < 20) : (x += 1) render.drawCellBackground(x, y);
    }
    render.drawDominoes();
    drawStatus();
    var i: u16 = first_slot;
    while (i < first_slot + 6) : (i += 1) drawActor(i);
}

/// Clears the actor slots (end of 0x9E6A).
pub fn finish() void {
    var i: u16 = first_slot;
    while (i < first_slot + 6) : (i += 1) {
        m.ds[rec(i)] = 0;
        m.ds[rec(i) + 1] = 0;
    }
}

/// Column of the domino for digit `d` (two rows of five: 0-4 and 5-9).
pub fn digitColumn(d: u8) i16 {
    return @as(i16, d / 5) * 8 + d % 5 + 3;
}
