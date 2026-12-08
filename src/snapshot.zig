//! The game saves the level state right before the ant's push so a failed
//! attempt can be retried from that moment (0x36EA save / 0x378E restore).
const m = @import("mem.zig");
const v = @import("vars.zig");

var grid: [0x820]u8 = undefined;
var antv: [10]u8 = undefined;
var clock: [3]u8 = undefined;
var saved: [7]i16 = @splat(0);
pub var valid = false;

const saved_vars = [_]u16{ v.door_in_open, v.door_out_open, v.trigger_fallen, v.exit_checked, v.ant_base_yoff, v.level_done, v.result };

pub fn save() void {
    @memcpy(&grid, m.ds[m.GRID..][0..0x820]);
    @memcpy(&antv, m.ds[v.ant_anim..][0..10]);
    @memcpy(&clock, m.ds[v.clk_min..][0..3]);
    for (saved_vars, 0..) |a, i| saved[i] = m.w(a);
    valid = true;
}

pub fn restore() void {
    if (!valid) return;
    m.setb(v.clk_run, 0);
    @memcpy(m.ds[m.GRID..][0..0x820], &grid);
    @memcpy(m.ds[v.ant_anim..][0..10], &antv);
    @memcpy(m.ds[v.clk_min..][0..3], &clock);
    m.setw(v.pushes_left, 1);
    m.setb(v.carry, 0);
    m.setw(v.ant_dir, 1);
    m.setb(v.v29b, 0);
    m.setw(v.down_latch, 0);
    m.setw(v.up_latch, 0);
    m.setw(v.fall_count, 0);
    m.setw(v.idle_count, 0);
    m.setw(v.v28a, 0);
    for (saved_vars, 0..) |a, i| m.setw(a, saved[i]);
    const ix: i16 = m.b(v.door_in_x);
    const iy: i16 = m.b(v.door_in_y);
    m.setb(m.cell(ix, iy) + 2, if (m.w(v.door_in_open) != 0) 0x17 else 0x14);
    const ox: i16 = m.b(v.door_out_x);
    const oy: i16 = m.b(v.door_out_y);
    m.setb(m.cell(ox, oy) + 2, if (m.w(v.door_out_open) != 0) 0x17 else 0x14);
    if (m.w(v.level_done) == 0 and m.w(v.result) == 0) m.setw(v.celebrated, 0);
    m.setw(v.ant_anim, 0x21);
    m.setw(v.ant_state, 0x42);
    m.setw(v.ant_frame, 0);
    m.setw(v.ant_yoff, 0);
    // 0x1B0E: force the clock display to redraw and restart it.
    m.setb(0x61de, 0xff);
    m.setb(0x346c, 0xff);
    m.setb(0x634e, 0xff);
    m.setb(0x359a, 0xff);
    m.setb(0x28c0, 0);
    m.setb(0x33c0, 0);
    m.setb(v.clk_run, 1);
}
