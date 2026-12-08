//! Window, input and display for the host OS (via SDL2).
pub const common = @import("platform/common.zig");
pub const backend = @import("platform/sdl.zig");
pub const Key = common.Key;
pub const Event = common.Event;
