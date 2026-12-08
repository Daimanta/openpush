//! Window, keyboard and display through SDL2.
//!
//! By default SDL2 is loaded when the game starts (libSDL2-2.0.so.0 on
//! Linux, SDL2.dll on Windows), so building needs nothing but Zig: no SDL
//! headers or import libraries. With -Dsdl2-dynamic / -Dsdl2-static the
//! same functions are instead resolved by the linker. Only the few SDL
//! functions used here are declared.
const std = @import("std");
const builtin = @import("builtin");
const common = @import("common.zig");
const build_options = @import("build_options");
const Key = common.Key;

const Window = opaque {};
const Renderer = opaque {};
const Texture = opaque {};
const Rect = extern struct { x: c_int, y: c_int, w: c_int, h: c_int };
/// SDL_Event is a 56-byte union; only the fields used below are read.
const Event = extern struct { data: [56]u8 align(8) };

const Fns = struct {
    SDL_Init: *const fn (u32) callconv(.c) c_int,
    SDL_Quit: *const fn () callconv(.c) void,
    SDL_GetError: *const fn () callconv(.c) [*:0]const u8,
    SDL_SetHint: *const fn ([*:0]const u8, [*:0]const u8) callconv(.c) c_int,
    SDL_CreateWindow: *const fn ([*:0]const u8, c_int, c_int, c_int, c_int, u32) callconv(.c) ?*Window,
    SDL_DestroyWindow: *const fn (*Window) callconv(.c) void,
    SDL_SetWindowFullscreen: *const fn (*Window, u32) callconv(.c) c_int,
    SDL_GetWindowFlags: *const fn (*Window) callconv(.c) u32,
    SDL_CreateRenderer: *const fn (*Window, c_int, u32) callconv(.c) ?*Renderer,
    SDL_RenderSetLogicalSize: *const fn (*Renderer, c_int, c_int) callconv(.c) c_int,
    SDL_CreateTexture: *const fn (*Renderer, u32, c_int, c_int, c_int) callconv(.c) ?*Texture,
    SDL_UpdateTexture: *const fn (*Texture, ?*const Rect, *const anyopaque, c_int) callconv(.c) c_int,
    SDL_SetRenderDrawColor: *const fn (*Renderer, u8, u8, u8, u8) callconv(.c) c_int,
    SDL_RenderClear: *const fn (*Renderer) callconv(.c) c_int,
    SDL_RenderCopy: *const fn (*Renderer, *Texture, ?*const Rect, ?*const Rect) callconv(.c) c_int,
    SDL_RenderPresent: *const fn (*Renderer) callconv(.c) void,
    SDL_PollEvent: *const fn (*Event) callconv(.c) c_int,
    SDL_ShowCursor: *const fn (c_int) callconv(.c) c_int,
    SDL_ShowSimpleMessageBox: *const fn (u32, [*:0]const u8, [*:0]const u8, ?*Window) callconv(.c) c_int,
    SDL_InitSubSystem: *const fn (u32) callconv(.c) c_int,
    SDL_OpenAudioDevice: *const fn (?[*:0]const u8, c_int, *const AudioSpec, ?*AudioSpec, c_int) callconv(.c) u32,
    SDL_CloseAudioDevice: *const fn (u32) callconv(.c) void,
    SDL_PauseAudioDevice: *const fn (u32, c_int) callconv(.c) void,
    SDL_QueueAudio: *const fn (u32, *const anyopaque, u32) callconv(.c) c_int,
    SDL_GetQueuedAudioSize: *const fn (u32) callconv(.c) u32,
};

const AudioSpec = extern struct {
    freq: c_int,
    format: u16,
    channels: u8,
    silence: u8,
    samples: u16,
    padding: u16,
    size: u32,
    callback: ?*const anyopaque,
    userdata: ?*anyopaque,
};
const SDL_INIT_AUDIO = 0x10;
const AUDIO_S16SYS = 0x8010;

const SDL_INIT_VIDEO = 0x20;
const SDL_WINDOWPOS_CENTERED = 0x2FFF0000;
const SDL_WINDOW_RESIZABLE = 0x20;
const SDL_WINDOW_FULLSCREEN_DESKTOP = 0x1001;
const SDL_PIXELFORMAT_ARGB8888 = 0x16362004;
const SDL_TEXTUREACCESS_STREAMING = 1;
const SDL_QUIT = 0x100;
const SDL_WINDOWEVENT = 0x200;
const SDL_KEYDOWN = 0x300;
const SDL_KEYUP = 0x301;
const SDL_WINDOWEVENT_FOCUS_LOST = 13;

const lib_names: []const [:0]const u8 = switch (builtin.os.tag) {
    .windows => &.{"SDL2.dll"},
    // Homebrew's folders are not searched by default
    .macos => &.{ "libSDL2-2.0.0.dylib", "libSDL2.dylib", "/opt/homebrew/lib/libSDL2-2.0.0.dylib", "/usr/local/lib/libSDL2-2.0.0.dylib" },
    else => &.{ "libSDL2-2.0.so.0", "libSDL2.so" },
};

/// Minimal shared-library loading (std.DynLib has no Windows support).
const Lib = struct {
    handle: *anyopaque,

    extern "kernel32" fn LoadLibraryA([*:0]const u8) callconv(.winapi) ?*anyopaque;
    extern "kernel32" fn GetProcAddress(*anyopaque, [*:0]const u8) callconv(.winapi) ?*anyopaque;
    extern "kernel32" fn FreeLibrary(*anyopaque) callconv(.winapi) c_int;

    fn open(name: [:0]const u8) ?Lib {
        const h = if (builtin.os.tag == .windows)
            LoadLibraryA(name)
        else
            std.c.dlopen(name, .{ .LAZY = true });
        return if (h) |p| .{ .handle = p } else null;
    }
    fn sym(self: Lib, name: [:0]const u8) ?*anyopaque {
        return if (builtin.os.tag == .windows) GetProcAddress(self.handle, name) else std.c.dlsym(self.handle, name);
    }
    fn close(self: Lib) void {
        if (builtin.os.tag == .windows) _ = FreeLibrary(self.handle) else _ = std.c.dlclose(self.handle);
    }
};

var lib: ?Lib = null;
var f: Fns = undefined;
var window: *Window = undefined;
var renderer: *Renderer = undefined;
var texture: *Texture = undefined;
var pixels: [320 * 200]u32 = undefined;

var linked_ready = false;

fn load() error{ SdlNotFound, SdlTooOld }!void {
    if (build_options.sdl_linked) {
        // resolved by the linker (-Dsdl2-dynamic / -Dsdl2-static)
        if (linked_ready) return;
        inline for (@typeInfo(Fns).@"struct".field_names) |fname| {
            @field(f, fname) = @extern(@FieldType(Fns, fname), .{ .name = fname });
        }
        linked_ready = true;
        return;
    }
    if (lib != null) return;
    for (lib_names) |name| {
        const l = Lib.open(name) orelse continue;
        inline for (@typeInfo(Fns).@"struct".field_names) |fname| {
            const p = l.sym(fname) orelse {
                l.close();
                return error.SdlTooOld;
            };
            @field(f, fname) = @ptrCast(@alignCast(p));
        }
        lib = l;
        return;
    }
    return error.SdlNotFound;
}

pub fn init(allocator: std.mem.Allocator, title: [:0]const u8, scale: usize) !void {
    _ = allocator;
    try load();
    if (f.SDL_Init(SDL_INIT_VIDEO) != 0) return error.SdlInitFailed;
    errdefer f.SDL_Quit();
    // sharp pixels when scaling up
    _ = f.SDL_SetHint("SDL_RENDER_SCALE_QUALITY", "0");
    const w: c_int = @intCast(320 * scale);
    const h: c_int = @intCast(240 * scale);
    window = f.SDL_CreateWindow(title, SDL_WINDOWPOS_CENTERED, SDL_WINDOWPOS_CENTERED, w, h, SDL_WINDOW_RESIZABLE) orelse return error.SdlWindowFailed;
    renderer = f.SDL_CreateRenderer(window, -1, 0) orelse return error.SdlRendererFailed;
    // The game draws 320x200; DOS monitors showed it as 4:3, so present it
    // as 320x240 and let SDL letterbox it inside the window.
    _ = f.SDL_RenderSetLogicalSize(renderer, 320, 240);
    texture = f.SDL_CreateTexture(renderer, SDL_PIXELFORMAT_ARGB8888, SDL_TEXTUREACCESS_STREAMING, 320, 200) orelse return error.SdlTextureFailed;
    _ = f.SDL_ShowCursor(0);
}

fn mapKey(sym: i32) struct { Key, u8 } {
    return switch (sym) {
        0x40000052 => .{ .up, 0 },
        0x40000051 => .{ .down, 0 },
        0x40000050 => .{ .left, 0 },
        0x4000004F => .{ .right, 0 },
        ' ', 0x400000E0, 0x400000E4 => .{ .fire, ' ' },
        0x1b => .{ .escape, 0 },
        0x0d, 0x40000058 => .{ .enter, 0 },
        0x08 => .{ .backspace, 0 },
        0x40000048 => .{ .pause, 0 },
        0x4000003A => .{ .f1, 0 },
        0x4000003B => .{ .f2, 0 },
        0x4000003C => .{ .f3, 0 },
        0x4000003D => .{ .f4, 0 },
        0x40000043 => .{ .f10, 0 },
        0x40000044 => .{ .fullscreen, 0 },
        '0'...'9' => .{ .char, @intCast(sym) },
        'a'...'z' => .{ .char, @intCast(sym - 32) },
        else => .{ .none, 0 },
    };
}

fn toggleFullscreen() void {
    const full = f.SDL_GetWindowFlags(window) & SDL_WINDOW_FULLSCREEN_DESKTOP == SDL_WINDOW_FULLSCREEN_DESKTOP;
    _ = f.SDL_SetWindowFullscreen(window, if (full) 0 else SDL_WINDOW_FULLSCREEN_DESKTOP);
}

pub fn poll() void {
    var ev: Event = undefined;
    while (f.SDL_PollEvent(&ev) != 0) {
        const d = &ev.data;
        const typ = std.mem.readInt(u32, d[0..4], .little);
        switch (typ) {
            SDL_QUIT => common.quit_requested = true,
            SDL_KEYDOWN, SDL_KEYUP => {
                const repeat = d[13] != 0;
                const sym = std.mem.readInt(i32, d[20..24], .little);
                const mods = std.mem.readInt(u16, d[24..26], .little);
                const k = mapKey(sym);
                if (typ == SDL_KEYUP) {
                    common.release(k[0]);
                    continue;
                }
                // Alt+Enter or F11: full screen
                if (k[0] == .fullscreen or (k[0] == .enter and mods & 0x0300 != 0)) {
                    if (!repeat) toggleFullscreen();
                    continue;
                }
                if (k[0] == .none) continue;
                // auto-repeat only matters for moving through menus
                if (!repeat or k[0] == .up or k[0] == .down) common.press(k[0], k[1]);
            },
            SDL_WINDOWEVENT => if (d[12] == SDL_WINDOWEVENT_FOCUS_LOST) @memset(&common.held, false),
            else => {},
        }
    }
}

pub fn present(fb: []const u8, pal: *const [256][3]u8) void {
    var lut: [256]u32 = undefined;
    for (pal, 0..) |c, i| lut[i] = 0xff000000 | (@as(u32, c[0]) << 16) | (@as(u32, c[1]) << 8) | c[2];
    for (fb, &pixels) |p, *o| o.* = lut[p];
    _ = f.SDL_UpdateTexture(texture, null, &pixels, 320 * 4);
    _ = f.SDL_SetRenderDrawColor(renderer, 0, 0, 0, 255);
    _ = f.SDL_RenderClear(renderer);
    const dst = Rect{ .x = 0, .y = 0, .w = 320, .h = 240 };
    _ = f.SDL_RenderCopy(renderer, texture, null, &dst);
    f.SDL_RenderPresent(renderer);
}

var audio_dev: u32 = 0;

/// Opens a mono 16-bit output at `rate` Hz. Returns false if there is no
/// sound device; the game then runs silently.
pub fn openAudio(rate: u32) bool {
    if (f.SDL_InitSubSystem(SDL_INIT_AUDIO) != 0) return false;
    const want = AudioSpec{ .freq = @intCast(rate), .format = AUDIO_S16SYS, .channels = 1, .silence = 0, .samples = 1024, .padding = 0, .size = 0, .callback = null, .userdata = null };
    audio_dev = f.SDL_OpenAudioDevice(null, 0, &want, null, 0);
    if (audio_dev == 0) return false;
    f.SDL_PauseAudioDevice(audio_dev, 0);
    return true;
}

/// Samples waiting to be played.
pub fn audioQueued() usize {
    if (audio_dev == 0) return 0;
    return f.SDL_GetQueuedAudioSize(audio_dev) / 2;
}

pub fn queueAudio(samples: []const i16) void {
    if (audio_dev == 0) return;
    _ = f.SDL_QueueAudio(audio_dev, samples.ptr, @intCast(samples.len * 2));
}

pub fn deinit() void {
    if (audio_dev != 0) f.SDL_CloseAudioDevice(audio_dev);
    f.SDL_DestroyWindow(window);
    f.SDL_Quit();
}

extern "user32" fn MessageBoxA(?*anyopaque, [*:0]const u8, [*:0]const u8, c_uint) callconv(.winapi) c_int;

/// Shows an error to the user: an SDL message box if SDL could be loaded,
/// otherwise a Windows message box or standard error.
pub fn showError(msg: []const u8) void {
    var buf: [600:0]u8 = undefined;
    const n = @min(msg.len, buf.len);
    @memcpy(buf[0..n], msg[0..n]);
    buf[n] = 0;
    const z = buf[0..n :0];
    const have_sdl = blk: {
        load() catch break :blk false;
        break :blk true;
    };
    if (have_sdl) {
        if (f.SDL_ShowSimpleMessageBox(0x10, "OpenPush", z, null) == 0) return;
    }
    if (builtin.os.tag == .windows) {
        _ = MessageBoxA(null, z, "OpenPush", 0x10);
    } else {
        std.debug.print("{s}\n", .{msg});
    }
}
