//! Level loading, doors, completion checks and the per-tick game update.
const std = @import("std");
const m = @import("mem.zig");
const v = @import("vars.zig");
const sys = @import("sys.zig");
const ant = @import("ant.zig");
const dominoes = @import("dominoes.zig");

const w = m.w;
const setw = m.setw;
const b = m.b;
const setb = m.setb;

pub const header_size = 0x95e;

/// 0x7F9A: install an unpacked .SCR file into the grid and header area.
pub fn install(scr: []const u8) void {
    var i: usize = 0;
    while (i < 260) : (i += 1) {
        const c: u16 = @intCast(m.GRID + i * 8);
        const s = scr[i * 6 ..];
        m.ds[c] = s[1];
        m.ds[c + 1] = s[0];
        m.ds[c + 2] = s[2];
        m.ds[c + 3] = s[3];
        m.ds[c + 4] = 8;
        m.ds[c + 5] = 0;
        m.ds[c + 6] = 0;
        m.ds[c + 7] = 0;
    }
    const n = @min(header_size, scr.len - 0x618);
    @memcpy(m.ds[v.level_hdr..][0..n], scr[0x618..][0..n]);
}

pub fn themeName() []const u8 {
    const s = m.ds[v.level_hdr..][0..10];
    return s[0 .. std.mem.indexOfScalar(u8, s, 0) orelse 10];
}

/// Hint text: 4 languages x 5 lines of 16 bytes (NUL-terminated).
pub fn hintLine(lang: usize, line: usize) []const u8 {
    const s = m.ds[0xcdc + lang * 80 + line * 16 ..][0..16];
    return s[0 .. std.mem.indexOfScalar(u8, s, 0) orelse 16];
}

fn doorIdx(x: i16, y: i16) u16 {
    return @bitCast(y *% 20 +% x);
}

/// 0x560E: animate the entrance and exit doors.
pub fn doors() void {
    {
        const x: i16 = b(v.door_in_x);
        const y: i16 = b(v.door_in_y);
        const c = m.cell(x, y);
        if (m.fg(c) < 0x14 or m.fg(c) > 0x17) return;
        const i = doorIdx(x, y);
        if (w(v.door_in_timer) != 0) {
            m.decw(v.door_in_timer);
        } else {
            if (w(v.door_in_open) != 0 and m.fg(c) != 0x17) {
                setw(v.door_in_timer, 2);
                setb(c + 2, m.fg(c) + 1);
                m.ds[v.dirty +% i] = 1;
                m.ds[v.bgdirty +% i] = 1;
            }
            if (w(v.door_in_open) == 0 and m.fg(c) != 0x14) {
                setw(v.door_in_timer, 2);
                setb(c + 2, m.fg(c) - 1);
                m.ds[v.dirty +% i] = 1;
                m.ds[v.bgdirty +% i] = 1;
                if (m.fg(c) == 0x14) sys.sound(0x11);
            }
        }
    }
    const x: i16 = b(v.door_out_x);
    const y: i16 = b(v.door_out_y);
    const c = m.cell(x, y);
    if (m.fg(c) < 0x14 or m.fg(c) > 0x17) return;
    if (w(v.door_out_timer) != 0) {
        m.decw(v.door_out_timer);
        return;
    }
    const i = doorIdx(x, y);
    if (m.fg(c) == 0x14 and w(v.level_done) != 0) finishLevel();
    if (w(v.trigger_fallen) != 0 and w(v.exit_checked) == 0) {
        setw(v.exit_checked, 1);
        if (allFallen()) {
            setw(v.door_out_open, 1);
            sys.sound(0x10);
            setw(v.level_done, 1);
        }
    }
    const marks = [_]u16{ 0, 20, 19, 21 };
    if (w(v.door_out_open) != 0 and m.fg(c) != 0x17) {
        if (allFallen()) {
            setw(v.door_out_timer, 2);
            setb(c + 2, m.fg(c) + 1);
            for (marks) |o| m.ds[v.dirty +% i +% o] = 1;
            m.ds[v.bgdirty +% i] = 1;
        } else {
            setw(v.door_out_open, 0);
            setw(v.level_done, 0);
        }
    }
    if (w(v.door_out_open) == 0 and m.fg(c) != 0x14) {
        setw(v.door_out_timer, 2);
        setb(c + 2, m.fg(c) - 1);
        for (marks) |o| m.ds[v.dirty +% i +% o] = 1;
        m.ds[v.bgdirty +% i] = 1;
        if (m.fg(c) == 0x14) sys.sound(0x11);
    }
}

/// 0x0E7C: the ant walked out and the exit door closed: level won.
fn finishLevel() void {
    setb(v.clk_run, 0);
    setw(v.abort_level, 0);
    setw(v.editor_mode, 1);
}

/// 0x5338: true when every domino that must fall has fallen.
/// On failure stores the reason in `result`.
pub fn allFallen() bool {
    var ok = true;
    if (b(v.carry) != 0) {
        setw(v.result, 0xe);
        ok = false;
    }
    if (!ok) return false;
    var i: u16 = 0;
    while (i < 260) : (i += 1) {
        const c = m.GRID + i * 8;
        const t = m.dom(c);
        const s = m.st(c);
        const L = struct {
            fn fail(okp: *bool) void {
                okp.* = false;
                setw(v.result, 0xb);
            }
        };
        if (t <= 0 or t == 2 or t == 3 or t == 6 or t == 9 or t >= 0xb) {
            if (t >= 0xb) {
                ok = false;
                setw(v.result, 5);
                continue;
            }
            if (t == 6) {
                if (s < 8) {
                    if (s != 2) {
                        L.fail(&ok);
                        continue;
                    }
                    if (m.dom(c - 8) > 0) continue;
                    if (m.dom(c - 16) > 0 and m.st(c - 16) > 8) continue;
                    L.fail(&ok);
                    continue;
                }
                if (s > 8) {
                    if (s != 0xe) {
                        L.fail(&ok);
                        continue;
                    }
                    if (m.dom(c + 8) > 0) continue;
                    if (m.dom(c + 16) > 0 and m.st(c + 16) < 8) continue;
                    L.fail(&ok);
                    continue;
                }
                standing(&ok);
                continue;
            }
            if (t != 3) continue;
            const l = c -% 8;
            const r = c +% 8;
            if (s == 1) continue;
            if (s == 3 and m.st(l) == 8 and m.st(r) == 8) continue;
            if (s == 0xc and m.st(l) == 8) continue;
            if (s == 0xb and m.st(r) == 8) continue;
            if (s == 2) {
                if (m.dom(l) <= 0) L.fail(&ok);
                if (m.dom(r) <= 0) L.fail(&ok);
                continue;
            }
            if (s == 0xa) {
                if (m.dom(l) <= 0) L.fail(&ok);
                continue;
            }
            if (s == 9) {
                if (m.dom(r) <= 0) L.fail(&ok);
                continue;
            }
            if (s == 0xd and m.st(l) == 8) {
                if (m.dom(l) <= 0) L.fail(&ok);
                continue;
            }
            if (s == 0xe and m.st(r) == 8) {
                if (m.dom(r) <= 0) L.fail(&ok);
                continue;
            }
            standing(&ok);
            continue;
        }
        if (s < 8) {
            var la = c -% 8;
            if (s == 1) continue;
            if (s == 2) {
                const l1 = la;
                la = c -% 16;
                if (m.dom(l1) > 0) continue;
                if (m.dom(la) > 0 and m.st(la) > 8) continue;
                if (m.dom(la) == 3) continue;
            }
            if (s == 3 and m.st(la) == 8) continue;
            L.fail(&ok);
            continue;
        }
        if (s == 8) {
            standing(&ok);
            continue;
        }
        var la = c +% 8;
        if (s == 0xf) continue;
        if (s == 0xe) {
            const r1 = la;
            la = c +% 16;
            if (m.dom(r1) > 0) continue;
            if (m.dom(la) > 0 and m.st(la) < 8) continue;
            if (m.dom(la) == 3) continue;
        }
        if (s == 0xd and m.st(la) == 8) continue;
        L.fail(&ok);
    }
    return ok;
}

fn standing(ok: *bool) void {
    if (ok.*) setw(v.result, 8);
    ok.* = false;
}

/// 0x52A6: work out the result message when the level is over.
pub fn computeResult() i16 {
    var r: i16 = 2;
    var upright_splitters: i16 = 0;
    var i: u16 = 0;
    while (i < 260) : (i += 1) {
        const c = m.GRID + i * 8;
        if (m.dom(c) >= 0xb) r = 5;
        if (m.dom(c) == 3 and m.st(c) == 8) upright_splitters += 1;
    }
    if (r == 2 and w(v.pushes_left) == 0 and upright_splitters == 0) r = 0x17;
    if (w(v.door_out_open) != 0) r = if (b(v.carry) != 0) 0xe else 0x14;
    return r;
}

/// 0x141C + 0x1A48: start playing the installed level.
pub fn start() void {
    setw(v.editor_mode, 0);
    setw(v.result, 0);
    setw(v.pushes_left, 1);
    ant.init();
    // 0x1A48: reset the clock display caches and the clock itself.
    setb(0x61de, 0xff);
    setb(0x346c, 0xff);
    setb(0x634e, 0xff);
    setb(0x359a, 0xff);
    setb(0x28c0, 0);
    setb(0x33c0, 0);
    setb(v.clk_min, 0);
    setb(v.clk_sec, 0);
    setb(v.clk_tick, 0);
    setb(v.clk_sec, 0x3b - b(v.time_sec));
    setb(v.clk_run, 1);
}

/// 0x57F6 + 0x7C54: one game tick (18.2 per second).
pub fn tick() void {
    doors();
    ant.tick();
    dominoes.tick();
}

/// The timer interrupt advances the level clock while it runs.
pub fn clockTick() void {
    if (b(v.clk_run) == 0) return;
    var t = m.ub(v.clk_tick) +% 1;
    if (t >= 0x12) {
        t = 0;
        var s = m.ub(v.clk_sec) +% 1;
        if (s >= 0x3c) {
            s = 0;
            m.ds[v.clk_min] +%= 1;
        }
        m.ds[v.clk_sec] = s;
    }
    m.ds[v.clk_tick] = t;
}

/// Part of the clock display (0x1B32) that changes game state: when the
/// time limit runs out exactly, nudge the seconds so it shows "overtime".
pub fn clockOverflow() void {
    const d: i8 = b(v.time_min) -% b(v.clk_min);
    if (d < 0 and d == -1 and b(v.clk_sec) == 0) {
        m.ds[v.clk_sec] +%= 1;
        setb(v.clk_run, 1);
    }
}

/// Result code for the end-of-level message (0x1134 uses 0x52A6 when the
/// game did not set one itself).
pub fn computeResultOr() i16 {
    const r = w(v.result);
    return if (r != 0) r else computeResult();
}
