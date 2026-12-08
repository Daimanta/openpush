//! Entry point of `zig build check`. Zig analyses only code that is reachable from main,
//! so this file references every public declaration of every source file to get unused
//! functions type-checked as well.
const modules = .{
    @import("main.zig"),           @import("ant.zig"),             @import("assets.zig"),
    @import("dominoes.zig"),       @import("intermission.zig"),    @import("intro.zig"),
    @import("cutscene.zig"),       @import("options.zig"),         @import("save.zig"),
    @import("level.zig"),          @import("levels.zig"),          @import("mem.zig"),
    @import("platform.zig"),       @import("platform/common.zig"), @import("platform/sdl.zig"),
    @import("render.zig"),         @import("rnc.zig"),             @import("snapshot.zig"),
    @import("sprites.zig"),        @import("sys.zig"),             @import("text.zig"),
    @import("theme.zig"),          @import("ui.zig"),              @import("vars.zig"),
    @import("sound/adlib.zig"),    @import("sound/audio.zig"),     @import("sound/opl.zig"),
    @import("replay.zig"),         @import("sound/drvtest.zig"),   @import("sound/leveltest.zig"),
};

comptime {
    for (modules) |M| {
        for (@import("std").meta.declarations(M)) |name| _ = &@field(M, name);
    }
}
