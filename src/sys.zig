//! Small interface between the game logic and the platform layer.
pub const Input = struct {
    pub const up: u8 = 1;
    pub const down: u8 = 2;
    pub const left: u8 = 4;
    pub const right: u8 = 8;
    pub const fire: u8 = 0x80;
};

/// Current joystick-style input bits (set by the platform layer each frame).
pub var input_bits: u8 = 0;

/// Sound effects requested this frame (original routine 0xA6FE).
pub var sfx_queue: [16]i16 = undefined;
pub var sfx_count: usize = 0;

pub fn sound(n: i16) void {
    if (sfx_count < sfx_queue.len) {
        sfx_queue[sfx_count] = n;
        sfx_count += 1;
    }
}
