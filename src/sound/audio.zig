//! Music and sound effects: the AdLib driver port feeding the OPL2
//! emulator. The caller pulls samples with `render`; the driver is ticked
//! 50.16 times per second of audio, like the original timer interrupt.
//!
//! Song selection follows the original (0x8EEC / 0xA69C / 0xA6FE): each
//! level plays the song named after its theme (names in THEMES\THEME.KEY),
//! a song only restarts when it changes, the menus have no sound effects,
//! and an effect is dropped while another one is still pending.
const std = @import("std");
const assets = @import("../assets.zig");
const adlib = @import("adlib.zig");
const Opl = @import("opl.zig").Opl;
pub const rate = @import("opl.zig").rate;

pub const Mode = enum {
    music, // music and sound effects
    effects, // sound effects only
    off,

    pub fn label(m: Mode) []const u8 {
        return switch (m) {
            .music => "MUSIC",
            .effects => "SOUND",
            .off => "QUIET",
        };
    }
};

pub var mode: Mode = .music;
pub var available = false;

var opl: Opl = .{};
var game: ?adlib.Driver = null;
var intro: ?adlib.Driver = null;
var cur: ?*adlib.Driver = null;
var tick_acc: f64 = 0;
var song_names: [16][16]u8 = undefined;
var current_song: u8 = 0; // 0x72E
var effects_on = false; // 0x72C

/// Volume applied to the chip output. The intro music is mixed much
/// quieter than the game songs (peaks of ~4300 against ~17800 when
/// rendered), so it gets more.
var gain: i32 = 1;

fn oplWrite(_: *anyopaque, reg: u8, val: u8) void {
    opl.write(reg, val);
}

/// Loads the AdLib drivers. Without them the game simply stays silent.
pub fn init() void {
    var dummy: u8 = 0;
    const w = adlib.Writer{ .ctx = &dummy, .func = oplWrite };
    if (assets.load("MUSIC\\OVER_AD.BIN")) |img| {
        defer assets.gpa.free(img);
        game = adlib.Driver.init(assets.gpa, img, w) catch null;
    } else |_| {}
    if (assets.load("MUSIC\\CDEMO_AD.BIX")) |img| {
        defer assets.gpa.free(img);
        intro = adlib.Driver.init(assets.gpa, img, w) catch null;
    } else |_| {}
    if (assets.load("THEMES\\THEME.KEY")) |key| {
        defer assets.gpa.free(key);
        for (0..16) |i| {
            @memset(&song_names[i], 0);
            const o = 0x40 + i * 16;
            if (o + 16 <= key.len) @memcpy(&song_names[i], key[o..][0..16]);
        }
    } else |_| {
        for (&song_names) |*n| @memset(n, 0);
    }
    available = game != null;
}

fn switchTo(d: ?*adlib.Driver) void {
    if (cur == d) return;
    opl.reset();
    cur = d;
    gain = if (d != null and intro != null and d == &intro.?) 2 else 1;
    current_song = 0;
}

/// Song number (1..16) for a theme name, 0 if none.
fn songFor(name: []const u8) u8 {
    for (song_names, 0..) |n, i| {
        const s = std.mem.trimEnd(u8, n[0 .. std.mem.indexOfScalar(u8, &n, 0) orelse 16], " ");
        if (s.len != 0 and std.ascii.eqlIgnoreCase(s, std.mem.trim(u8, name, " "))) return @intCast(i + 1);
    }
    return 0;
}

/// 0x8EEC: music for a screen. `in_level` enables sound effects.
pub fn screen(theme: []const u8, in_level: bool) void {
    if (game == null) return;
    switchTo(&game.?);
    const d = &game.?;
    if (mode == .off) {
        stopSong(d);
        effects_on = false;
        return;
    }
    const want = songFor(theme);
    if (want != current_song) stopSong(d);
    if (in_level) effects_on = true;
    if (mode != .music) return;
    if (want == current_song) return;
    if (want == 0) {
        d.stop();
    } else {
        d.requestSong(want % 13);
    }
    current_song = want;
}

/// 0xA620
fn stopSong(d: *adlib.Driver) void {
    effects_on = false;
    if (current_song != 0) d.stop();
    current_song = 0;
}

/// Applies a mode change right away.
pub fn setMode(m: Mode, theme: []const u8, in_level: bool) void {
    mode = m;
    if (game == null) return;
    if (cur != &game.?) return;
    stopSong(&game.?);
    screen(theme, in_level);
}

/// 0xA6FE: a sound effect requested by the game logic.
pub fn effect(n: i16) void {
    const d = cur orelse return;
    if (game == null or d != &game.?) return;
    if (!effects_on or mode == .off) return;
    if (d.m[0xa] != 0) return;
    d.m[0xa] = @intCast(@mod(n, 0x14));
}

// --------------------------------------------------------------- intro
/// FRNTEND.EXE: start the intro music.
pub fn introStart() void {
    if (intro == null or mode == .off) return;
    switchTo(&intro.?);
    intro.?.m[9] = 0;
    intro.?.m[8] = 1;
    intro.?.m[0xc] = 2;
}

/// FRNTEND.EXE writes the cue straight into the effect byte.
pub fn introCue(v: u8) void {
    const d = cur orelse return;
    if (intro == null or d != &intro.?) return;
    d.m[0xa] = v % 0x12;
}

pub fn introEnd() void {
    if (intro) |*d| {
        if (cur == d) {
            d.m[8] = 0xff;
            d.m[9] = 0;
            d.m[0xa] = 0;
            // the driver silences its channels on its next tick
            d.tick();
        }
    }
    switchTo(null);
}

// --------------------------------------------------------------- output
/// Generates mono 16-bit samples at `rate` Hz.
pub fn render(out: []i16) void {
    const step = adlib.tick_hz / @as(f64, rate);
    for (out) |*s| {
        tick_acc += step;
        if (tick_acc >= 1.0) {
            tick_acc -= 1.0;
            if (cur) |d| d.tick();
        }
        const v = opl.sample() * gain;
        s.* = @intCast(std.math.clamp(v, -32768, 32767));
    }
}
