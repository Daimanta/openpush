//! OpenPush: a Zig source port of Pushover (Ocean / Red Rat, 1992).
//! Run from (or point it at) a folder holding the original DOS game files.
const std = @import("std");
const builtin = @import("builtin");
const m = @import("mem.zig");
const v = @import("vars.zig");
const assets = @import("assets.zig");
const sprites = @import("sprites.zig");
const level = @import("level.zig");
const levels = @import("levels.zig");
const render = @import("render.zig");
const theme = @import("theme.zig");
const text = @import("text.zig");
const ui = @import("ui.zig");
const sys = @import("sys.zig");
const snapshot = @import("snapshot.zig");
const intro = @import("intro.zig");
const intermission = @import("intermission.zig");
const cutscene = @import("cutscene.zig");
const options = @import("options.zig");
const save = @import("save.zig");
const audio = @import("sound/audio.zig");
const platform = @import("platform.zig");
const P = platform.backend;
const Key = platform.Key;

const tick_ns: i96 = 54_925_494; // 65536 / 1193182 s: the PC timer tick

var io: std.Io = undefined;
var next_tick: i96 = 0;
var lang: usize = 0;
/// Test hook: OPENPUSH_SCRIPT="frame:key,frame:key..." injects key presses.
var script: []const u8 = "";
var frame_no: u32 = 0;
var script_held: ?Key = null;

fn runScript() void {
    if (script_held) |k| {
        platform.common.release(k);
        script_held = null;
    }
    var it = std.mem.tokenizeScalar(u8, script, ',');
    while (it.next()) |item| {
        const colon = std.mem.indexOfScalar(u8, item, ':') orelse continue;
        const f = std.fmt.parseInt(u32, item[0..colon], 10) catch continue;
        if (f != frame_no) continue;
        const name = item[colon + 1 ..];
        if (name.len == 1) {
            platform.common.press(.char, name[0]);
            continue;
        }
        const k = std.meta.stringToEnum(Key, name) orelse continue;
        platform.common.press(k, 0);
        script_held = k;
    }
}

fn now() i96 {
    return std.Io.Clock.awake.now(io).nanoseconds;
}

/// Shows the frame and waits for the next 18.2 Hz tick.
fn frame() bool {
    return frameFor(tick_ns);
}

/// Shows the frame and waits until `duration` after the previous one.
fn frameFor(duration: i96) bool {
    pumpAudio();
    P.present(&render.fb, &render.palette);
    const t = now();
    if (next_tick == 0 or t - next_tick > 500_000_000) next_tick = t;
    next_tick += duration;
    if (next_tick > t) std.Io.sleep(io, .{ .nanoseconds = next_tick - t }, .awake) catch {};
    platform.common.queue_len = 0;
    P.poll();
    frame_no += 1;
    if (script.len != 0) runScript();
    return !platform.common.quit_requested;
}

var audio_open = false;

/// Keeps about 0.15 s of sound queued ahead of the display.
fn pumpAudio() void {
    if (!audio_open) return;
    const target = audio.rate * 3 / 20;
    var buf: [1024]i16 = undefined;
    var queued = P.audioQueued();
    while (queued < target) {
        const n = @min(buf.len, target - queued);
        audio.render(buf[0..n]);
        P.queueAudio(buf[0..n]);
        queued += n;
    }
}

fn pressed(k: Key) bool {
    for (platform.common.queue[0..platform.common.queue_len]) |e| if (e.key == k) return true;
    return false;
}

fn anyKey() bool {
    for (platform.common.queue[0..platform.common.queue_len]) |e| {
        if (e.key != .none) return true;
    }
    return false;
}

// ------------------------------------------------------------------ title

var title_pix: []u8 = &.{};

/// TITLE.PIX is an Atari ST "Degas" picture: palette + 4 interleaved planes.
fn drawTitle() void {
    const d = title_pix;
    for (0..16) |i| m.setw(render.pal_addr + @as(u16, @intCast(i * 2)), std.mem.readInt(u16, d[2 + i * 2 ..][0..2], .big));
    for (16..32) |i| m.setw(render.pal_addr + @as(u16, @intCast(i * 2)), 0);
    render.buildPalette(0);
    for (0..200) |y| {
        for (0..20) |g| {
            const o = 34 + y * 160 + g * 8;
            for (0..16) |x| {
                var c: u8 = 0;
                for (0..4) |p| {
                    const wv = std.mem.readInt(u16, d[o + p * 2 ..][0..2], .big);
                    c |= @as(u8, @intCast((wv >> @intCast(15 - x)) & 1)) << @intCast(p);
                }
                render.fb[y * 320 + g * 16 + x] = c;
            }
        }
    }
}

const Choice = enum { play, code, quit };

/// The original options screen (0x9D00) as the main menu. Keys: the
/// digits, Backspace and Enter (GO) for the code, arrows and Space for
/// the on-screen keypad, F1/F2/F3 for MUSIC/SOUND/QUIET; L switches
/// the language (a port addition) and Esc asks to quit.
fn optionsMenu(start_level: *usize, start_packets: *u16) !Choice {
    const scr = assets.load("SCREENS\\OPTION0.SCR") catch return titleMenu(start_level, start_packets);
    defer assets.gpa.free(scr);
    try setupOptionsScreen(scr);
    audio.screen("OPTION", false);
    var sel: usize = resume_level;
    var sel_shown: usize = 0;
    defer cutscene.finish();
    var digits: [5]u8 = undefined;
    _ = std.fmt.bufPrint(&digits, "{d:0>5}", .{levels.codeOf(resume_level, resume_packets) % 100000}) catch unreachable;
    options.init(digits, @intFromEnum(audio.mode));
    var msg_timer: u32 = 0;
    var msg: []const u8 = "";
    while (true) {
        if (options.selecting and sel != sel_shown) {
            try showSelected(scr, sel);
            sel_shown = sel;
        }
        options.tick();
        if (options.sound_changed) |sm| {
            options.sound_changed = null;
            audio.setMode(@enumFromInt(sm), "OPTION", false);
            saveProgress();
        }
        options.draw(resume_packets);
        if (msg_timer > 0) {
            msg_timer -= 1;
            ui.box(&.{msg}, null, .{});
        }
        if (!frame()) return .quit;
        for (platform.common.queue[0..platform.common.queue_len]) |e| {
            if (options.selecting) {
                // the level selection: Left/Right one level, Up/Down ten
                const top = unlockedLevels();
                switch (e.key) {
                    .left => sel = if (sel > 1) sel - 1 else top,
                    .right => sel = if (sel < top) sel + 1 else 1,
                    .up => sel = @min(sel + 10, top),
                    .down => sel = if (sel > 10) sel - 10 else 1,
                    .enter, .fire => {
                        start_level.* = sel;
                        start_packets.* = levels.packetsBefore(sel, resume_packets);
                        options.endSelect();
                        return .code;
                    },
                    .escape, .f4 => options.endSelect(),
                    .char => if (e.ch == 'S') options.endSelect(),
                    else => {},
                }
                continue;
            }
            var key: options.Key = .none;
            switch (e.key) {
                .f4 => key = .select,
                .up => options.move(0, -1),
                .down => options.move(0, 1),
                .left => options.move(-1, 0),
                .right => options.move(1, 0),
                .fire => key = options.keyAtCursor(),
                .enter => key = .go,
                .backspace => key = .backspace,
                .f1 => key = .{ .sound = 0 },
                .f2 => key = .{ .sound = 1 },
                .f3 => key = .{ .sound = 2 },
                .char => switch (e.ch) {
                    '0'...'9' => key = .{ .digit = e.ch },
                    'G' => key = .go,
                    'S' => key = .select,
                    'L' => {
                        lang = (lang + 1) % 4;
                        try text.load(lang);
                        saveProgress();
                        msg = text.names[lang];
                        msg_timer = 27;
                    },
                    else => {},
                },
                .escape => {
                    if (askQuit()) return .quit;
                },
                else => {},
            }
            if (key == .select) {
                _ = options.press(key, audio.available);
                options.startSelect();
                sel = @min(@max(resume_level, 1), unlockedLevels());
                sel_shown = 0;
                continue;
            }
            if (!options.press(key, audio.available)) continue;
            // GO
            if (options.code()) |c| {
                if (levels.fromCode(c)) |r| {
                    start_level.* = r.level;
                    start_packets.* = r.packets;
                    return .code;
                }
            }
            msg = text.line(41);
            msg_timer = 36;
        }
    }
}

fn setupOptionsScreen(scr: []const u8) !void {
    level.install(scr);
    try theme.load(level.themeName());
    render.buildPalette(1);
}

/// Levels that may be picked in the level selection: up to the furthest
/// one reached in any game.
fn unlockedLevels() usize {
    return @min(100, @max(best_level, resume_level));
}

/// Shows level `index` in the level selection: its number, theme and code
/// on dominoes, and a picture of it. The picture is drawn with the level's
/// own palette, then matched to the options screen's colours.
fn showSelected(options_scr: []const u8, index: usize) !void {
    var digits: [5]u8 = undefined;
    _ = std.fmt.bufPrint(&digits, "{d:0>5}", .{levels.codeOf(index, levels.packetsBefore(index, resume_packets)) % 100000}) catch unreachable;
    var theme_buf: [10]u8 = undefined;
    var theme_name: []const u8 = "";
    var rgb: [options.thumb_w * options.thumb_h][3]u16 = undefined;
    options.thumb_ok = false;
    if (loadLevelData(index, false)) |_| {
        level.start();
        sys.sfx_count = 0;
        var clock: render.ClockState = .{};
        render.drawLevel(&clock);
        const t = level.themeName();
        @memcpy(theme_buf[0..t.len], t);
        theme_name = theme_buf[0..t.len];
        // 3x3 pixel averages
        for (0..options.thumb_h) |ty| {
            for (0..options.thumb_w) |tx| {
                var acc = [3]u16{ 0, 0, 0 };
                for (0..3) |dy| for (0..3) |dx| {
                    const c = render.palette[render.fb[(ty * 3 + dy) * render.W + tx * 3 + dx]];
                    for (0..3) |k| acc[k] += c[k];
                };
                rgb[ty * options.thumb_w + tx] = .{ acc[0] / 9, acc[1] / 9, acc[2] / 9 };
            }
        }
        options.thumb_ok = true;
    } else |_| {}
    try setupOptionsScreen(options_scr);
    if (options.thumb_ok) {
        for (rgb, 0..) |c, i| options.thumb[i] = nearestColour(c);
    }
    options.showLevel(index, digits, theme_name);
}

fn nearestColour(c: [3]u16) u8 {
    var best: u8 = 0;
    var best_d: i32 = std.math.maxInt(i32);
    for (render.palette, 0..) |p, i| {
        const dr = @as(i32, p[0]) - c[0];
        const dg = @as(i32, p[1]) - c[1];
        const db = @as(i32, p[2]) - c[2];
        const d = dr * dr + dg * dg + db * db;
        if (d < best_d) {
            best_d = d;
            best = @intCast(i);
        }
    }
    return best;
}

fn titleMenu(start_level: *usize, start_packets: *u16) !Choice {
    audio.screen("OPTION", false);
    var sel: usize = 0;
    var code_buf: [5]u8 = undefined;
    var code_len: usize = 0;
    var entering = false;
    var err_timer: u32 = 0;
    while (true) {
        drawTitle();
        var lang_line: [32]u8 = undefined;
        var snd_line: [32]u8 = undefined;
        const items = [_][]const u8{
            "START GAME",
            "ENTER CODE",
            try std.fmt.bufPrint(&lang_line, "LANGUAGE: {s}", .{text.names[lang]}),
            try std.fmt.bufPrint(&snd_line, "SOUND: {s}", .{audio.mode.label()}),
            "QUIT",
        };
        if (entering) {
            var shown: [16]u8 = @splat('.');
            @memcpy(shown[0..code_len], code_buf[0..code_len]);
            ui.box(&.{ "ENTER CODE", shown[0..5] }, null, .{});
        } else if (err_timer > 0) {
            err_timer -= 1;
            ui.box(&.{text.line(41)}, null, .{});
        } else ui.box(&items, sel, .{});
        if (!frame()) return .quit;
        for (platform.common.queue[0..platform.common.queue_len]) |e| {
            if (entering) {
                switch (e.key) {
                    .char => if (e.ch >= '0' and e.ch <= '9' and code_len < 5) {
                        code_buf[code_len] = e.ch;
                        code_len += 1;
                    },
                    .backspace => code_len -|= 1,
                    .escape => entering = false,
                    .enter, .fire => {
                        entering = false;
                        const c = std.fmt.parseInt(u32, code_buf[0..code_len], 10) catch 0xfffff;
                        if (levels.fromCode(c)) |r| {
                            start_level.* = r.level;
                            start_packets.* = r.packets;
                            return .code;
                        }
                        err_timer = 36;
                    },
                    else => {},
                }
                continue;
            }
            switch (e.key) {
                .up => sel = (sel + items.len - 1) % items.len,
                .down => sel = (sel + 1) % items.len,
                .escape => return .quit,
                .enter, .fire => switch (sel) {
                    0 => {
                        // like the original, START continues from the
                        // current code (level 1 in a new session)
                        start_level.* = resume_level;
                        start_packets.* = resume_packets;
                        return .play;
                    },
                    1 => {
                        entering = true;
                        code_len = 0;
                    },
                    2 => {
                        lang = (lang + 1) % 4;
                        try text.load(lang);
                    },
                    3 => audio.setMode(switch (audio.mode) {
                        .music => .effects,
                        .effects => .off,
                        .off => .music,
                    }, "OPTION", false),
                    else => return .quit,
                },
                else => {},
            }
        }
    }
}

// ------------------------------------------------------------------ levels

fn loadLevel(index: usize, hard: bool) !void {
    try loadLevelData(index, hard);
    audio.screen(level.themeName(), true);
}

/// The level, its theme and palette, without touching the music.
fn loadLevelData(index: usize, hard: bool) !void {
    var name: [32]u8 = undefined;
    const scr = try assets.load(try std.fmt.bufPrint(&name, "SCREENS\\P{d:0>5}.SCR", .{levels.screen[index]}));
    defer assets.gpa.free(scr);
    level.install(scr);
    m.setw(v.level_flags, @as(i16, if (hard) 0x100 else 0));
    try theme.load(level.themeName());
    theme.applyLevelPaletteTweaks();
    render.buildPalette(0);
}

/// Hint box shown before a level starts.
fn showHint(index: usize, hard: bool) bool {
    var l1: [40]u8 = undefined;
    var l2: [40]u8 = undefined;
    const head = std.fmt.bufPrint(&l1, "LEVEL {d}", .{index}) catch "";
    _ = hard;
    const code = std.fmt.bufPrint(&l2, "CODE {d:0>5}", .{levels.codeOf(index, packets)}) catch "";
    var clock: render.ClockState = .{};
    while (true) {
        render.drawLevel(&clock);
        var lines: [9][]const u8 = undefined;
        var n: usize = 0;
        lines[n] = head;
        n += 1;
        lines[n] = code;
        n += 1;
        lines[n] = "";
        n += 1;
        for (0..5) |k| {
            const h = std.mem.trim(u8, level.hintLine(lang, k), " ");
            if (h.len == 0) continue;
            lines[n] = h;
            n += 1;
        }
        ui.box(lines[0..n], null, .{});
        if (!frame()) return false;
        if (anyKey()) return true;
    }
}

const Outcome = enum { completed, completed_late, failed, quit, exit_program };

var tokens: u32 = 0;

/// Runs a level until it is won, lost or abandoned. 0x1072.
fn playLevel(restored: bool) Outcome {
    var clock: render.ClockState = .{};
    if (!restored) level.start();
    var countdown: i32 = 0x2d;
    while (true) {
        // input
        var bits: u8 = 0;
        if (platform.common.isHeld(.up)) bits |= sys.Input.up;
        if (platform.common.isHeld(.down)) bits |= sys.Input.down;
        if (platform.common.isHeld(.left)) bits |= sys.Input.left;
        if (platform.common.isHeld(.right)) bits |= sys.Input.right;
        if (platform.common.isHeld(.fire)) bits |= sys.Input.fire;
        sys.input_bits = bits;

        level.clockOverflow();
        render.drawLevel(&clock);
        if (!frame()) return .exit_program;
        if (pressed(.escape)) {
            if (askQuit()) return .quit;
        }
        if (pressed(.pause) or pressed(.char) and lastChar() == 'P') {
            if (!pauseScreen()) return .exit_program;
        }
        level.clockTick();
        sys.sfx_count = 0;
        level.tick();
        for (sys.sfx_queue[0..@min(sys.sfx_count, sys.sfx_queue.len)]) |n| audio.effect(n);
        if (m.w(v.result) != 0) countdown -= 1;
        if (@as(i16, m.b(v.clk_min)) - @as(i16, m.b(v.time_min)) > 0x3d) m.setw(v.abort_level, 1);
        if (m.w(v.editor_mode) != 0) {
            return if (m.ub(v.clk_min) > m.ub(v.time_min)) .completed_late else .completed;
        }
        if ((m.w(v.result) != 0 and countdown <= 0) or m.w(v.abort_level) != 0) return .failed;
    }
}

fn lastChar() u8 {
    var c: u8 = 0;
    for (platform.common.queue[0..platform.common.queue_len]) |e| if (e.key == .char) {
        c = e.ch;
    };
    return c;
}

fn pauseScreen() bool {
    const keep = render.fb;
    while (true) {
        render.fb = keep;
        ui.box(&.{"PAUSED"}, null, .{});
        if (!frame()) return false;
        if (anyKey()) return true;
    }
}

fn askQuit() bool {
    const keep = render.fb;
    var sel: usize = 1;
    while (true) {
        render.fb = keep;
        ui.box(&.{ text.line(42), text.line(14), text.line(15) }, sel + 1, .{});
        if (!frame()) return true;
        if (pressed(.up) or pressed(.down)) sel ^= 1;
        if (pressed(.escape)) return false;
        if (pressed(.enter) or pressed(.fire)) return sel == 0;
    }
}

const After = enum { next, retry, restore, title, exit_program };

/// End-of-level message and menu (0x1134).
fn endMenu(outcome: Outcome, first_try: bool) After {
    const keep = render.fb;
    var msgl: [3][]const u8 = undefined;
    if (outcome == .completed) {
        var lines: [4][]const u8 = .{ text.line(56), "", text.line(37), text.line(57) };
        const n: usize = if (first_try) 4 else 3;
        if (first_try and tokens < 99) tokens += 1;
        while (true) {
            render.fb = keep;
            ui.box(lines[0..n], null, .{});
            if (!frame()) return .exit_program;
            if (anyKey()) return .next;
        }
    }
    const code: usize = if (outcome == .completed_late) 0x1a else @intCast(@max(level.computeResultOr(), 2));
    text.message(code, &msgl);
    var tok_line: [48]u8 = undefined;
    const tl = text.line(28);
    var tlen: usize = 0;
    var i: usize = 0;
    while (i < tl.len) : (i += 1) {
        if (i + 1 < tl.len and tl[i] == '?' and tl[i + 1] == '?') {
            const s = std.fmt.bufPrint(tok_line[tlen..], "{d:0>2}", .{tokens}) catch "";
            tlen += s.len;
            i += 1;
        } else if (tlen < tok_line.len) {
            tok_line[tlen] = tl[i];
            tlen += 1;
        }
    }
    const can_token = tokens > 0 and (outcome == .completed_late or snapshot.valid);
    var opts: [3]After = undefined;
    var labels: [3][]const u8 = undefined;
    var no: usize = 0;
    if (can_token) {
        opts[no] = if (outcome == .completed_late) .next else .restore;
        labels[no] = text.line(33);
        no += 1;
    }
    opts[no] = .retry;
    labels[no] = text.line(34);
    no += 1;
    opts[no] = .title;
    labels[no] = text.line(35);
    no += 1;
    var sel: usize = 0;
    while (true) {
        render.fb = keep;
        var lines: [10][]const u8 = undefined;
        var n: usize = 0;
        for (msgl) |l| if (l.len != 0) {
            lines[n] = l;
            n += 1;
        };
        lines[n] = "";
        n += 1;
        lines[n] = tok_line[0..tlen];
        n += 1;
        if (can_token) {
            lines[n] = text.line(29);
            n += 1;
            lines[n] = if (outcome == .completed_late) text.line(31) else text.line(30);
            n += 1;
        }
        const first_opt = n;
        for (labels[0..no]) |l| {
            lines[n] = l;
            n += 1;
        }
        ui.box(lines[0..n], first_opt + sel, .{});
        if (!frame()) return .exit_program;
        if (pressed(.up)) sel = (sel + no - 1) % no;
        if (pressed(.down)) sel = (sel + 1) % no;
        if (pressed(.escape)) return .title;
        if (pressed(.enter) or pressed(.fire)) {
            if (opts[sel] == .next or opts[sel] == .restore) tokens -= 1;
            return opts[sel];
        }
    }
}

/// Packets of Colin's snacks collected (0xBFE). Bit 8, the ninth packet,
/// is also the "hard" flag of the bonus level and of second-round codes.
var packets: u16 = 0;

fn isHard() bool {
    return packets & 0x100 != 0;
}

/// Where START GAME continues: the level reached last and the packets
/// collected so far (the original keeps both in its current code).
/// Together with the tokens and the settings they are saved to disk
/// (save.zig), so the unfinished game survives the program.
var resume_level: usize = 1;
var resume_packets: u16 = 0;
var resume_tokens: u32 = 0;
/// The furthest level reached in any game (for the level selection).
var best_level: usize = 1;

fn saveProgress() void {
    save.store(.{
        .level = resume_level,
        .packets = resume_packets,
        .tokens = resume_tokens,
        .best = best_level,
        .language = lang,
        .sound = @intFromEnum(audio.mode),
    });
}

/// Updates and saves where the current game stands.
fn reached(index: usize) void {
    resume_level = index;
    best_level = @max(best_level, index);
    resume_packets = packets;
    resume_tokens = tokens;
    saveProgress();
}

/// The game is over: the next one starts at level 1.
fn gameOver() void {
    resume_level = 1;
    resume_packets = 0;
    resume_tokens = 0;
    saveProgress();
}

fn runGame(start: usize, start_packets: u16) !bool {
    var index = start;
    tokens = 0;
    packets = start_packets;
    if (start == resume_level and start_packets == resume_packets) {
        // continuing the unfinished game
        packets = resume_packets;
        tokens = resume_tokens;
    }
    while (index <= 100) {
        reached(index);
        try loadLevel(index, isHard());
        snapshot.valid = false;
        m.setw(v.demo_mode, 0);
        level.start();
        if (!showHint(index, isHard())) return false;
        var first_try = true;
        var restored = true;
        while (true) {
            const out = playLevel(restored);
            restored = false;
            if (out == .exit_program) return false;
            if (out == .quit) return true;
            const after = endMenu(out, first_try);
            switch (after) {
                .exit_program => return false,
                .title => return true,
                .next => {
                    switch (playIntermission(index)) {
                        .next => {},
                        .end => {
                            // after the bonus level, or level 99 without all
                            // packets (the original keeps that code)
                            if (index >= 100) gameOver() else reached(index);
                            return true;
                        },
                        .exit_program => {
                            reached(index + 1);
                            return false;
                        },
                    }
                    index += 1;
                    if (index <= 100) {
                        reached(index);
                        switch (try codeScene(index)) {
                            .next => {},
                            .title => return true,
                            .exit_program => return false,
                        }
                    }
                    break;
                },
                .retry => {
                    try loadLevel(index, isHard());
                    snapshot.valid = false;
                    first_try = false;
                },
                .restore => {
                    snapshot.restore();
                    snapshot.valid = false;
                    restored = true;
                    first_try = false;
                },
            }
        }
    }
    // all 100 puzzles done
    gameOver();
    while (true) {
        ui.box(&.{ text.line(56), "", text.line(37) }, null, .{});
        if (!frame()) return false;
        if (anyKey()) return true;
    }
}

const SceneEnd = enum { next, title, exit_program };

/// 0x9E6A: the scene after each level. Five ants fetch the dominoes of the
/// next level's code. Fire continues with that level at once; otherwise,
/// four seconds after the ants are done, they climb away with the code and
/// the next level starts. (The original goes to its options screen there;
/// the port's title menu is no substitute for it, so it plays on.) Esc
/// returns to the title menu, which continues from that level.
fn codeScene(index: usize) !SceneEnd {
    const scr = assets.load("SCREENS\\OPTION1.SCR") catch return .next;
    defer assets.gpa.free(scr);
    level.install(scr);
    try theme.load(level.themeName());
    render.buildPalette(1);
    audio.screen("OPTION", false);
    defer cutscene.finish();

    var digits: [5]u8 = undefined;
    _ = std.fmt.bufPrint(&digits, "{d:0>5}", .{levels.codeOf(index, packets) % 100000}) catch unreachable;
    cutscene.setStatus(index, digits);
    for (digits, 0..) |ch, k| {
        const i: u16 = cutscene.first_slot + @as(u16, @intCast(k));
        const y: i16 = @intCast(2 * k + 3);
        cutscene.setLabel(i, ch, true);
        _ = cutscene.create(i, 10, y, 0, cutscene.digitColumn(ch - '0'), y, 9, y - 1);
    }

    // the ants fetch the digits; the clock starts once all have arrived
    var done_ticks: u32 = 0;
    var all_done = false;
    var by_fire = false;
    while (true) {
        cutscene.draw();
        if (!frame()) return .exit_program;
        if (pressed(.escape)) break;
        if (pressed(.fire) or pressed(.enter)) {
            by_fire = true;
            break;
        }
        if (all_done) {
            done_ticks += 1;
            if (done_ticks >= 4 * 18) break;
        }
        var done = true;
        for (0..cutscene.slots) |k| {
            if (!cutscene.tick(cutscene.first_slot + @as(u16, @intCast(k)))) done = false;
        }
        if (done) all_done = true;
    }
    if (by_fire) return .next;
    if (pressed(.escape)) return .title;

    // nobody pressed fire: the ants climb away with the code
    for (0..cutscene.slots) |k| {
        const i: u16 = cutscene.first_slot + @as(u16, @intCast(k));
        _ = cutscene.create(i, 9, @intCast(2 * k + 2), 1, 0, 0, 9, -1);
    }
    while (true) {
        cutscene.draw();
        if (!frame()) return .exit_program;
        if (pressed(.escape)) return .title;
        if (pressed(.fire) or pressed(.enter)) return .next;
        var done = true;
        for (0..cutscene.slots) |k| {
            if (!cutscene.tick(cutscene.first_slot + @as(u16, @intCast(k)))) done = false;
        }
        if (done) return .next;
    }
}

const IntermissionEnd = enum { next, end, exit_program };

/// 0xA18A: after a finished level. The original gives the packet only for
/// a level finished in time on the first try; here every finish counts.
/// Waits for a key or about five seconds (90 ticks of the 18.2 Hz clock).
fn playIntermission(index: usize) IntermissionEnd {
    const prize = intermission.find(index) orelse return .next;
    {
        audio.screen("PRIZE", false);
        if (!prize.bonus) {
            var clock: render.ClockState = .{};
            render.drawLevel(&clock);
            const keep = render.fb;
            while (true) {
                render.fb = keep;
                ui.box(&.{ text.line(67), text.line(68), text.line(69) }, null, .{});
                if (!frame()) return .exit_program;
                if (anyKey()) break;
            }
        }
        const saved_pal = m.ds[render.pal_addr..][0..0x40].*;
        defer {
            @memcpy(m.ds[render.pal_addr..][0..0x40], &saved_pal);
            render.buildPalette(0);
        }
        var name: [24]u8 = undefined;
        const pix = assets.load(std.fmt.bufPrint(&name, "DATA\\ANI{d:0>2}.PIX", .{prize.index}) catch "") catch null;
        defer if (pix) |d| assets.gpa.free(d);
        @memset(&render.fb, 0);
        if (pix) |d| _ = intermission.drawPicture(d);
        packets |= @as(u16, 1) << @intCast(prize.index);
        if (!prize.finale) {
            if (assets.load(std.fmt.bufPrint(&name, "DATA\\ANI{d:0>2}.DLX", .{prize.index}) catch "")) |dlx| {
                defer assets.gpa.free(dlx);
                var anim: intermission.Anim = .{ .data = dlx };
                if (!frameFor(intermission.Anim.frame_ns)) return .exit_program;
                while (anim.next()) {
                    if (!frameFor(intermission.Anim.frame_ns)) return .exit_program;
                }
            } else |_| {}
        } else {
            const first: usize = if (packets == 0x1ff) 59 else 63;
            for (0..4) |k| {
                const l = text.line(first + k);
                const wd = render.textWidth(render.font_text, l);
                _ = render.drawText(render.font_text, l, @divTrunc(0x13f - wd, 2), 0x98 + 8 * @as(i16, @intCast(k)), 9, 0xff);
            }
        }
        var ticks: u32 = 0;
        while (ticks < 90) : (ticks += 1) {
            if (!frame()) return .exit_program;
            if (anyKey()) break;
        }
    }
    if (prize.bonus) return .end;
    if (prize.finale and packets != 0x1ff) return .end;
    return .next;
}

fn demoLoop(first: usize) !void {
    var index = first;
    while (true) {
        try loadLevel(index, false);
        m.setw(v.demo_mode, 1);
        level.start();
        const out = playLevel(false);
        if (out == .exit_program or out == .quit) return;
        index = if (index >= 100) 1 else index + 1;
    }
}

fn loadData() !void {
    try assets.loadExeData();
    m.setw(0x63c, 5);
    try sprites.loadDominoes();
    try sprites.loadAnt();
    try text.load(0);
    title_pix = try assets.load("DATA\\TITLE.PIX");
    intermission.load();
}

/// The animated title (DATA\TITLE.PIX with DATA\TITLE.DLX played over
/// it). The DOS version ships both files but never shows them; they are
/// in the same formats as the intermission pictures and animations, so
/// they are played the same way, four VGA retraces per frame. Any key
/// skips it; at the end the picture stays for about three seconds.
fn playTitle() bool {
    const pix = assets.load("DATA\\TITLE.PIX") catch return true;
    defer assets.gpa.free(pix);
    const saved_pal = m.ds[render.pal_addr..][0..0x40].*;
    defer {
        @memcpy(m.ds[render.pal_addr..][0..0x40], &saved_pal);
        render.buildPalette(0);
    }
    @memset(&render.fb, 0);
    if (!intermission.drawPicture(pix)) return true;
    audio.screen("OPTION", false);
    if (assets.load("DATA\\TITLE.DLX")) |dlx| {
        defer assets.gpa.free(dlx);
        var anim: intermission.Anim = .{ .data = dlx };
        if (!frameFor(intermission.Anim.frame_ns)) return false;
        if (anyKey()) return true;
        while (anim.next()) {
            if (!frameFor(intermission.Anim.frame_ns)) return false;
            if (anyKey()) return true;
        }
    } else |_| {}
    var ticks: u32 = 0;
    while (ticks < 55) : (ticks += 1) {
        if (!frame()) return false;
        if (anyKey()) return true;
    }
    return true;
}

/// The intro of FRNTEND.EXE. Any key skips the rest of it.
fn playIntro() bool {
    audio.introStart();
    defer audio.introEnd();
    for (intro.files, 0..) |name, fi| {
        const data = assets.load(name) catch continue;
        defer assets.gpa.free(data);
        var fli = intro.Fli.init(data) catch continue;
        while (true) {
            const more = fli.next() catch false;
            if (!more) break;
            for (intro.cues) |c| {
                if (c.file == fi and c.frame == fli.index) audio.introCue(c.effect);
            }
            if (!frameFor(intro.frame_ns)) return false;
            if (anyKey()) return true;
        }
    }
    return true;
}

fn findGameDir(arena: std.mem.Allocator, args: []const [:0]const u8) !std.Io.Dir {
    const cwd = std.Io.Dir.cwd();
    const candidates = [_][]const u8{ ".", "..", "../..", "../../.." };
    if (args.len > 1 and !std.mem.startsWith(u8, args[1], "--")) return cwd.openDir(io, args[1], .{ .iterate = true });
    // look around the working directory first, then around the executable
    const exe_dir = std.process.executableDirPathAlloc(io, arena) catch ".";
    for ([_][]const u8{ ".", exe_dir }) |base| {
        for (candidates) |c| {
            const path = try std.fs.path.join(arena, &.{ base, c });
            var d = cwd.openDir(io, path, .{ .iterate = true }) catch continue;
            assets.init(io, arena, d);
            if (assets.exists("ANT.EXE")) return d;
            d.close(io);
        }
    }
    return error.GameFilesNotFound;
}

/// Windows GUI programs have no console, so errors and crashes would
/// vanish silently; show them in a message box as well.
pub const panic = std.debug.FullPanic(panicHandler);

/// No per-thread signal stack: it would put 256 KiB of thread-local data in
/// the executable, and glibc then refuses to start threads with small
/// stacks, such as the 64 KiB audio thread of SDL 2.0.x.
pub const std_options: std.Options = .{ .signal_stack_size = null };

fn panicHandler(msg: []const u8, ret_addr: ?usize) noreturn {
    var buf: [400]u8 = undefined;
    P.showError(std.fmt.bufPrint(&buf, "OpenPush crashed: {s}", .{msg}) catch msg);
    std.debug.defaultPanic(msg, ret_addr);
}

pub fn main(init: std.process.Init) !void {
    run(init) catch |e| {
        var buf: [200]u8 = undefined;
        P.showError(std.fmt.bufPrint(&buf, "OpenPush stopped with an error: {s}", .{@errorName(e)}) catch "OpenPush stopped with an error.");
        return e;
    };
}

fn run(init: std.process.Init) !void {
    io = init.io;
    const arena = init.arena.allocator();
    const args = try init.minimal.args.toSlice(arena);
    script = init.environ_map.get("OPENPUSH_SCRIPT") orelse "";
    for (args[1..]) |a| {
        if (std.mem.eql(u8, a, "--version")) {
            std.debug.print("OpenPush {s} (a source port of Pushover)\n", .{@import("build_options").version});
            return;
        }
    }
    const dir = findGameDir(arena, args) catch {
        P.showError("Pushover data files not found.\nRun this program from the folder with ANT.EXE (or a sub-folder of it),\nor pass that folder as the first argument.");
        return;
    };
    assets.init(io, arena, dir);
    loadData() catch |e| {
        var buf: [160]u8 = undefined;
        P.showError(std.fmt.bufPrint(&buf, "Could not load the Pushover data files ({s}).\nThis port needs the DOS version (ANT.EXE V01.23).", .{@errorName(e)}) catch "Could not load the data files.");
        return;
    };
    P.init(arena, "OpenPush", 3) catch |e| {
        var buf: [256]u8 = undefined;
        const hint = switch (e) {
            error.SdlNotFound => if (builtin.os.tag == .windows)
                "SDL2.dll was not found. Put SDL2.dll (from libsdl.org, SDL 2.x, 64-bit) next to openpush.exe."
            else
                "SDL2 was not found. Install it, e.g. 'sudo apt install libsdl2-2.0-0' or 'sudo dnf install SDL2'.",
            else => "Could not open a window.",
        };
        P.showError(std.fmt.bufPrint(&buf, "{s} ({s})", .{ hint, @errorName(e) }) catch hint);
        return;
    };
    defer P.deinit();
    audio.init();
    audio_open = P.openAudio(audio.rate);

    // the unfinished game and the settings of the last session
    save.init(io, arena, init.environ_map);
    const saved = save.load();
    resume_level = saved.level;
    resume_packets = saved.packets;
    resume_tokens = saved.tokens;
    best_level = @max(saved.best, saved.level);
    if (saved.language != 0) {
        lang = saved.language;
        text.load(lang) catch {};
    }
    audio.mode = @enumFromInt(saved.sound);
    for (args) |a| {
        if (std.mem.eql(u8, a, "--quiet")) audio.mode = .off;
    }

    // --demo N: watch the recorded solution of level N (1..100)
    if (args.len > 2 and std.mem.eql(u8, args[args.len - 2], "--demo")) {
        const n = std.fmt.parseInt(usize, args[args.len - 1], 10) catch 1;
        try demoLoop(std.math.clamp(n, 1, 100));
        return;
    }
    // --title: show the animated title only
    for (args) |a| {
        if (std.mem.eql(u8, a, "--title")) {
            _ = playTitle();
            return;
        }
    }
    // --scene N: show the scene that leads to level N
    if (args.len > 2 and std.mem.eql(u8, args[args.len - 2], "--scene")) {
        const n = std.fmt.parseInt(usize, args[args.len - 1], 10) catch 2;
        _ = try codeScene(std.math.clamp(n, 1, 100));
        return;
    }
    // --intermission N: show the packet intermission that follows level N
    if (args.len > 2 and std.mem.eql(u8, args[args.len - 2], "--intermission")) {
        const n = std.fmt.parseInt(usize, args[args.len - 1], 10) catch 11;
        try loadLevel(std.math.clamp(n, 1, 100), false);
        level.start();
        packets = 0xff;
        _ = playIntermission(n);
        return;
    }
    const skip_intro = for (args) |a| {
        if (std.mem.eql(u8, a, "--no-intro")) break true;
    } else false;
    // --continue: straight into the unfinished game
    const go_on = for (args) |a| {
        if (std.mem.eql(u8, a, "--continue")) break true;
    } else false;
    if (go_on) {
        if (!try runGame(resume_level, resume_packets)) return;
    } else if (!skip_intro) {
        if (!playIntro()) return;
        if (!playTitle()) return;
    }
    while (true) {
        var start: usize = 0;
        var start_packets: u16 = 0;
        const c = try optionsMenu(&start, &start_packets);
        if (c == .quit) break;
        if (!try runGame(start, start_packets)) break;
    }
}
