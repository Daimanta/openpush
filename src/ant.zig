//! The ant ("G.I. Ant"): decision logic and helpers.
//! Translated from the original routines at 0x36EA..0x4694.
const m = @import("mem.zig");
const v = @import("vars.zig");
const sys = @import("sys.zig");
const dominoes = @import("dominoes.zig");
const snapshot = @import("snapshot.zig");

const w = m.w;
const setw = m.setw;
const b = m.b;
const setb = m.setb;

fn anim() i16 {
    return w(v.ant_anim);
}
fn setAnim(a: i16) void {
    setw(v.ant_anim, a);
}
fn dir() i16 {
    return w(v.ant_dir);
}
fn carry() i8 {
    return b(v.carry);
}

/// 0x4630: advance the current animation by one frame after `delay` ticks.
/// Returns true when the animation has finished.
pub fn animStep(delay: i8) bool {
    setb(v.anim_wait, b(v.anim_wait) -% 1);
    if (b(v.anim_wait) > 0) return false;
    m.incw(v.ant_frame);
    const a: u16 = @bitCast(anim());
    if (w(v.ant_frame) >= @as(i16, b(v.anim_frames +% a))) {
        setw(v.ant_frame, 0);
        setw(v.ant_yoff, w(v.ant_base_yoff));
        setb(v.anim_wait, 0);
        return true;
    }
    const frames = m.uw(v.anim_tab +% a *% 2);
    const fr: u16 = @bitCast(w(v.ant_frame));
    setw(v.ant_yoff, w(frames +% fr *% 10 +% 8) +% w(v.ant_base_yoff));
    setb(v.anim_wait, delay);
    return false;
}

/// 0x3908: pick up the domino in `c`.
pub fn pickUp(c: u16) void {
    setb(v.carry, m.dom(c));
    setw(v.carry_cell, c);
    setb(c + 3, 0);
    setb(c + 4, 8);
    setb(c + 5, 0);
    setb(c + 6, 0);
    setb(c + 7, 0);
}

/// 0x394C: put the carried domino down at (x, y).
pub fn putDown(x: i16, y: i16) void {
    const c = m.cell(x, y);
    const k: i16 = carry();
    blk: {
        if (m.dom(c) > 0) {
            const a = anim();
            dominoes.dropFall(x, y, k, if (a == 0x18 or a == 0x19) 0 else 0x70);
            break :blk;
        }
        if (x > 0 and m.dom(m.left(c)) != 0 and m.st(m.left(c)) >= 0xc) {
            dominoes.dropFall(x, y, k, 0);
            break :blk;
        }
        if (x < 0x13 and m.dom(m.right(c)) != 0 and m.st(m.right(c)) <= 4) {
            dominoes.dropFall(x, y, k, 0);
            break :blk;
        }
        setb(c + 3, carry());
        setb(c + 4, 8);
        setb(c + 5, 0);
        setb(c + 6, 0);
        setb(c + 7, 0);
    }
    setb(v.carry, 0);
    setw(v.carry_cell, 0);
}

/// 0x3A0A: true if the ant has nothing to stand on in cell `c`.
pub fn shouldFall(c: u16) bool {
    if (w(v.ant_y) >= 0xc) return true;
    const f = m.fg(c);
    if (f == 0 or f >= 0x14) return true;
    if (f != 5) return false;
    const a = anim();
    if (a >= 6 and a <= 9) return false;
    if (a < 0x10 or a > 0x13) return true;
    return false;
}

/// 0x3A52: can the carried domino be placed next to the ant (`d` = -1/0/1)?
pub fn canPlace(c0: u16, d: i16) bool {
    const nx = d +% w(v.ant_x);
    if (d == -1 and nx < 0) return false;
    if (d == 1 and nx > 0x13) return false;
    const c = m.off(c0, @as(i32, d) * 8);
    if (m.dom(c) != 0) return false;
    const f = m.fg(c);
    if (f == 7) {
        if (d == -1) return false;
    } else if (f == 0xc) {
        if (d == 1) return false;
    } else if (f == 1 or f == 2 or f == 3 or f == 4 or f == 6) {
        if (carry() != 8 and w(v.ant_y) > 0) {
            const u = m.up(c);
            if (m.fg(u) >= 0x14 and m.fg(u) <= 0x17) return false;
        }
    } else return false;
    if (nx < 0x13 and m.dom(m.right(c)) != 0 and m.st(m.right(c)) < 8) return false;
    if (nx > 0 and m.dom(m.left(c)) != 0 and m.st(m.left(c)) > 8) return false;
    return true;
}

/// 0x3B40: can the ant push the domino next to it in direction `d`?
pub fn canPush(c0: u16, d: i16) bool {
    const c = m.off(c0, @as(i32, d) * 8);
    if (carry() != 0) return false;
    if (m.dom(c) == 0) return false;
    if (m.fg(c) == 0 or m.fg(c) == 5) return false;
    if (w(v.ant_base_yoff) != 0) return false;
    if (m.dom(c) == 3) return false;
    if (m.st(c) != 8) return false;
    if (m.dom(c0) == 0) return true;
    if (d == -1) return m.st(c0) >= 8;
    return m.st(c0) <= 8;
}

/// 0x3BB6: idle behaviour (fidgeting, stepping off ladder ends, etc.).
fn idle(c: u16) i16 {
    var ret: i16 = 0x21;
    const a = anim();
    if (a == 0x26 or a == 0x27) return 0x42;
    const ic = w(v.idle_count);
    if (dir() == -0x14 or dir() == 0x14) {
        if (ic <= 0x28) return ret;
        const below = m.down(c);
        const above = m.up(c);
        if (m.fg(c) == 6 or m.fg(c) == 4) {
            const l = m.left(c);
            const r = m.right(c);
            if (m.fg(l) > 0 and m.fg(l) != 5) {
                ret = if (carry() != 0) 0x1d else 0;
                setAnim(ret);
                setw(v.ant_dir, -1);
                return ret;
            }
            if (m.fg(r) > 0 and m.fg(r) != 5) {
                ret = if (carry() != 0) 0x1c else 1;
                setAnim(ret);
                setw(v.ant_dir, 1);
                return ret;
            }
            setw(v.ant_dir, -1);
            return ret;
        }
        if (m.fg(above) == 4 or (m.fg(above) == 5 and ic > 0xa0)) {
            setAnim(6);
            return 6;
        }
        if (m.fg(below) == 5 or m.fg(below) == 6 or (m.fg(below) == 4 and m.fg(c) == 5)) {
            setAnim(8);
            return 8;
        }
        return ret;
    }
    if (carry() != 0) {
        if (ic == 1) {
            ret = if (dir() == -1) 0x14 else 0x15;
            setAnim(ret);
            return ret;
        }
        if (ic > 0x28 and canPlace(c, 0)) {
            m.incw(v.ant_x);
            setw(v.ant_frame, 4);
            setAnim(0x18);
            return 0x18;
        }
        if (ic > 0x28 and canPlace(c, -1)) {
            setAnim(0x18);
            return 0x18;
        }
        if (ic > 0x28 and canPlace(c, 1)) {
            setAnim(0x19);
            return 0x19;
        }
        return ret;
    }
    if (m.dom(c) == 4) {
        if (a == 0x32) return ret;
        setAnim(0x31);
        return 0x31;
    }
    const lo: u8 = @truncate(@as(u16, @bitCast(ic)));
    if (lo & 0x20 == 0x20 and lo & 0x1f == 0) {
        sys.sound(0xe);
        setAnim(0x22);
        return 0x22;
    }
    if (lo & 0x20 == 0x20 and lo & 0x1f < 5) {
        setAnim(0x22);
        return 0x22;
    }
    if (ic == 0xcc) {
        setAnim(0x23);
        return 0x23;
    }
    if (ic == 0xdc) {
        setw(v.idle_count, 0);
        return ret;
    }
    if (ic > 4) setAnim(0x21);
    return ret;
}

/// Reads the next input byte: from the level's recorded demo in demo mode,
/// otherwise from the player (0xB06B).
fn nextInput() u8 {
    var inp: u8 = sys.input_bits;
    if (w(v.demo_mode) != 0) {
        const p: u16 = @bitCast(w(v.demo_pos));
        m.incw(v.demo_pos);
        inp = m.ub(v.demo_data +% p);
        if (w(v.demo_pos) > 0x7ff) setw(v.abort_level, 1);
    } else if (w(v.rec_enable) != 0 and w(v.rec_active) != 0) {
        const p: u16 = @bitCast(w(v.demo_pos));
        m.incw(v.demo_pos);
        m.ds[v.demo_data +% p] = inp;
        if (w(v.demo_pos) > 0x7ff) setw(v.demo_pos, 0x7ff);
        if (w(v.demo_pos) == 0x7ff) setw(v.rec_active, 0);
    }
    return inp;
}

/// 0x3DDA: the ant has finished an action; choose the next one.
/// Returns the next handler state (0x42 = decide again next tick).
pub fn decide() i16 {
    const x = w(v.ant_x);
    const y = w(v.ant_y);
    const c = m.cell(x, y);
    const l = m.left(c);
    const r = m.right(c);
    setw(v.ant_frame, 0);

    if (shouldFall(c)) {
        m.incw(v.fall_count);
        if (y == 0xd) {
            setAnim(0x41);
            setw(v.ant_frame, 0xc);
            return 0x41;
        }
        setAnim(0x30);
        return 0x30;
    }
    if (anim() == 0x26 and w(v.ant_frame) == 0) {
        if ((m.dom(c) > 0 and m.st(c) < 8) or (m.dom(l) > 0 and m.st(l) > 8)) {
            setAnim(0x40);
            return 0x40;
        }
    }
    if (anim() == 0x27 and w(v.ant_frame) == 0) {
        if ((m.dom(c) > 0 and m.st(c) > 8) or (m.dom(r) > 0 and m.st(r) < 8)) {
            if (w(v.ant_x) < 0x13) m.incw(v.ant_x);
            setAnim(0x40);
            return 0x40;
        }
    }

    var ret: i16 = 0x21;
    const inp = nextInput();
    if (inp & sys.Input.down == 0) setw(v.down_latch, 0);
    if (inp & sys.Input.up == 0) setw(v.up_latch, 0);

    if (w(v.fall_count) != 0) {
        if (w(v.fall_count) > 3) {
            setAnim(0x41);
            ret = 0x41;
        } else {
            setAnim(0x33);
            ret = 0x33;
            if (m.fg(c) == 8 or m.fg(c) == 0xb) {
                setw(v.ant_base_yoff, 8);
                setw(v.ant_yoff, 8);
            }
        }
    } else if (inp & sys.Input.left != 0) {
        ret = moveLeft(c, l, x, inp, ret);
    } else if (inp & sys.Input.right != 0) {
        ret = moveRight(c, r, x, inp, ret);
    } else if (inp & sys.Input.up != 0) {
        ret = moveUp(c, l, inp, ret);
    } else if (inp & sys.Input.down != 0) {
        ret = moveDown(c, x, y, ret);
    } else if (inp & sys.Input.fire != 0) {
        ret = fire(c, ret);
    } else {
        if (dir() == -0x14) {
            const u = m.cell(x, y -% 1);
            if (m.fg(u) == 5) {
                setAnim(6);
                ret = 6;
                setw(v.ant_dir, -0x14);
            } else if (m.fg(u) == 4) {
                setAnim(7);
                ret = 7;
                setw(v.ant_dir, -1);
            } else {
                setw(v.ant_dir, -1);
            }
        } else if (dir() == 0x14) {
            const d = m.cell(x, y +% 1);
            if (m.fg(d) == 5) {
                if (m.fg(c) == 4) {
                    setw(v.ant_dir, 0x14);
                } else {
                    setAnim(8);
                    ret = 8;
                    setw(v.ant_dir, 0x14);
                }
            } else if (m.fg(d) == 6 or (m.fg(d) == 4 and m.fg(c) == 5)) {
                setAnim(8);
                ret = 8;
                setw(v.ant_dir, 0x14);
            }
        }
    }

    // 0x45A7
    if (ret == 0x21) {
        var celebrate: i16 = 0;
        if (carry() == 0 and m.fg(c) != 5 and w(v.celebrated) == 0) {
            if (w(v.level_done) != 0) {
                celebrate = 0x3c;
            } else if (w(v.result) != 0) {
                celebrate = 0x3d;
            }
        }
        if (celebrate != 0) {
            setAnim(celebrate);
            ret = celebrate;
            setw(v.celebrated, 1);
        } else {
            m.incw(v.idle_count);
            ret = idle(c);
        }
    } else {
        setw(v.idle_count, 0);
    }
    if (carry() != 0 and anim() < 0xa) setAnim(anim() + 0xa);
    setw(v.fall_count, 0);
    return ret;
}

fn faceLeft(ret: i16) i16 {
    setw(v.ant_dir, -1);
    return ret;
}
fn faceRight(ret: i16) i16 {
    setw(v.ant_dir, 1);
    return ret;
}

fn moveLeft(c: u16, l: u16, x: i16, inp: u8, ret0: i16) i16 {
    var ret = ret0;
    if (x <= 0) return faceRight(ret);
    const a = anim();
    if (a == 0x26) {
        setw(v.down_latch, 1);
        if (w(v.pushes_left) == 0 or inp & sys.Input.fire == 0) return ret;
        snapshot.save();
        m.decw(v.pushes_left);
        return faceLeft(0x26);
    }
    if (a == 0x27) {
        setw(v.down_latch, 1);
        if (w(v.pushes_left) != 0 and inp & sys.Input.fire != 0) {
            snapshot.save();
            m.incw(v.ant_x);
            setAnim(0x26);
            ret = 0x26;
            if (!canPush(m.right(c), -1)) {
                setw(v.ant_frame, 9);
            } else {
                m.decw(v.pushes_left);
            }
            return faceLeft(ret);
        }
        if (w(v.pushes_left) == 0) return ret;
        if (!canPush(m.right(c), -1)) return ret;
        m.incw(v.ant_x);
        setAnim(0x26);
        return faceLeft(ret);
    }
    const f = m.fg(c);
    if (f == 8) return faceLeft(setRet(2));
    if (f == 0xb) return faceLeft(setRet(4));
    if (f == 5) return ret;
    if (m.fg(l) == 0 or m.fg(l) == 5) {
        if (carry() != 0) return faceLeft(setRet(0x1f));
        if (a == 0x3a) return faceLeft(setRet(0x2f));
        return faceLeft(setRet(0x3a));
    }
    if (m.fg(l) == 0xa) return faceLeft(setRet(2));
    if (m.fg(l) == 0xb) return faceLeft(setRet(4));
    if (carry() != 0 and (dir() == 0x14 or dir() == -0x14)) return faceLeft(setRet(0x1d));
    if (inp & sys.Input.up != 0 and canPush(c, -1)) return faceLeft(setRet(0x24));
    return faceLeft(setRet(0));
}

fn moveRight(c: u16, r: u16, x: i16, inp: u8, ret0: i16) i16 {
    var ret = ret0;
    if (x >= 0x13) return faceLeft(ret);
    const a = anim();
    if (a == 0x27) {
        setw(v.down_latch, 1);
        if (w(v.pushes_left) == 0 or inp & sys.Input.fire == 0) return ret;
        snapshot.save();
        m.decw(v.pushes_left);
        return faceRight(0x27);
    }
    if (a == 0x26) {
        setw(v.down_latch, 1);
        if (w(v.pushes_left) != 0 and inp & sys.Input.fire != 0) {
            snapshot.save();
            m.decw(v.ant_x);
            setAnim(0x27);
            ret = 0x27;
            if (!canPush(m.left(c), 1)) {
                setw(v.ant_frame, 9);
            } else {
                m.decw(v.pushes_left);
            }
            return faceRight(ret);
        }
        if (w(v.pushes_left) == 0) return ret;
        if (!canPush(m.left(c), 1)) return ret;
        m.decw(v.ant_x);
        setAnim(0x27);
        return faceRight(ret);
    }
    const f = m.fg(c);
    if (f == 8) return faceRight(setRet(5));
    if (f == 0xb) return faceRight(setRet(3));
    if (f == 5) return ret;
    if (m.fg(r) == 0 or m.fg(r) == 5) {
        if (carry() != 0) {
            setAnim(0xb);
            return faceRight(0x20);
        }
        if (a == 0x3b) return faceRight(setRet(0x2e));
        return faceRight(setRet(0x3b));
    }
    if (m.fg(r) == 8) return faceRight(setRet(5));
    if (m.fg(r) == 0xd) return faceRight(setRet(3));
    if (carry() != 0 and (dir() == 0x14 or dir() == -0x14)) return faceRight(setRet(0x1c));
    if (inp & sys.Input.up != 0 and canPush(c, 1)) return faceRight(setRet(0x25));
    return faceRight(setRet(1));
}

fn setRet(a: i16) i16 {
    setAnim(a);
    return a;
}

fn moveUp(c: u16, l: u16, inp: u8, ret0: i16) i16 {
    _ = inp;
    var ret = ret0;
    const u = m.up(c);
    defer setw(v.up_latch, 1);
    if (m.fg(u) == 0x17 and !(m.dom(c) > 0 and m.st(c) <= 8) and !(m.dom(l) > 0 and m.st(l) > 8)) {
        if (dir() == -1) {
            setAnim(0x38);
            m.decw(v.ant_x);
            return 0x38;
        }
        return setRet(0x39);
    }
    if (m.fg(c) == 6) {
        if (carry() != 0) {
            ret = setRet(if (dir() == -1) 0x1b else 0x1a);
        } else ret = setRet(6);
        setw(v.ant_dir, -0x14);
        return ret;
    }
    if (m.fg(u) == 5) {
        ret = setRet(6);
        setw(v.ant_dir, -0x14);
        return ret;
    }
    if (m.fg(u) == 4) {
        ret = setRet(7);
        setw(v.ant_dir, -0x14);
        return ret;
    }
    const a = anim();
    if (a == 0x26 or a == 0x27) return 0x42;
    if (carry() != 0) return 0x21;
    if (dir() == -1 and canPush(c, -1)) return setRet(0x24);
    if (dir() == 1 and canPush(c, 1)) return setRet(0x25);
    if (w(v.up_latch) != 0) return ret;
    if (canPush(c, -1)) return setRet(0x24);
    if (canPush(c, 1)) return setRet(0x25);
    return ret;
}

fn moveDown(c: u16, x: i16, y: i16, ret0: i16) i16 {
    const ret = ret0;
    const below = m.cell(x, y +% 1);
    const a = anim();
    if (a == 0x26 or a == 0x27) {
        setw(v.ant_frame, 9);
        setw(v.down_latch, 1);
        return a;
    }
    if (m.fg(c) == 4) {
        if (carry() != 0) return climbDown(if (dir() == -1) 0x1b else 0x1a);
        if (w(v.down_latch) != 0) return ret;
        return climbDown(9);
    }
    if (m.fg(below) == 5) return climbDown(8);
    if (m.fg(below) == 6) return climbDown(8);
    if (m.fg(below) == 4 and m.fg(c) == 5) return climbDown(8);
    return ret;
}

fn climbDown(a: i16) i16 {
    setAnim(a);
    setw(v.ant_dir, 0x14);
    return a;
}

fn fire(c: u16, ret: i16) i16 {
    const a = anim();
    if (a == 0x27 or a == 0x26) return ret;
    if (carry() == 0 and m.dom(c) > 0 and m.st(c) == 8 and
        !(m.dom(c) == 0xa and m.ub(c + 7) == 0x60) and m.fg(c) != 5)
    {
        if (m.dom(c) == 9) return setRet(0x3e);
        pickUp(c);
        const r = setRet(if (dir() == -1) 0x16 else 0x17);
        setb(c + 3, 0);
        return r;
    }
    if (carry() == 0) return ret;
    if (canPlace(c, 0)) {
        var r: i16 = undefined;
        if (dir() == -1) {
            m.incw(v.ant_x);
            r = setRet(0x18);
        } else {
            m.decw(v.ant_x);
            r = setRet(0x19);
        }
        setw(v.ant_frame, 4);
        return r;
    }
    if (canPlace(c, dir())) {
        if (dir() == -1) return setRet(0x18);
        if (dir() == 1) return setRet(0x19);
    }
    return ret;
}

// ------------------------------------------------------------------ handlers
// The original drives the ant through a table of 67 handler routines
// (DS:0x29E). Each returns the next handler index; 0x42 means "decide".

fn stepY(delta: i16) void {
    setw(v.ant_y, w(v.ant_y) +% delta);
}
fn stepX(delta: i16) void {
    setw(v.ant_x, w(v.ant_x) +% delta);
}
fn fallOneRow() void {
    setAnim(0x30);
    const ny = w(v.ant_y) +% 1;
    setw(v.ant_y, if (ny > 0xd) 0xd else ny);
}
/// Steps up/down a slope tile; `climb` true when the walk goes uphill.
fn slopeEnd(climb: bool) void {
    if (climb) {
        if (w(v.ant_yoff) == 0) {
            setw(v.ant_base_yoff, 8);
            setw(v.ant_yoff, 8);
            stepY(-1);
        } else {
            setw(v.ant_base_yoff, 0);
            setw(v.ant_yoff, 0);
        }
    } else {
        if (w(v.ant_yoff) == 0) {
            setw(v.ant_base_yoff, 8);
            setw(v.ant_yoff, 8);
        } else {
            stepY(1);
            setw(v.ant_base_yoff, 0);
            setw(v.ant_yoff, 0);
        }
    }
}
fn frameYoff() void {
    const frames = m.uw(v.anim_tab +% @as(u16, @bitCast(anim())) *% 2);
    const fr: u16 = @bitCast(w(v.ant_frame));
    setw(v.ant_yoff, w(frames +% fr *% 10 +% 8) +% w(v.ant_base_yoff));
}

/// 0x4ACE / 0x4B84: the push animation; on frame 1 the domino is shoved.
fn pushAnim(d: i16) i16 {
    const pend: u16 = 0x28a;
    const next_anim: u16 = 0x622c;
    if (w(v.ant_frame) == 1 and !dominoes.push(w(v.ant_x) +% d, w(v.ant_y), d) and w(pend) == 0) {
        const t = m.dom(m.off(m.cell(w(v.ant_x), w(v.ant_y)), @as(i32, d) * 8));
        const base: i16 = if (d < 0) 0x28 else 0x29;
        switch (t) {
            2 => {
                setw(pend, 5);
                setw(next_anim, base);
            },
            4 => setw(v.ant_frame, 9),
            5 => {
                setw(pend, 5);
                setw(next_anim, base + 4);
            },
            0xa => {
                setw(pend, 2);
                setw(next_anim, base + 2);
            },
            else => {},
        }
    }
    if (w(pend) != 0) {
        m.decw(pend);
        if (w(pend) == 0) setAnim(w(next_anim));
        return anim();
    }
    if (animStep(0)) {
        stepX(d);
        setAnim(0x21);
        return 0x42;
    }
    return anim();
}

/// 0x5873: runs one ant handler, returning the next state.
pub fn runHandler(state: i16) i16 {
    const carrying = carry() != 0;
    switch (state) {
        0, 10 => if (animStep(0)) {
            stepX(-1);
            return 0x42;
        },
        1, 11 => if (animStep(0)) {
            stepX(1);
            return 0x42;
        },
        2, 12 => if (animStep(0)) {
            setAnim(if (carrying) 0x14 else 0);
            stepX(-1);
            slopeEnd(true);
            return 0x42;
        },
        3, 13 => if (animStep(0)) {
            setAnim(if (carrying) 0x15 else 1);
            stepX(1);
            slopeEnd(true);
            return 0x42;
        },
        4, 14 => if (animStep(0)) {
            setAnim(if (carrying) 0x14 else 0);
            stepX(-1);
            slopeEnd(false);
            return 0x42;
        },
        5, 15 => if (animStep(0)) {
            setAnim(if (carrying) 0x15 else 1);
            stepX(1);
            slopeEnd(false);
            return 0x42;
        },
        6, 16 => if (animStep(0)) {
            stepY(-1);
            return 0x42;
        },
        7, 17 => if (animStep(0)) {
            setAnim(if (carrying) 0x13 else 9);
            stepY(-1);
            return 0x42;
        },
        8, 9, 18, 19 => if (animStep(0)) {
            stepY(1);
            return 0x42;
        },
        20, 21, 33, 50 => return 0x42,
        22, 23 => {
            if (w(v.ant_frame) == 3) sys.sound(0xd);
            if (animStep(0)) {
                setAnim(if (state == 22) 0xa else 0xb);
                return 0x42;
            }
        },
        24, 25 => if (animStep(0)) {
            if (state == 24) {
                stepX(-1);
                setAnim(0);
            } else {
                stepX(1);
                setAnim(1);
            }
            putDown(w(v.ant_x), w(v.ant_y));
            return 0x42;
        },
        26, 27 => if (animStep(0)) {
            if (dir() == -0x14) {
                setAnim(0x10);
                return 0x10;
            }
            setAnim(0x13);
            return 0x13;
        },
        28 => if (animStep(0)) setAnim(0xb),
        29 => if (animStep(0)) setAnim(0xa),
        30 => {
            if (animStep(0)) {
                fallOneRow();
                m.incw(v.fall_count);
                return 0x42;
            }
            if (w(v.ant_frame) == 4) {
                putDown(w(v.ant_x) +% 1, w(v.ant_y));
                dominoes.nudge(w(v.ant_x) +% 1, w(v.ant_y), 1);
            } else if (w(v.ant_frame) == 6) stepX(1);
        },
        31 => {
            if (animStep(0)) {
                fallOneRow();
                m.incw(v.fall_count);
                return 0x42;
            }
            if (w(v.ant_frame) == 4) {
                stepX(-1);
            } else if (w(v.ant_frame) == 8) {
                putDown(w(v.ant_x), w(v.ant_y));
                dominoes.nudge(w(v.ant_x), w(v.ant_y), -1);
            }
        },
        32 => {
            if (animStep(0)) {
                setAnim(0x1e);
                return 0x1e;
            }
            return 0x20;
        },
        34, 35 => if (animStep(3)) return 0x42,
        36, 37 => if (animStep(0)) {
            setAnim(if (state == 36) 0x26 else 0x27);
            frameYoff();
            return 0x42;
        },
        38 => return pushAnim(-1),
        39 => return pushAnim(1),
        40, 42 => if (animStep(5)) {
            setw(v.ant_frame, 9);
            setAnim(0x26);
        },
        41, 43 => if (animStep(5)) {
            setw(v.ant_frame, 9);
            setAnim(0x27);
        },
        44 => if (animStep(5) or dominoes.push(w(v.ant_x) -% 1, w(v.ant_y), -1)) {
            setw(v.ant_frame, 9);
            setAnim(0x26);
        },
        45 => if (animStep(5) or dominoes.push(w(v.ant_x) +% 1, w(v.ant_y), -1)) {
            setw(v.ant_frame, 9);
            setAnim(0x27);
        },
        46, 47 => if (animStep(0)) {
            stepX(if (state == 46) 1 else -1);
            fallOneRow();
            m.incw(v.fall_count);
            return 0x42;
        },
        48 => {
            if (w(v.ant_frame) == 1 and w(v.fall_count) == 2) sys.sound(0xb);
            if (animStep(0)) {
                if (w(v.fall_count) == 1 and carry() != 0) {
                    putDown(w(v.ant_x), w(v.ant_y));
                    dominoes.nudge(w(v.ant_x), w(v.ant_y), 1);
                }
                fallOneRow();
                return 0x42;
            }
        },
        49 => if (animStep(3)) setAnim(0x32),
        51 => {
            if (w(v.ant_frame) == 3) sys.sound(0xc);
            if (animStep(0)) {
                setAnim(0x21);
                return 0x42;
            }
        },
        52 => if (animStep(0)) setAnim(0x41),
        53, 65 => {
            if (w(v.ant_frame) == 3) sys.sound(0xc);
            if (animStep(2)) {
                setw(v.ant_frame, 0xc);
                setw(v.result, 0x11);
            }
        },
        54 => {
            if (m.fg(m.cell(b(v.door_in_x), b(v.door_in_y))) != 0x17) return anim();
            if (w(v.ant_frame) == 0) {
                setw(v.ant_x, b(v.door_in_x));
                setw(v.ant_y, @as(i16, b(v.door_in_y)) +% 1);
                frameYoff();
            }
            if (animStep(0)) setAnim(0x37);
        },
        55 => if (animStep(0)) {
            setAnim(0x21);
            setw(v.door_in_open, 0);
            return 0x42;
        },
        56 => if (animStep(0)) {
            setw(v.ant_x, -1);
            setw(v.ant_y, -1);
            sys.sound(0x14);
            if (w(v.trigger_fallen) != 0) setw(v.door_out_open, 0);
        },
        57 => if (animStep(0)) {
            setAnim(0x38);
            stepX(-1);
        },
        58, 59 => if (animStep(0)) return 0x42,
        60, 61 => {
            if (w(v.ant_frame) == 1) sys.sound(if (state == 60) 0x13 else 0xf);
            if (animStep(3)) return 0x42;
        },
        62 => if (animStep(3)) return 0x42,
        64 => if (animStep(2)) setw(v.result, 0x11),
        63, 66 => return decide(),
        else => return 0x42,
    }
    return anim();
}

/// 0x4694: place the ant behind the entrance door at level start.
pub fn init() void {
    setw(v.ant_state, 0x36);
    setw(v.ant_anim, 0x36);
    const dx: i16 = b(v.door_in_x);
    const dy: i16 = b(v.door_in_y);
    setb(m.cell(dx, dy) + 2, 0x14);
    m.ds[m.off(v.bgdirty, @as(i32, dy) * 20 + dx)] = 1;
    setw(v.ant_x, -1);
    setw(v.ant_y, -1);
    setw(v.ant_yoff, 0);
    setw(v.ant_frame, 0);
    setb(v.carry, 0);
    setw(v.carry_cell, 0);
    setw(v.fall_count, 0);
    setw(v.idle_count, 0);
    setw(v.ant_base_yoff, 0);
    setw(v.ant_dir, 1);
    setw(v.v28a, 0);
    setb(v.v29b, 0);
    setw(v.door_in_open, 1);
    setw(v.door_out_open, 0);
    setw(v.trigger_fallen, 0);
    setw(v.exit_checked, 0);
    setw(v.down_latch, 0);
    setw(v.up_latch, 0);
    setw(v.level_done, 0);
    setw(v.celebrated, 0);
    setw(v.demo_pos, 0);
    sys.sound(0x10);
}

/// 0x57F6 (ant part): run the ant state machine for one tick.
pub fn tick() void {
    var s = w(v.ant_state);
    if (s == 0x42) {
        s = runHandler(0x42);
        setw(v.ant_state, s);
        if (s == 0x42) return;
    }
    setw(v.ant_state, runHandler(s));
}
