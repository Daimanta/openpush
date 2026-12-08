//! Domino behaviour. Each grid cell with a domino has a state byte (+4):
//! 8 = upright, 1..7 = leaning/fallen to the left, 9..15 = to the right.
//! +5 is the fall direction (-1/0/1), +6 a vertical offset in pixels and +7
//! flags (0x70/0x40 = dropping, 0x60 = rising ascender, 0x14.. delay timer).
//! Translated from the routines at 0x5CFC..0x7D14.
const m = @import("mem.zig");
const v = @import("vars.zig");
const sys = @import("sys.zig");

const b = m.b;
const setb = m.setb;
const w = m.w;

const F5 = 5;
const F6 = 6;
const F7 = 7;

inline fn f5(c: u16) i8 {
    return b(c +% F5);
}
inline fn f6(c: u16) i8 {
    return b(c +% F6);
}
inline fn f7(c: u16) i8 {
    return b(c +% F7);
}
inline fn set(c: u16, field: u16, val: anytype) void {
    setb(c +% field, val);
}

/// Index into the 20-wide dirty-flag arrays.
inline fn idx(x: i16, y: i16) u16 {
    return @bitCast(y *% 20 +% x);
}
pub inline fn markDirty(base: u16, x: i16, y: i16, dx: i16, dy: i16) void {
    m.ds[base +% idx(x +% dx, y +% dy)] = 1;
}
fn dirty(x: i16, y: i16, dx: i16, dy: i16) void {
    markDirty(v.dirty, x, y, dx, dy);
}

/// 0x5CFC: two dominoes collide (or one is dropped onto another) and turn
/// into a pile of rubble in cell (x, y).
pub fn dropFall(x: i16, y: i16, kind: i16, mode: i16) void {
    const c = m.cell(x, y);
    const t = m.dom(c);
    var nt: i8 = 0xf;
    if ((t == 0xe or t == 1) and kind == 1) {
        nt = 0xe;
    } else if ((t == 0x10 or t == 2) and kind == 2) {
        nt = 0x10;
    }
    set(c, 3, nt);
    set(c, 4, 1);
    set(c, F5, 1);
    if (f7(c) == 0x70 or mode == 0x70 or f7(c) == 0x60 or mode == 0x60) {
        set(c, F7, 0x70);
        m.ds[c +% F6] &= 0xfc;
    } else {
        set(c, F7, 0);
    }
    dirty(x, y, -1, 0);
    dirty(x, y, 0, 0);
    dirty(x, y, 1, 0);
    sys.sound(4);
}

/// 0x5DDE: something pushes the domino at (x, y) in direction `d`.
/// Returns true if the push "bounced" (the pusher should keep falling),
/// false if the domino absorbed it.
pub fn push(x: i16, y: i16, d: i16) bool {
    const c = m.cell(x, y);
    if (f7(c) == 0x70) return true;
    const t = m.dom(c);
    const collide = switch (t) {
        3 => f5(c) != 0,
        4, 5, 8, 10, 11, 12, 13, 14, 15, 16 => false,
        else => f5(c) == @as(i8, @truncate(-d)),
    };
    if (collide) {
        const n = m.off(c, @as(i32, d) * 8);
        dropFall(x, y, m.dom(n), f7(n));
        return false;
    }
    switch (t) {
        1, 6, 7, 8, 9 => {
            if (m.st(c) != 8) return true;
            sys.sound(t);
            set(c, F5, @as(i8, @truncate(d)));
            set(c, 4, m.st(c) +% @as(i8, @truncate(d)));
            return true;
        },
        2, 11, 12, 13, 14, 15, 16 => return false,
        3 => {
            if (m.st(c) != 8) return true;
            sys.sound(3);
            set(c, F5, -1);
            set(c, 4, m.st(c) -% 1);
            return true;
        },
        4 => {
            if (m.st(c) == 8) {
                sys.sound(4);
                set(c, 4, m.st(c) -% 1);
                set(c, F5, -1);
                return false;
            }
            return m.st(c) == 0;
        },
        5 => {
            if (m.st(c) != 8) return true;
            if (f7(c) == 0) {
                sys.sound(5);
                set(c, F5, @as(i8, @truncate(d)));
                set(c, F7, 0x14);
            }
            return false;
        },
        10 => {
            if (m.st(c) == 0x10) {
                set(c, F5, @as(i8, @truncate(d)));
                return true;
            }
            if (m.st(c) == 8 and f6(c) > -6) {
                if (f7(c) != 0x60) sys.sound(0xa);
                set(c, F5, @as(i8, @truncate(d)));
                set(c, F7, 0x60);
                return false;
            }
            return true;
        },
        else => return true,
    }
}

/// 0x6054: a domino put down at the edge starts dropping (or rising).
pub fn nudge(x: i16, y: i16, d: i16) void {
    _ = d;
    const c = m.cell(x, y);
    set(c, F7, @as(i8, if (m.dom(c) == 0xa) 0x60 else 0x70));
    sys.sound(0xa);
}

/// 0x6098: domino types that topple like a standard domino.
pub fn isToppler(t: i16) bool {
    return switch (t) {
        1, 2, 3, 4, 6, 7, 8, 11, 12, 16, 18 => true,
        else => false,
    };
}

/// 0x60F0: advance a moving domino by one step.
pub fn fallStep(x: i16, y: i16, c: u16) void {
    const fl = f7(c);
    if (fl == 0x40 or fl == 0x70) {
        set(c, F6, f6(c) +% 2);
        set(c, 4, m.st(c) +% f5(c));
    } else if (fl == 0x60) {
        set(c, F6, f6(c) -% 2);
        set(c, 4, m.st(c) +% f5(c));
    }
    set(c, 4, m.st(c) +% f5(c));
    if (m.dom(c) == 0xa and m.st(c) == 8 and f6(c) == -10) set(c, 4, 0x10);
    dirty(x, y, 0, 0);
    dirty(x, y, 0, -1);
    if (m.st(c) > 8) {
        dirty(x, y, 1, 0);
        dirty(x, y, 1, -1);
    }
    if (m.st(c) < 8) {
        dirty(x, y, -1, 0);
        dirty(x, y, -1, -1);
    }
    if (f6(c) == 8) {
        dirty(x, y, f5(c), 0);
        dirty(x, y, f5(c), 1);
    }
}

/// Moves a fallen domino into neighbour cell `n` as a dropping domino.
fn moveInto(c: u16, n: u16, st: i8, off6: i8, flags: i8) void {
    set(n, 3, m.dom(c));
    set(n, 4, st);
    set(n, F5, f5(c));
    set(n, F6, off6);
    set(n, F7, flags);
}

/// 0x619E (and mirrored 0x68A0): a domino lying flat checks whether it
/// slides off the end of its platform.
pub fn lyingLeft(x: i16, y: i16, c: u16) void {
    var l2: i8 = if (x > 0) m.fg(m.cell(x - 1, y)) else 0;
    if (l2 == 5) l2 = 0;
    if ((m.fg(c) == 1 or m.fg(c) == 0x12) and l2 == 0) {
        const below = m.cell(x -% 1, y +% 1);
        if (m.dom(below) != 0) {
            dropFall(x -% 1, y +% 1, m.dom(c), f7(c));
        } else {
            moveInto(c, m.cell(x -% 1, y), 0xe, 2, 0x70);
            sys.sound(0xa);
        }
        set(c, 3, 0);
        set(c, 4, 0);
        set(c, F5, 0);
        dirty(x, y, 0, -1);
        dirty(x, y, -1, -1);
        dirty(x, y, 0, 0);
        dirty(x, y, -1, 0);
        return;
    }
    if (x > 0 and m.fg(c) == 0xc and l2 == 0xb) {
        const n = m.cell(x -% 1, y);
        if (m.dom(n) != 0) {
            dropFall(x -% 1, y, m.dom(c), f7(c));
        } else {
            moveInto(c, n, 0xe, 2, 0x40);
        }
        set(c, 3, 0);
        set(c, 4, 0);
        set(c, F5, 0);
        set(c, F6, 0);
        dirty(x, y, 0, -1);
        dirty(x, y, -1, -1);
        dirty(x, y, 0, 0);
        dirty(x, y, -1, 0);
        return;
    }
    if (x > 0 and y < 0xb and m.fg(c) == 0xb) {
        const n = m.cell(x -% 1, y +% 1);
        if (m.dom(n) != 0) {
            dropFall(x -% 1, y +% 1, m.dom(c), f7(c));
        } else {
            moveInto(c, n, 0xe, -6, 0x40);
        }
        set(c, 3, 0);
        set(c, 4, 0);
        set(c, F5, 0);
        set(c, F6, 0);
        dirty(x, y, 0, -1);
        dirty(x, y, -1, 0);
        dirty(x, y, 0, 0);
        dirty(x, y, -1, 1);
        return;
    }
    set(c, F5, 0);
}

/// 0x6402: state 2 (almost flat, falling left).
pub fn almostLeft(x: i16, y: i16, c: u16) void {
    if (f7(c) == 0x40 or f7(c) == 0x70 or f5(c) == 1) return fallStep(x, y, c);
    const l = m.off(c, -8);
    const l2 = m.off(c, -16);
    if (m.dom(l) != 0) return;
    if (x >= 2 and m.dom(l2) != 0 and m.st(l2) > 0xd) return;
    if (m.dom(l2) == 3) {
        const s = m.st(l2);
        if (s == 1 or s == 0xd or s == 0xc or s == 0xa) return;
    }
    fallStep(x, y, c);
}

/// 0x6494: state 3 (falling left, about to hit the left neighbour).
pub fn hittingLeft(x: i16, y: i16, c: u16) void {
    const l = m.off(c, -8);
    const r = m.off(c, 8);
    if (x > 0 and m.fg(l) == 0xa) return;
    if (f6(c) == 8 and x > 0 and m.fg(l) == 7) return;
    const t = m.dom(l);
    if (t == 0) return fallStep(x, y, c);
    var bounce = false;
    if (t == 2) {
        bounce = true;
    } else if (t == 5) {
        if (m.st(l) != 8) return fallStep(x, y, c);
        bounce = true;
    }
    if (bounce) {
        const blocked = (m.dom(r) == 3 and m.st(r) != 8) or (m.dom(r) != 0 and m.st(r) < 8);
        if (!blocked) {
            set(c, F5, 1);
            _ = push(x -% 1, y, -1);
            sys.sound(2);
            return fallStep(x, y, c);
        }
    }
    if (push(x -% 1, y, -1)) fallStep(x, y, c);
}

/// 0x68A0: mirror of `lyingLeft` for a domino lying to the right.
pub fn lyingRight(x: i16, y: i16, c: u16) void {
    var l2: i8 = if (x < 0x13) m.fg(m.cell(x + 1, y)) else 0;
    if (l2 == 5) l2 = 0;
    if ((m.fg(c) == 3 or m.fg(c) == 0x12) and l2 == 0) {
        const below = m.cell(x +% 1, y +% 1);
        if (m.dom(below) != 0) {
            dropFall(x +% 1, y +% 1, m.dom(c), f7(c));
        } else {
            moveInto(c, m.cell(x +% 1, y), 2, 2, 0x70);
            sys.sound(0xa);
        }
        set(c, 3, 0);
        set(c, 4, 0);
        set(c, F5, 0);
        dirty(x, y, 0, -1);
        dirty(x, y, 1, -1);
        dirty(x, y, 0, 0);
        dirty(x, y, 1, 0);
        return;
    }
    if (x < 0x13 and m.fg(c) == 7 and l2 == 8) {
        const n = m.cell(x +% 1, y);
        if (m.dom(n) != 0) {
            dropFall(x +% 1, y, m.dom(c), f7(c));
        } else {
            moveInto(c, n, 2, 2, 0x40);
        }
        set(c, 3, 0);
        set(c, 4, 0);
        set(c, F5, 0);
        set(c, F6, 0);
        dirty(x, y, 0, -1);
        dirty(x, y, 1, -1);
        dirty(x, y, 0, 0);
        dirty(x, y, 1, 0);
        return;
    }
    if (x < 0x13 and y < 0xb and m.fg(c) == 8) {
        const n = m.cell(x +% 1, y +% 1);
        if (m.dom(n) != 0) {
            dropFall(x +% 1, y +% 1, m.dom(c), f7(c));
        } else {
            moveInto(c, n, 2, -6, 0x40);
        }
        set(c, 3, 0);
        set(c, 4, 0);
        set(c, F5, 0);
        set(c, F6, 0);
        dirty(x, y, 0, -1);
        dirty(x, y, 1, 0);
        dirty(x, y, 0, 0);
        dirty(x, y, 1, 1);
        return;
    }
    set(c, F5, 0);
}

/// 0x680E: state 14 (almost flat, falling right).
pub fn almostRight(x: i16, y: i16, c: u16) void {
    if (f7(c) == 0x40 or f7(c) == 0x70 or f5(c) == -1) return fallStep(x, y, c);
    const r = m.off(c, 8);
    const r2 = m.off(c, 16);
    if (m.dom(r) != 0) return;
    if (x <= 0x11 and m.dom(r2) != 0 and m.st(r2) < 3) return;
    if (m.dom(r2) == 3) {
        const s = m.st(r2);
        if (s == 1 or s == 0xe or s == 0xb or s == 9) return;
    }
    fallStep(x, y, c);
}

/// 0x6700: state 13 (falling right, about to hit the right neighbour).
pub fn hittingRight(x: i16, y: i16, c: u16) void {
    const l = m.off(c, -8);
    const r = m.off(c, 8);
    if (x < 0x13 and m.fg(r) == 0xd) return;
    if (f6(c) == 8 and x < 0x13 and m.fg(r) == 0xc) return;
    const t = m.dom(r);
    if (t == 0) return fallStep(x, y, c);
    var bounce = false;
    if (t == 2) {
        bounce = true;
    } else if (t == 5) {
        if (m.st(r) != 8) return fallStep(x, y, c);
        bounce = true;
    }
    if (bounce) {
        const blocked = (m.dom(l) == 3 and m.st(l) != 8) or (m.dom(l) != 0 and m.st(l) > 8);
        if (!blocked) {
            _ = push(x +% 1, y, 1);
            set(c, F5, -1);
            sys.sound(2);
            return fallStep(x, y, c);
        }
    }
    if (push(x +% 1, y, 1)) fallStep(x, y, c);
}

fn clearDomino(c: u16) void {
    set(c, 3, 0);
    set(c, 4, 0);
    set(c, F5, 0);
    set(c, F6, 0);
    set(c, F7, 0);
}

/// 0x65A2: an upright domino (also handles dropping through the air).
pub fn upright(x: i16, y: i16, c: u16) void {
    if (f7(c) == 0x40) set(c, F7, 0);
    if (f7(c) != 0x70) {
        if (f5(c) != 0) fallStep(x, y, c);
        return;
    }
    const below = m.cell(x, y +% 1);
    if (f6(c) == 0) {
        if (isToppler(m.fg(c))) {
            if (m.dom(below) != 0) dropFall(x, y +% 1, m.dom(c), f7(c));
            set(c, F7, 0);
            if (m.fg(c) == 8 or m.fg(c) == 0xb) set(c, F6, 8);
        } else if (y < 0xc and m.dom(below) != 0) {
            if (m.dom(below) == 3) {
                _ = push(x, y +% 1, -1);
                set(below, F7, m.dom(c));
            } else {
                dropFall(x, y +% 1, m.dom(c), f7(c));
            }
            clearDomino(c);
        } else {
            set(c, F6, f6(c) +% 4);
        }
    } else if (f6(c) == 0xc) {
        if (y < 0xc) {
            set(below, 3, m.dom(c));
            set(below, 4, m.st(c));
            set(below, F5, f5(c));
            set(below, F6, 0);
            set(below, F7, 0x70);
        }
        clearDomino(c);
    } else {
        set(c, F6, f6(c) +% 4);
    }
    dirty(x, y, 0, -1);
    dirty(x, y, 0, 0);
}

/// 0x6B32: the splitter. Its state encodes the two halves (table DS:0x3DC).
pub fn splitter(x: i16, y: i16, c: u16) void {
    const s: u16 = @intCast(@as(u8, @bitCast(m.st(c))));
    var lh: i8 = b(0x3dc + s * 2);
    var rh: i8 = b(0x3dd + s * 2);
    const l = m.off(c, -8);
    const r = m.off(c, 8);
    if (lh == 3) {
        if (!(x > 0 and m.fg(l) == 0xa)) {
            if (m.dom(l) == 0 or push(x -% 1, y, -1)) lh -= 1;
        }
    } else if (lh == 2 and m.dom(l) == 0) lh -= 1;
    if (rh == 3) {
        if (m.dom(r) == 0 or push(x +% 1, y, 1)) rh -= 1;
    } else if (rh == 2 and m.dom(r) == 0) rh -= 1;
    var i: u16 = 0;
    while (i < 0xe) : (i += 1) {
        if (b(0x3de + i * 2) == lh and b(0x3df + i * 2) == rh) break;
    }
    const ns: i8 = @intCast(i + 1);
    if (m.st(c) != ns) {
        set(c, 4, ns);
        dirty(x, y, -1, -1);
        dirty(x, y, 0, -1);
        dirty(x, y, 1, -1);
        dirty(x, y, -1, 0);
        dirty(x, y, 0, 0);
        dirty(x, y, 1, 0);
    }
}

/// 0x6AE8: splitter halves falling (states 4..7).
pub fn splitterFall(x: i16, y: i16, c: u16) void {
    dirty(x, y, 1, -1);
    dirty(x, y, 1, 0);
    fallStep(x, y, c);
    if (m.st(c) == 5) dirty(x, y, 0, -2);
}

/// 0x6C96: the delay domino counts down before toppling.
pub fn delay(x: i16, y: i16, c: u16) void {
    if (f7(c) > 1 and f7(c) != 0x70) {
        set(c, F7, f7(c) -% 1);
        return;
    }
    upright(x, y, c);
}

/// 0x6CBE: the exploder blows a hole in the platform.
pub fn explode(x: i16, y: i16, c: u16) void {
    set(c, 3, 0);
    set(c, 4, 0);
    set(c, 2, 0);
    const r = m.off(c, 8);
    const l = m.off(c, -8);
    switch (m.fg(r)) {
        2, 4, 6 => set(r, 2, 1),
        3 => set(r, 2, 0x12),
        else => {},
    }
    switch (m.fg(l)) {
        1 => set(l, 2, 0x12),
        2, 4, 6 => set(l, 2, 3),
        else => {},
    }
    markDirty(v.bgdirty, x, y, -1, 0);
    markDirty(v.bgdirty, x, y, 0, 0);
    markDirty(v.bgdirty, x, y, 1, 0);
    dirty(x, y, -1, 0);
    dirty(x, y, 0, 0);
    dirty(x, y, 0, -1);
    dirty(x, y, 1, 0);
}

/// Shared tail of the tumbler/bridger "lying" handlers: the cell keeps its
/// state but loses the domino.
fn dirtyLeftPair(x: i16, y: i16) void {
    dirty(x, y, -1, -1);
    dirty(x, y, 0, -1);
    dirty(x, y, -1, 0);
    dirty(x, y, 0, 0);
}
fn dirtyRightPair(x: i16, y: i16) void {
    dirty(x, y, 0, -1);
    dirty(x, y, 1, -1);
    dirty(x, y, 0, 0);
    dirty(x, y, 1, 0);
}

/// 0x6DAE: the tumbler lying left keeps rolling to the left.
pub fn tumblerLeft(x: i16, y: i16, c: u16) void {
    var l2: i8 = if (x > 0) m.fg(m.cell(x - 1, y)) else 0;
    if (l2 == 5) l2 = 0;
    if ((m.fg(c) == 1 or m.fg(c) == 0x12) and l2 == 0) {
        if (m.dom(m.cell(x -% 1, y +% 1)) != 0) {
            dropFall(x -% 1, y +% 1, m.dom(c), f7(c));
        } else {
            moveInto(c, m.cell(x -% 1, y), 0xe, 2, 0x70);
            sys.sound(0xa);
        }
        set(c, 3, 0);
        set(c, 4, 0);
        set(c, F5, 0);
    } else if (x > 0 and m.fg(c) == 0xc and l2 == 0xb) {
        const n = m.cell(x -% 1, y);
        if (m.dom(n) != 0) dropFall(x -% 1, y, m.dom(c), f7(c)) else moveInto(c, n, 0xe, 2, 0x40);
        set(c, 3, 0);
        set(c, 4, 0);
        set(c, F5, 0);
        set(c, F6, 0);
    } else if (x > 0 and y < 0xb and m.fg(c) == 0xb) {
        const n = m.cell(x -% 1, y +% 1);
        if (m.dom(n) != 0) dropFall(x -% 1, y +% 1, m.dom(c), f7(c)) else moveInto(c, n, 0xe, -6, 0x40);
        set(c, 3, 0);
        set(c, 4, 0);
        set(c, F5, 0);
        set(c, F6, 0);
        dirty(x, y, -1, 1);
    } else {
        const n = m.cell(x -% 1, y);
        if (m.dom(n) != 0) {
            dropFall(x -% 1, y, m.dom(c), f7(c));
        } else {
            set(n, 3, 6);
            set(n, 4, 0xe);
            set(n, F5, f5(c));
        }
        set(c, 3, 0);
        set(c, F5, 0);
    }
    dirtyLeftPair(x, y);
}

/// 0x7038: the tumbler lying right keeps rolling to the right.
pub fn tumblerRight(x: i16, y: i16, c: u16) void {
    var l2: i8 = if (x < 0x13) m.fg(m.cell(x + 1, y)) else 0;
    if (l2 == 5) l2 = 0;
    if ((m.fg(c) == 3 or m.fg(c) == 0x12) and l2 == 0) {
        if (m.dom(m.cell(x +% 1, y +% 1)) != 0) {
            dropFall(x +% 1, y +% 1, m.dom(c), f7(c));
        } else {
            moveInto(c, m.cell(x +% 1, y), 2, 2, 0x70);
            sys.sound(0xa);
        }
        set(c, 3, 0);
        set(c, 4, 0);
        set(c, F5, 0);
    } else if (x < 0x13 and m.fg(c) == 7 and l2 == 8) {
        const n = m.cell(x +% 1, y);
        if (m.dom(n) != 0) dropFall(x +% 1, y, m.dom(c), f7(c)) else moveInto(c, n, 2, 2, 0x40);
        set(c, 3, 0);
        set(c, 4, 0);
        set(c, F5, 0);
        set(c, F6, 0);
    } else if (x < 0x13 and y < 0xb and m.fg(c) == 8) {
        const n = m.cell(x +% 1, y +% 1);
        if (m.dom(n) != 0) dropFall(x +% 1, y +% 1, m.dom(c), f7(c)) else moveInto(c, n, 2, -6, 0x40);
        set(c, 3, 0);
        set(c, 4, 0);
        set(c, F5, 0);
        set(c, F6, 0);
        dirty(x, y, 1, 1);
    } else {
        const n = m.cell(x +% 1, y);
        if (m.dom(n) != 0) {
            dropFall(x +% 1, y, m.dom(c), f7(c));
        } else {
            set(n, 3, 6);
            set(n, 4, 2);
            set(n, F5, f5(c));
        }
        set(c, 3, 0);
        set(c, F5, 0);
    }
    dirtyRightPair(x, y);
}

/// 0x72D2: the bridger lying left turns into a bridge over a 1-2 tile gap.
pub fn bridgerLeft(x: i16, y: i16, c: u16) void {
    var l2: i8 = if (x >= 2) m.fg(m.cell(x - 2, y)) else 0;
    var l4: i8 = if (x >= 1) m.fg(m.cell(x - 1, y)) else 0;
    var l6: i8 = m.fg(c);
    var ok = false;
    if (l6 == 1 or l6 == 0x12) {
        if (l4 == 3) {
            l4 = 2;
            ok = true;
        } else if (l4 == 0 and l2 == 3) {
            l2 = 2;
            l4 = 2;
            ok = true;
        } else if (l4 == 0x12) {
            l4 = 1;
            ok = true;
        } else if (l4 == 0 and l2 == 0x12) {
            l2 = 1;
            l4 = 2;
            ok = true;
        }
        if (ok) l6 = if (l6 == 1) 2 else 3;
    }
    if (!ok) return lyingLeft(x, y, c);
    if (x >= 2) {
        set(m.cell(x - 2, y), 2, l2);
        dirty(x, y, -2, 0);
    }
    if (x >= 1) set(m.cell(x - 1, y), 2, l4);
    set(c, 2, l6);
    set(c, 3, 0);
    set(c, F5, 0);
    dirtyLeftPair(x, y);
    markDirty(v.bgdirty, x, y, 0, 0);
    markDirty(v.bgdirty, x, y, -1, 0);
    markDirty(v.bgdirty, x, y, -2, 0);
}

/// 0x7432: the bridger lying right.
pub fn bridgerRight(x: i16, y: i16, c: u16) void {
    var l2: i8 = m.fg(c);
    var l4: i8 = if (x <= 0x12) m.fg(m.cell(x + 1, y)) else 0;
    var l6: i8 = if (x <= 0x11) m.fg(m.cell(x + 2, y)) else 0;
    var ok = false;
    if (l2 == 3 or l2 == 0x12) {
        const n2: i8 = if (l2 == 3) 2 else 1;
        if (l4 == 1) {
            l4 = 2;
            ok = true;
        } else if (l4 == 0 and l6 == 1) {
            l4 = 2;
            l6 = 2;
            ok = true;
        } else if (l4 == 0x12) {
            l4 = 3;
            ok = true;
        } else if (l4 == 0 and l6 == 0x12) {
            l4 = 2;
            l6 = 3;
            ok = true;
        }
        if (ok) l2 = n2;
    }
    if (!ok) return lyingRight(x, y, c);
    set(c, 2, l2);
    if (x <= 0x12) set(m.cell(x + 1, y), 2, l4);
    if (x <= 0x11) {
        set(m.cell(x + 2, y), 2, l6);
        dirty(x, y, 2, 0);
    }
    set(c, 3, 0);
    set(c, F5, 0);
    dirty(x, y, 1, -1);
    dirty(x, y, 0, -1);
    dirty(x, y, 1, 0);
    dirty(x, y, 0, 0);
    markDirty(v.bgdirty, x, y, 0, 0);
    markDirty(v.bgdirty, x, y, 1, 0);
    markDirty(v.bgdirty, x, y, 2, 0);
}

/// 0x75C8: the vanisher disappears once it lies flat.
pub fn vanish(x: i16, y: i16, c: u16) void {
    dirty(x, y, 0, 0);
    dirty(x, y, f5(c), 0);
    dirty(x, y, 0, -1);
    dirty(x, y, f5(c), -1);
    set(c, 3, 0);
    set(c, 4, 0);
    set(c, F5, 0);
}

/// Ascender helpers: write a rising ascender into cell `n`.
fn setRiser(n: u16, st: i8, d: i8, off6: i8) void {
    set(n, F7, 0x60);
    set(n, 3, 0xa);
    set(n, 4, st);
    set(n, F5, d);
    set(n, F6, off6);
}

/// 0x764C / 0x7A28: an ascender lying against the ceiling slides sideways.
pub fn ascenderLying(x: i16, y: i16, c: u16, d: i16) void {
    const lv: i16 = if (f7(c) == 0x50) 1 else 2;
    const ty = y -% lv;
    const side: i8 = blk: {
        if (d < 0) break :blk if (x > 0) m.fg(m.cell(x - 1, ty)) else 0;
        break :blk if (x < 0x13) m.fg(m.cell(x + 1, ty)) else 0;
    };
    const above = m.fg(m.cell(x, ty));
    const end_tile: i8 = if (d < 0) 1 else 3;
    const ds: i8 = @truncate(d);
    const lie: i8 = if (d < 0) 0xe else 2;
    if ((above == end_tile or above == 0x12) and side == 0) {
        if (lv == 1) {
            setRiser(m.cell(x +% d, y), lie, ds, f6(c) -% 2);
        } else if (y > 0) {
            setRiser(m.cell(x +% d, y -% 1), lie, ds, f6(c) +% 0xe);
        }
        clearDomino(c);
        dirty(x, ty, 0, 1);
        dirty(x, ty, 0, 0);
        dirty(x, ty, d, 1);
        dirty(x, ty, d, 0);
        return;
    }
    if (above == 0) {
        clearDomino(c);
        setRiser(m.cell(x, ty +% 1), 8, ds, 0);
        dirty(x, ty, 0, 1);
        dirty(x, ty, 0, 0);
        dirty(x, ty, d, 1);
        dirty(x, ty, d, 0);
        return;
    }
    if (f7(c) != 0x50) {
        const u = m.cell(x, y -% 1);
        set(u, 3, m.dom(c));
        set(u, 4, m.st(c));
        set(u, F5, f5(c));
        set(u, F6, f6(c) +% 0x10);
        set(u, F7, 0x50);
        clearDomino(c);
    }
}

/// 0x7830: an upright ascender floating up.
pub fn ascenderUp(x: i16, y: i16, c: u16) void {
    if (f7(c) != 0x60) {
        if (f5(c) != 0) {
            if (m.st(c) == 0x10) set(c, 4, 8);
            fallStep(x, y, c);
        }
        return;
    }
    const roof = y > 1 and isToppler(m.fg(m.cell(x, y -% 2)));
    const mid = m.fg(m.cell(x, y -% 1));
    done: {
        if (f6(c) == 4 and roof and (mid == 0xa or mid == 0xd)) {
            set(c, 4, 0x10);
            set(c, F7, 0x50);
            break :done;
        }
        if (f6(c) == -6 and roof and (mid == 9 or mid == 0xe)) {
            set(c, 4, 0x10);
            set(c, F7, 0x50);
            break :done;
        }
        if (f6(c) == -10) {
            if (roof) {
                set(c, 4, 0x10);
            } else {
                if (y > 0) {
                    const u = m.cell(x, y -% 1);
                    set(u, 3, 0xa);
                    set(u, 4, 8);
                    set(u, F5, f5(c));
                    set(u, F6, 4);
                    set(u, F7, 0x60);
                }
                set(c, 3, 0);
                set(c, 4, 0);
                set(c, F5, 0);
                set(c, F6, 0);
            }
            set(c, F7, 0);
            break :done;
        }
        if (f6(c) == -8 and roof) set(c, 4, 0x10);
        if (f6(c) == -6 and roof) set(c, 4, 0x11);
        set(c, F6, f6(c) -% 2);
    }
    dirty(x, y, 0, -2);
    dirty(x, y, 0, -1);
    dirty(x, y, 0, 0);
}

/// 0x7C0C: stoppers, splitters and exploders only move when dropped.
fn dropOnly(x: i16, y: i16, c: u16) void {
    if (f7(c) == 0x70) upright(x, y, c);
}

/// 0x7C28: rubble pile settling.
fn rubble(x: i16, y: i16, c: u16) void {
    upright(x, y, c);
    dirty(x, y, 1, 0);
    dirty(x, y, 1, -1);
}

/// Dispatch table at DS:0x3D6 (17 states per domino type).
fn handle(t: i8, s: i8, x: i16, y: i16, c: u16) void {
    switch (t) {
        1, 5, 6, 7, 8, 9, 10 => switch (s) {
            1 => switch (t) {
                1, 5 => lyingLeft(x, y, c),
                6 => tumblerLeft(x, y, c),
                7 => bridgerLeft(x, y, c),
                8 => vanish(x, y, c),
                9 => {
                    lyingLeft(x, y, c);
                    setw(v.trigger_fallen, 1);
                },
                else => ascenderLying(x, y, c, -1),
            },
            2 => if (t == 8 or t == 10) fallStep(x, y, c) else almostLeft(x, y, c),
            3 => hittingLeft(x, y, c),
            4...7, 9...12 => fallStep(x, y, c),
            8 => switch (t) {
                5 => delay(x, y, c),
                10 => ascenderUp(x, y, c),
                else => upright(x, y, c),
            },
            13 => hittingRight(x, y, c),
            14 => if (t == 8 or t == 10) fallStep(x, y, c) else almostRight(x, y, c),
            15 => switch (t) {
                1, 5 => lyingRight(x, y, c),
                6 => tumblerRight(x, y, c),
                7 => bridgerRight(x, y, c),
                8 => vanish(x, y, c),
                9 => {
                    lyingRight(x, y, c);
                    setw(v.trigger_fallen, 1);
                },
                else => ascenderLying(x, y, c, 1),
            },
            // the original table has no bounds check: state 17 of the
            // ascender lands on the next row's first entry (0x7830 again)
            16, 17 => if (t == 10) ascenderUp(x, y, c),
            else => {},
        },
        2 => if (s == 8) dropOnly(x, y, c),
        3 => switch (s) {
            2, 3, 9...14 => splitter(x, y, c),
            4...7 => splitterFall(x, y, c),
            8 => dropOnly(x, y, c),
            else => {},
        },
        4 => switch (s) {
            1 => explode(x, y, c),
            2...7 => fallStep(x, y, c),
            8 => dropOnly(x, y, c),
            else => {},
        },
        11...16 => if (s >= 1 and s <= 5) rubble(x, y, c),
        else => {},
    }
}

const setw = m.setw;

/// 0x7C54: run every domino for one tick.
pub fn tick() void {
    var y: i16 = 0;
    while (y < 13) : (y += 1) {
        var x: i16 = 0;
        while (x < 20) : (x += 1) {
            const c = m.cell(x, y);
            if (m.dom(c) == 0 or m.st(c) == 0) continue;
            handle(m.dom(c), m.st(c), x, y, c);
            if (m.dom(c) == 0xa) {
                const i = idx(x, y);
                if (m.ds[v.dirty +% i -% 1] != 0) m.ds[v.dirty +% i -% 41] = 1;
                if (m.ds[v.dirty +% i] != 0) m.ds[v.dirty +% i -% 40] = 1;
                if (m.ds[v.dirty +% i +% 1] != 0) m.ds[v.dirty +% i -% 39] = 1;
            }
        }
    }
}
