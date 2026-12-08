//! The original options screen (0x9C20 / 0x9D00 / 0x963C / 0x970C) on
//! SCREENS\OPTION0.SCR: a keypad for the level code, the current code and
//! sound setting spelled on dominoes, the packets of snacks collected, and
//! ants that carry lettered dominoes on and off the top rows to spell the
//! credits. Texts, the keypad layout and the credits script are read from
//! ANT.EXE's data segment, like everything else.
const std = @import("std");
const m = @import("mem.zig");
const v = @import("vars.zig");
const render = @import("render.zig");
const cutscene = @import("cutscene.zig");

const w = m.w;
const setw = m.setw;
const ub = m.ub;

// ---- data in ANT.EXE's data segment
const keypad_labels: u16 = 0x1c36; // 15 x {x, y, string}
const keypad_keys: u16 = 0x1c0e; // 4 x 4 words: key of each keypad cell
const keypad_col: u16 = 0x1c04; // cell x of each keypad column
const keypad_row: u16 = 0x1c08; // cell y of each keypad row
const sound_words: u16 = 0x1bfe; // 3 pointers: " MUSIC", " SOUND", " QUIET"
const script: u16 = 0x19aa; // credits script, 7-byte entries
const font: u16 = 0x206e;
const packet_sprite: u16 = 0x90e;

// ---- state in the data segment, at the original's offsets
const letters: u16 = 0x656; // 4 rows x 16: letters standing on the top rows
const letter_colour: u16 = 0x696;
const shown: u16 = 0x6d6; // 2 rows x 6: code digits, sound word
const code_str: u16 = 0xca0; // [1..5] digits typed, ' ' = empty

pub const Key = union(enum) {
    digit: u8,
    backspace,
    go,
    sound: u2, // 0 MUSIC, 1 SOUND, 2 QUIET
    select, // the level selection (port addition, fourth key of the last row)
    none,
};

pub var cur_x: i16 = 3;
pub var cur_y: i16 = 2;
var typed: usize = 5; // 0x6EE
var sound_mode: u2 = 0; // 0x654
var sound_sel: u2 = 0; // 0x2748
var sound_wait: u8 = 0; // 0x2746
pub var sound_changed: ?u2 = null;

// credits script (0x963C)
var step: u16 = 0; // 0x2742
var state: u16 = 8; // 0x6E8
var wait_ticks: u16 = 0; // 0x2744
var arg_row: i16 = 0;
var arg_str: u16 = 0;
var arg_colour: u8 = 0;
var spawn_phase: u16 = 0; // 0x273A

/// The game's own random generator (0xBEF1), a 15-bit LFSR.
fn random() u16 {
    var a = m.uw(v.rng);
    var bit = a & 1;
    if (a & 2 != 0) bit ^= 1;
    a >>= 1;
    if (bit != 0) a |= 0x4000;
    m.setw(v.rng, a);
    return a;
}

fn rec(i: u16) u16 {
    return cutscene.rec(i);
}
fn recw(i: u16, o: u16) i16 {
    return w(rec(i) + o);
}
fn setRecw(i: u16, o: u16, val: i16) void {
    setw(rec(i) + o, val);
}

/// 0x970C(1): resets the keypad for `code` (five digits) and sound `mode`.
pub fn init(digits: [5]u8, mode: u2) void {
    m.ds[code_str] = ' ';
    @memcpy(m.ds[code_str + 1 ..][0..5], &digits);
    typed = 5;
    sound_mode = mode;
    sound_sel = mode;
    sound_wait = 0;
    sound_changed = null;
    cur_x = 3;
    cur_y = 2;
    @memset(m.ds[letters..][0..0x80], 0);
    for (0..16) |i| {
        m.ds[rec(@intCast(i))] = 0;
        m.ds[rec(@intCast(i)) + 1] = 0;
    }
    step = 0;
    state = 8;
    wait_ticks = 0;
    spawn_phase = 0;
    updateShown();
}

/// The two rows of lettered dominoes: the code being typed and the sound
/// setting (0x9B63). While a new setting is pending its word lies flat.
fn updateShown() void {
    const word = m.uw(sound_words + @as(u16, sound_mode) * 2);
    for (0..6) |k| {
        const kk: u16 = @intCast(k);
        const ch = ub(word + kk);
        m.ds[shown + 6 + kk] = if (k == 0) 0 else if (sound_mode != sound_sel) 0x3c else if (ch == ' ') 0 else ch;
        const c = ub(code_str + kk);
        m.ds[shown + kk] = if (k == 0) 0 else if (c == ' ') 0x3c else c;
    }
}

/// The code typed so far, if complete.
pub fn code() ?u32 {
    var n: u32 = 0;
    for (1..6) |k| {
        const c = ub(code_str + @as(u16, @intCast(k)));
        if (c < '0' or c > '9') return null;
        n = n * 10 + (c - '0');
    }
    return n;
}

/// Moves the keypad cursor (0x97BC): four columns, the bottom row three.
pub fn move(dx: i16, dy: i16) void {
    cur_x = @max(0, cur_x + dx);
    cur_y = std.math.clamp(cur_y + dy, 0, 3);
    cur_x = @min(cur_x, 3);
}

/// The key under the cursor (0x1C0E).
pub fn keyAtCursor() Key {
    if (cur_x == 3 and cur_y == 3) return .select;
    const k = m.uw(keypad_keys + @as(u16, @intCast(cur_y * 4 + cur_x)) * 2);
    return switch (k) {
        '0'...'9' => .{ .digit = @intCast(k) },
        8 => .backspace,
        'G' => .go,
        0x3b00 => .{ .sound = 0 },
        0x3c00 => .{ .sound = 1 },
        0x3d00 => .{ .sound = 2 },
        else => .none,
    };
}

/// Handles a key (0x98C3 onwards). Returns true for GO.
pub fn press(key: Key, music_ok: bool) bool {
    switch (key) {
        .digit => |c| {
            // put the cursor on the key, as if it had been pressed there
            if (c == '0') {
                cur_x = 1;
                cur_y = 2;
            } else {
                cur_x = @intCast((c - '1') % 4);
                cur_y = @intCast((c - '1') / 4);
            }
            if (typed == 5) {
                typed = 1;
                @memset(m.ds[code_str..][0..6], ' ');
            } else typed += 1;
            m.ds[code_str + typed] = c;
        },
        .backspace => {
            cur_x = 2;
            cur_y = 2;
            if (typed > 0) {
                m.ds[code_str + typed] = ' ';
                typed -= 1;
            }
        },
        .go => {
            cur_x = 3;
            cur_y = 2;
            return true;
        },
        .sound => |s| {
            cur_x = s;
            cur_y = 3;
            if (s != 0 or music_ok) {
                sound_sel = s;
                sound_wait = 5;
            }
        },
        .select => {
            cur_x = 3;
            cur_y = 3;
        },
        .none => {},
    }
    updateShown();
    return false;
}

// ------------------------------------------------------------- level selection
// A port addition in the screen's own style: the level number and its
// theme are spelled on the top rows, its code on the code row, and a small
// picture of the level replaces the keypad.

pub var selecting = false;
pub const thumb_w = 106;
pub const thumb_h = 66;
pub var thumb: [thumb_w * thumb_h]u8 = @splat(0);
pub var thumb_ok = false;

/// Shows level `index` (its code `digits`, its theme name) in the screen.
pub fn showLevel(index: usize, digits: [5]u8, theme_name: []const u8) void {
    m.ds[code_str] = ' ';
    @memcpy(m.ds[code_str + 1 ..][0..5], &digits);
    typed = 5;
    updateShown();
    @memset(m.ds[letters..][0..0x80], 0);
    var buf: [16]u8 = undefined;
    const lv = std.fmt.bufPrint(&buf, "LEVEL {d}", .{index}) catch "";
    putText(1, lv, 2);
    putText(2, theme_name, 1);
}

/// Stands a text on row `row`, centred in its 16 columns.
fn putText(row: u16, t: []const u8, colour: u8) void {
    const n = @min(t.len, 16);
    const start = (16 - n) / 2;
    for (t[0..n], 0..) |c, k| {
        const ch = std.ascii.toUpper(c);
        if (ch == ' ' or ch < 0x21 or ch > 0x5f) continue;
        const o: u16 = @intCast(row * 16 + start + k);
        m.ds[letters + o] = ch;
        m.ds[letter_colour + o] = colour;
    }
}

pub fn startSelect() void {
    selecting = true;
    for (0..16) |i| {
        m.ds[rec(@intCast(i))] = 0;
        m.ds[rec(@intCast(i)) + 1] = 0;
    }
}

/// Back to the keypad; the credits start again from the beginning.
pub fn endSelect() void {
    selecting = false;
    @memset(m.ds[letters..][0..0x80], 0);
    step = 0;
    state = 8;
    wait_ticks = 0;
    spawn_phase = 0;
}

/// One tick of the screen's own life: the sound word and the credits.
pub fn tick() void {
    if (sound_wait != 0) {
        sound_wait -= 1;
        if (sound_wait == 2) {
            sound_mode = sound_sel;
            sound_changed = sound_mode;
        }
        updateShown();
    }
    if (!selecting) credits();
}

// ------------------------------------------------------------- credits

/// 0x963C: one step of the script that spells the credits.
fn credits() void {
    switch (state) {
        8 => {
            const e = script + step * 7;
            const cmd = w(e);
            if (cmd < 0 or cmd > 2) {
                step = 0;
                return;
            }
            state = @intCast(cmd);
            arg_row = w(e + 2);
            arg_str = m.uw(e + 4);
            arg_colour = ub(e + 6);
            step += 1;
        },
        0 => {
            spell(arg_row, arg_str, arg_colour);
            state = 4;
            if (bringIn()) state = 8;
        },
        4 => if (bringIn()) {
            state = 8;
        },
        2 => {
            clear(arg_row, arg_str, arg_colour);
            state = 5;
            if (takeAway()) state = 8;
        },
        5 => if (takeAway()) {
            state = 8;
        },
        1 => {
            wait_ticks = (wait_ticks + 1) & 0xf;
            if (wait_ticks == 0) state = 8;
        },
        else => state = 8,
    }
}

/// 0x8F38: an actor record for a letter in column `col` of `row`.
fn letterRecord(col: i16, ch: u8, row: i16, i: u16, colour: u8) bool {
    if (ch == ' ') return false;
    const side: i16 = if (col < 8) 2 else 0x11;
    const start_x: i16 = if (col < 8) -1 else 0x14;
    m.ds[rec(i)] = ch;
    m.ds[rec(i) + 2] = colour;
    if (random() & 1 != 0 or row == 3) {
        setRecw(i, 4, start_x);
        setRecw(i, 6, col + 2);
        setRecw(i, 8, col + 2);
        setRecw(i, 0xa, 3);
    } else {
        setRecw(i, 4, start_x);
        setRecw(i, 6, side);
        setRecw(i, 8, col + 2);
        setRecw(i, 0xa, 0xb);
    }
    setRecw(i, 0xc, 3);
    setRecw(i, 0xe, row);
    return true;
}

/// 0x8FDC: sets up the letters of `str` (16 characters) for `row`, from
/// the middle outwards.
fn spell(row: i16, str: u16, colour: u8) void {
    for (0..16) |i| {
        m.ds[rec(@intCast(i))] = 0;
        m.ds[rec(@intCast(i)) + 1] = 0;
    }
    var slot: u16 = 0;
    var k: i16 = 7;
    while (k >= 0) : (k -= 1) {
        const ku: u16 = @intCast(k);
        if (letterRecord(k, ub(str + ku), row, slot, colour)) slot += 1;
        if (letterRecord(15 - k, ub(str + 15 - ku), row, slot, colour)) slot += 1;
    }
}

/// Moves the actors of one stage; an actor that reached its waypoint goes
/// on to its final place. Returns the slots that have arrived.
fn runActors(comptime final: fn (u16) void) void {
    var i: u16 = 0;
    while (i < 16) : (i += 1) {
        if (m.ds[rec(i) + 1] == 0) continue;
        // the original ticks them twice per frame
        var done = cutscene.tick(i);
        if (!done) done = cutscene.tick(i);
        if (!done) continue;
        const c = 0x34bc + i * 10;
        const x = w(c + 4);
        const y = w(c + 6);
        const dx = recw(i, 8);
        const dy = recw(i, 0xe);
        if (x != dx or y != dy) {
            _ = cutscene.create(i, x, y, @bitCast(m.ds[rec(i) + 2]), 0, 0, dx, dy);
        } else final(i);
    }
}

fn placeLetter(i: u16) void {
    m.ds[rec(i) + 1] = 0;
    const row: u16 = @bitCast(recw(i, 0xe));
    const x: u16 = @bitCast(recw(i, 8));
    m.ds[letters - 2 + row * 16 + x] = m.ds[rec(i)];
    m.ds[letter_colour - 2 + row * 16 + x] = m.ds[rec(i) + 2];
    m.ds[rec(i)] = 0;
}

fn dropLetter(i: u16) void {
    m.ds[rec(i) + 1] = 0;
    m.ds[rec(i)] = 0;
}

fn anyPending() bool {
    var i: u16 = 0;
    while (i < 16) : (i += 1) if (m.ds[rec(i)] != 0) return true;
    return false;
}

/// 0x908A: brings the letters in. Returns true when all are in place.
fn bringIn() bool {
    runActors(placeLetter);
    if (spawn_phase == 0) {
        // one new ant per round (the original's per-entrance check always
        // picks the same entrance, since no start position is 0)
        var i: u16 = 0;
        while (i < 16) : (i += 1) {
            if (m.ds[rec(i)] == 0 or m.ds[rec(i) + 1] != 0) continue;
            const sx = recw(i, 4);
            const sy = recw(i, 0xa);
            _ = cutscene.create(i, sx, sy, @bitCast(m.ds[rec(i) + 2]), 0, 0, recw(i, 6), recw(i, 0xc));
            const fx: u16 = @bitCast(recw(i, 8));
            const fr: u16 = @bitCast(recw(i, 0xe));
            m.ds[letters - 2 + fr * 16 + fx] = 0;
            m.ds[rec(i) + 1] = 1;
            break;
        }
    }
    const pending = anyPending();
    spawn_phase = (spawn_phase + 1) % 6;
    return !pending;
}

/// 0x92D0: sets up the removal of the letters of `row`. On row 3, letters
/// that the next text (`next`) has in the same place may stay.
fn clear(row: i16, next: u16, colour: u8) void {
    for (0..16) |i| {
        m.ds[rec(@intCast(i))] = 0;
        m.ds[rec(@intCast(i)) + 1] = 0;
    }
    const base: u16 = letters + @as(u16, @bitCast(row)) * 16;
    var keep_from: i16 = 0; // left half: letters from here on stay
    var keep_right = false;
    if (row == 3) {
        keep_right = true;
        var k: i16 = 7;
        while (k >= 0) : (k -= 1) {
            const ch = ub(next + @as(u16, @intCast(k)));
            if (ub(base + @as(u16, @intCast(k))) != ch) break;
            if (ch != ' ') keep_from = k;
        }
    }
    var slot: u16 = 0;
    var k: i16 = 0;
    while (k < 8) : (k += 1) {
        const ku: u16 = @intCast(k);
        const l = ub(base + ku);
        if (l != 0 and !(keep_from != 0 and k >= keep_from)) {
            m.ds[rec(slot)] = l;
            m.ds[rec(slot) + 2] = colour;
            setRecw(slot, 4, k + 2);
            if (random() & 1 != 0) {
                setRecw(slot, 6, 0);
                setRecw(slot, 0xe, 3);
            } else {
                setRecw(slot, 6, 2);
                setRecw(slot, 0xe, 0xb);
            }
            setRecw(slot, 8, -1);
            setRecw(slot, 0xa, row);
            setRecw(slot, 0xc, 3);
            slot += 1;
        }
        const r = ub(base + 15 - ku);
        if (r == 0) continue;
        if (keep_right and ub(next + 15 - ku) == r) continue;
        m.ds[rec(slot)] = r;
        m.ds[rec(slot) + 2] = colour;
        setRecw(slot, 4, 0x11 - k);
        if (random() & 1 != 0) {
            setRecw(slot, 6, 0x14);
            setRecw(slot, 0xe, 3);
        } else {
            setRecw(slot, 6, 0x11);
            setRecw(slot, 0xe, 0xb);
        }
        setRecw(slot, 8, 0x14);
        setRecw(slot, 0xa, row);
        setRecw(slot, 0xc, 3);
        slot += 1;
        keep_right = false;
    }
}

/// 0x9480: carries the letters away. Returns true when all are gone.
fn takeAway() bool {
    runActors(dropLetter);
    var i: u16 = 0;
    while (i < 16) : (i += 1) {
        if (spawn_phase != 0) break;
        if (m.ds[rec(i)] == 0 or m.ds[rec(i) + 1] != 0) continue;
        const x = recw(i, 4);
        const y = recw(i, 0xa);
        _ = cutscene.create(i, x, y, @bitCast(m.ds[rec(i) + 2]), 0, 0, recw(i, 6), recw(i, 0xc));
        m.ds[letters - 2 + @as(u16, @bitCast(y)) * 16 + @as(u16, @bitCast(x))] = 0;
        m.ds[rec(i) + 1] = 1;
        _ = cutscene.tick(i);
        spawn_phase += 1;
    }
    const pending = anyPending();
    spawn_phase = (spawn_phase + 1) % 6;
    return !pending;
}

// ------------------------------------------------------------- drawing

/// The palette entry closest to an RGB colour.
fn nearest(r: i32, g: i32, bl: i32) u8 {
    var best: u8 = 0;
    var best_d: i32 = std.math.maxInt(i32);
    for (render.palette[0..32], 0..) |c, i| {
        const dr = @as(i32, c[0]) - r;
        const dg = @as(i32, c[1]) - g;
        const db = @as(i32, c[2]) - bl;
        const d = dr * dr + dg * dg + db * db;
        if (d < best_d) {
            best_d = d;
            best = @intCast(i);
        }
    }
    return best;
}

/// The "SNACKS" bar at the bottom of the screen, below the packets
/// collected. (The original shows a brand logo picture here.)
fn drawSnackBar() void {
    const x0: i16 = 0x50;
    const y0: i16 = 0xba;
    const bw: i16 = 144;
    const bh: i16 = 14;
    const fill = nearest(230, 190, 40);
    const light = nearest(255, 240, 150);
    const dark = nearest(70, 40, 10);
    var y: i16 = 0;
    while (y < bh) : (y += 1) {
        var x: i16 = 0;
        while (x < bw) : (x += 1) {
            const edge_dark = y == bh - 1 or x == bw - 1;
            const edge_light = y == 0 or x == 0;
            const c = if (edge_dark) dark else if (edge_light) light else fill;
            const sx = x0 + x;
            const sy = y0 + y;
            if (sx < 0 or sx >= render.W or sy < 0 or sy >= render.H) continue;
            render.fb[@as(usize, @intCast(sy)) * render.W + @as(usize, @intCast(sx))] = c;
        }
    }
    const label = "SNACKS";
    const tw = render.textWidth(font, label);
    _ = render.drawText(font, label, x0 + @divTrunc(bw - tw, 2), y0 + 2, dark, 0xff);
}

/// 0x0A52 in options mode: the whole screen.
pub fn draw(packets: u16) void {
    var y: i16 = 0;
    while (y < 13) : (y += 1) {
        var x: i16 = 0;
        while (x < 20) : (x += 1) render.drawCellBackground(x, y);
    }
    // drawn into the background by 0x9C20: the bar at the bottom and the keypad
    drawSnackBar();
    if (selecting) drawThumb() else for (0..15) |i| {
        const e = keypad_labels + @as(u16, @intCast(i)) * 6;
        const s = m.uw(e + 4);
        const len = std.mem.indexOfScalar(u8, m.ds[s..][0..16], 0) orelse 16;
        _ = render.drawText(font, m.ds[s..][0..len], w(e), w(e + 2), 7, 0xff);
    }
    // the code and the sound setting
    for (0..2) |r| {
        for (0..6) |c| {
            const g = ub(shown + @as(u16, @intCast(r * 6 + c)));
            if (g != 0) cutscene.drawLetter(@intCast(c + 3), @intCast(r * 2 + 7), g, 1);
        }
    }
    var i: u16 = 0;
    while (i < 16) : (i += 1) cutscene.drawActor(i);
    for (0..4) |r| {
        for (0..16) |c| {
            const o: u16 = @intCast(r * 16 + c);
            const ch = ub(letters + o);
            if (ch != 0) cutscene.drawLetter(@intCast(c + 2), @intCast(r), ch, ub(letter_colour + o));
        }
    }
    // the packets of snacks collected
    for (0..9) |k| {
        if (packets & (@as(u16, 1) << @intCast(k)) == 0) continue;
        render.drawSprite(m.uw(packet_sprite), @as(i16, @intCast(6 + k)) * 16 - 3, 11 * 16 + 6);
    }
    if (selecting) return;
    drawSelectKey();
    drawCursor(ub(keypad_col + @as(u16, @intCast(cur_x))), ub(keypad_row + @as(u16, @intCast(cur_y))));
}

/// The picture of the selected level, framed like the keypad cursor.
fn drawThumb() void {
    const x0: usize = 152;
    const y0: usize = 62;
    for (0..thumb_h + 4) |yy| {
        for (0..thumb_w + 4) |xx| {
            const edge = yy == 0 or xx == 0 or yy == thumb_h + 3 or xx == thumb_w + 3;
            const inner = yy >= 2 and xx >= 2 and yy < thumb_h + 2 and xx < thumb_w + 2;
            const c: u8 = if (edge) 0xf else if (inner and thumb_ok) thumb[(yy - 2) * thumb_w + xx - 2] else 0;
            render.fb[(y0 + yy - 2) * render.W + x0 + xx - 2] = c;
        }
    }
}

/// The fourth key of the bottom keypad row: three little stacked levels.
fn drawSelectKey() void {
    const cx: usize = @as(usize, ub(keypad_col + 3)) * 16;
    const cy: usize = @as(usize, ub(keypad_row + 3)) * 16;
    for (0..3) |r| {
        const y = cy + 3 + r * 4;
        for (3..13) |x| render.fb[y * render.W + cx + x] = 7;
        // a domino standing on each floor
        render.fb[(y - 1) * render.W + cx + 5 + r * 3] = 7;
        render.fb[(y - 2) * render.W + cx + 5 + r * 3] = 7;
    }
}

/// 0x07A6: the white square around the selected key.
fn drawCursor(cx: u8, cy: u8) void {
    const x0: usize = @as(usize, cx) * 16;
    const y0: usize = @as(usize, cy) * 16;
    for (0..16) |k| {
        render.fb[y0 * render.W + x0 + k] = 0xf;
        render.fb[(y0 + 15) * render.W + x0 + k] = 0xf;
        render.fb[(y0 + k) * render.W + x0] = 0xf;
        render.fb[(y0 + k) * render.W + x0 + 15] = 0xf;
    }
}
