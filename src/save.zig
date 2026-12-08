//! Progress kept between sessions: the level reached in the unfinished
//! game, its snack packets and tokens, and the language and sound
//! settings. Stored as a small text file in the user's data folder:
//!   Windows: %APPDATA%\OpenPush\openpush.sav
//!   others:  $XDG_DATA_HOME/openpush/openpush.sav
//!            (default ~/.local/share/openpush/openpush.sav)
//! A save from before the rename (Pushover/pushover.sav in the same
//! places) is read when there is no new one yet.
const std = @import("std");
const builtin = @import("builtin");
const Io = std.Io;

pub const State = struct {
    level: usize = 1,
    packets: u16 = 0,
    tokens: u32 = 0,
    best: usize = 1, // furthest level reached in any game
    language: usize = 0,
    sound: u2 = 0,
};

var io: Io = undefined;
var dir_path: ?[]const u8 = null;
var old_dir_path: ?[]const u8 = null;
const file_name = "openpush.sav";
const old_file_name = "pushover.sav";

/// Works out where the file lives. Without a usable folder nothing is
/// saved and the game simply starts afresh each time.
pub fn init(the_io: Io, arena: std.mem.Allocator, env: *const std.process.Environ.Map) void {
    io = the_io;
    if (env.get("OPENPUSH_SAVE_DIR")) |d| {
        dir_path = d;
        return;
    }
    dir_path = dataDir(arena, env, "OpenPush", "openpush");
    old_dir_path = dataDir(arena, env, "Pushover", "pushover");
}

fn dataDir(arena: std.mem.Allocator, env: *const std.process.Environ.Map, win_name: []const u8, name: []const u8) ?[]const u8 {
    if (builtin.os.tag == .windows) {
        const a = env.get("APPDATA") orelse return null;
        return std.fs.path.join(arena, &.{ a, win_name }) catch null;
    }
    if (env.get("XDG_DATA_HOME")) |x| {
        if (x.len != 0) return std.fs.path.join(arena, &.{ x, name }) catch null;
    }
    const h = env.get("HOME") orelse return null;
    return std.fs.path.join(arena, &.{ h, ".local", "share", name }) catch null;
}

fn readFrom(d: []const u8, name: []const u8, buf: []u8) ?[]const u8 {
    var dir = Io.Dir.cwd().openDir(io, d, .{}) catch return null;
    defer dir.close(io);
    return dir.readFile(io, name, buf) catch null;
}

pub fn load() State {
    var s: State = .{};
    var buf: [128]u8 = undefined;
    const text = blk: {
        if (dir_path) |d| {
            if (readFrom(d, file_name, &buf)) |t| break :blk t;
        }
        if (old_dir_path) |d| {
            if (readFrom(d, old_file_name, &buf)) |t| break :blk t;
        }
        return s;
    };
    var it = std.mem.tokenizeAny(u8, text, "\r\n");
    while (it.next()) |line| {
        const eq = std.mem.indexOfScalar(u8, line, '=') orelse continue;
        const key = line[0..eq];
        const val = std.fmt.parseInt(u32, line[eq + 1 ..], 0) catch continue;
        if (std.mem.eql(u8, key, "level")) {
            if (val >= 1 and val <= 100) s.level = val;
        } else if (std.mem.eql(u8, key, "packets")) {
            s.packets = @truncate(val & 0x1ff);
        } else if (std.mem.eql(u8, key, "best")) {
            if (val >= 1 and val <= 100) s.best = val;
        } else if (std.mem.eql(u8, key, "tokens")) {
            s.tokens = @min(val, 99);
        } else if (std.mem.eql(u8, key, "language")) {
            if (val < 4) s.language = val;
        } else if (std.mem.eql(u8, key, "sound")) {
            if (val < 3) s.sound = @intCast(val);
        }
    }
    return s;
}

/// Writes the file (through a temporary file, so a crash never leaves a
/// half-written one). Errors are ignored: saving is a convenience.
pub fn store(s: State) void {
    const d = dir_path orelse return;
    Io.Dir.cwd().createDirPath(io, d) catch return;
    var dir = Io.Dir.cwd().openDir(io, d, .{}) catch return;
    defer dir.close(io);
    var buf: [128]u8 = undefined;
    const text = std.fmt.bufPrint(&buf, "level={d}\npackets=0x{x:0>3}\ntokens={d}\nbest={d}\nlanguage={d}\nsound={d}\n", .{ s.level, s.packets, s.tokens, s.best, s.language, s.sound }) catch return;
    dir.writeFile(io, .{ .sub_path = file_name ++ ".tmp", .data = text }) catch return;
    dir.rename(file_name ++ ".tmp", dir, file_name, io) catch return;
}
