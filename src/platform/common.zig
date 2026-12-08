//! Platform-independent part of the window/input layer.
const std = @import("std");

pub const Key = enum(u8) {
    none,
    up,
    down,
    left,
    right,
    fire,
    escape,
    enter,
    backspace,
    pause,
    f1,
    f2,
    f3,
    f4,
    f10,
    fullscreen,
    char, // printable character in `Event.ch`
};

pub const Event = struct {
    key: Key,
    ch: u8 = 0,
};

/// Keys currently held (indexed by Key).
pub var held: [@typeInfo(Key).@"enum".field_names.len]bool = @splat(false);
/// Key presses since the last frame (for menus / text input).
pub var queue: [32]Event = undefined;
pub var queue_len: usize = 0;
pub var quit_requested = false;

pub fn press(k: Key, ch: u8) void {
    held[@intFromEnum(k)] = true;
    if (queue_len < queue.len) {
        queue[queue_len] = .{ .key = k, .ch = ch };
        queue_len += 1;
    }
}
pub fn release(k: Key) void {
    held[@intFromEnum(k)] = false;
}
pub fn isHeld(k: Key) bool {
    return held[@intFromEnum(k)];
}
