//! Zig build for OpenPush, a source port of the 1992 DOS game Pushover.
//! src/main.zig is the root of the game; src/check.zig of `zig build check`.
//! Needs Zig 0.17 (the build API of earlier versions differs).
//!
//!   zig build                         openpush in zig-out/bin (default: ReleaseSafe)
//!   zig build run -- [GAME_DIR] [--no-intro] [--demo N] ...
//!   zig build replay                  the verification tools (openpush-replay,
//!                                     openpush-drvtest, openpush-leveltest)
//!   zig build verify                  those plus the 8086 interpreter tools that
//!                                     run the original code (tools/verify)
//!   zig build check                   type-check every declaration, called or not
//!   zig build -Doptimize=Debug        unoptimised build with safety checks
//!   zig build release                 stripped ReleaseFast builds of every release target
//!                                     in zig-out/release: openpush-x86_64-windows.exe,
//!                                     openpush-x86_64-linux, openpush-aarch64-macos, ...
//!   zig build release -Drelease-targets=x86_64-windows,x86_64-linux   only these
//!
//! Version: .version in build.zig.zon (semantic versioning), given to the program as
//! build_options.version (`openpush --version`); -Dversion=X.Y.Z overrides it.
//!
//! SDL2:
//!   By default the game opens SDL2 when it starts (SDL2.dll, libSDL2-2.0.so.0,
//!   libSDL2-2.0.0.dylib), so building needs nothing but Zig and every target builds
//!   from any machine. Two options link it instead:
//!   -Dsdl2-dynamic=PATH   link the SDL2 shared library found under PATH (on Windows the
//!                         import library libSDL2.dll.a or SDL2.lib; SDL2.dll is installed
//!                         next to the exe, which cannot start without it)
//!   -Dsdl2-static=PATH    link the static SDL2 library found under PATH into the exe
//!   PATH may be the library's own folder or an SDL2 prefix / release package: lib,
//!   lib64, bin, lib/x64 and x86_64-w64-mingw32/{lib,bin} below it are searched too.
//!   -Dconsole=true keeps a console window on Windows (for log messages).
//!   Release builds open SDL2 at run time, so they need no SDL2 to build; with
//!   -Dsdl2-static the Windows release builds link it into the exe instead (one file,
//!   no SDL2.dll), e.g. with the x86_64-w64-mingw32 folder of SDL2-devel-2.x.x-mingw.zip:
//!     zig build release -Drelease-targets=x86_64-windows -Dsdl2-static=DIR
const std = @import("std");
const zon = @import("build.zig.zon");

/// Version string handed to the program; build() replaces it when -Dversion is given.
var program_version: []const u8 = zon.version;

/// Release targets as `arch-os`; each also names its file (openpush-<arch>-<os>).
const release_targets = [_][]const u8{
    "x86_64-windows",
    "aarch64-windows",
    "x86_64-linux",
    "aarch64-linux",
    "x86_64-macos",
    "aarch64-macos",
};

/// Oldest glibc the Linux release builds run on.
const release_glibc = "2.28";

/// Folders searched below an -Dsdl2-dynamic / -Dsdl2-static path.
const sdl2_subdirs = [_][]const u8{ "", "lib", "lib64", "bin", "lib/x64", "x86_64-w64-mingw32/lib", "x86_64-w64-mingw32/bin" };

/// SDL2's own dependencies when it is linked statically (Libs.private in sdl2.pc).
const sdl2_windows_libs = [_][]const u8{
    "kernel32", "user32", "gdi32", "winmm", "imm32", "ole32", "oleaut32",
    "version", "uuid", "advapi32", "setupapi", "shell32", "dinput8",
};
const sdl2_linux_libs = [_][]const u8{ "m", "dl", "pthread", "rt" };
const sdl2_macos_frameworks = [_][]const u8{
    "CoreVideo", "Cocoa", "IOKit", "ForceFeedback", "Carbon", "CoreAudio", "AudioToolbox",
    "AVFoundation", "Foundation", "GameController", "Metal", "QuartzCore", "CoreHaptics",
};

/// SDL2 settings taken from the -D options.
const SdlConfig = struct {
    mode: Mode,
    path: []const u8, // -Dsdl2-dynamic / -Dsdl2-static
    console: bool, // -Dconsole

    const Mode = enum {
        /// opened when the game starts (dlopen / LoadLibrary)
        runtime,
        /// -Dsdl2-dynamic: linked against the shared library
        dynamic,
        /// -Dsdl2-static: linked into the executable
        static,
    };

    /// The configuration of a release build: SDL2 opened at run time, except
    /// that -Dsdl2-static links it into the Windows builds.
    fn forRelease(sdl: SdlConfig, os: std.Target.Os.Tag) SdlConfig {
        if (sdl.mode == .static and os == .windows) return sdl;
        return .{ .mode = .runtime, .path = "", .console = sdl.console };
    }
};

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{ .preferred_optimize_mode = .ReleaseSafe });
    const sdl_dynamic = b.option([]const u8, "sdl2-dynamic", "Link SDL2 dynamically, using the SDL2 library found at this path");
    const sdl_static = b.option([]const u8, "sdl2-static", "Link SDL2 statically, using the SDL2 library found at this path");
    var sdl: SdlConfig = .{
        .mode = .runtime,
        .path = "",
        .console = b.option(bool, "console", "Windows: keep a console window") orelse false,
    };
    if (sdl_dynamic != null and sdl_static != null) {
        b.getInstallStep().dependOn(&b.addFail("-Dsdl2-dynamic and -Dsdl2-static cannot be used together").step);
    } else if (sdl_dynamic) |p| {
        sdl.mode = .dynamic;
        sdl.path = p;
    } else if (sdl_static) |p| {
        sdl.mode = .static;
        sdl.path = p;
    }
    const version = b.option([]const u8, "version", "Program version (default: .version in build.zig.zon)") orelse zon.version;
    _ = std.SemanticVersion.parse(version) catch std.process.fatal("-Dversion={s} is not a semantic version (X.Y.Z)", .{version});
    program_version = version;
    const release_only = b.option([]const u8, "release-targets", "zig build release: comma-separated arch-os list (default: all)");

    // ---- the game ------------------------------------------------------------------
    const game = addGame(b, target, optimize, sdl, "openpush", null);
    b.installArtifact(game);

    const run = b.addRunArtifact(game);
    run.step.dependOn(b.getInstallStep());
    run.addPassthruArgs(); // forwards whatever follows `--`
    b.step("run", "Run the game (zig build run -- [GAME_DIR])").dependOn(&run.step);

    // ---- the verification tools ----------------------------------------------------
    // openpush-replay plays level demos and dumps the game state, openpush-drvtest prints
    // the OPL writes of the music driver port, openpush-leveltest renders a song to WAV;
    // tools/verify compares them with the original code.
    const replay = b.step("replay", "Build the verification tools");
    const tools = [_][2][]const u8{
        .{ "openpush-replay", "src/replay.zig" },
        .{ "openpush-drvtest", "src/sound/drvtest.zig" },
        .{ "openpush-leveltest", "src/sound/leveltest.zig" },
    };
    for (tools) |t| replay.dependOn(&b.addInstallArtifact(addTool(b, target, optimize, t[0], t[1]), .{}).step);

    // The other side of the comparison: a small 8086 interpreter that runs the
    // original code (tools/verify/src). `zig build verify` builds both sides;
    // tools/verify/run_all.py and run_driver.py run the comparisons.
    const verify = b.step("verify", "Build the verification tools and the 8086 interpreter tools");
    verify.dependOn(replay);
    const orig_tools = [_][2][]const u8{
        .{ "verify-emu", "tools/verify/src/emu.zig" },
        .{ "verify-tab", "tools/verify/src/tab.zig" },
        .{ "verify-drvtest", "tools/verify/src/drvtest_orig.zig" },
        .{ "verify-rnc-unpack", "tools/verify/src/rnc_unpack.zig" },
    };
    // the interpreter is slow without optimisation
    const tool_opt = if (optimize == .debug) @as(@TypeOf(optimize), .fast) else optimize;
    for (orig_tools) |t| verify.dependOn(&b.addInstallArtifact(addTool(b, target, tool_opt, t[0], t[1]), .{}).step);

    // ---- check: semantic analysis of all declarations -------------------------------
    const check = b.step("check", "Type-check all code, also functions the game does not call");
    for ([_]SdlConfig.Mode{ .runtime, .dynamic }) |mode| {
        // both ways of reaching SDL2 (the linked one only as an object, nothing is linked)
        const mod = gameModule(b, target, optimize, mode != .runtime, null);
        mod.root_source_file = b.path("src/check.zig");
        mod.link_libc = target.result.os.tag != .windows;
        check.dependOn(&b.addObject(.{ .name = "check", .root_module = mod }).step);
    }

    // ---- release: one stripped build per release target ----------------------------
    const release = b.step("release", "ReleaseFast builds for all release targets in zig-out/release");
    const release_dir: std.Build.InstallDir = .{ .custom = "release" };
    for (release_targets) |name| {
        if (release_only) |list| {
            if (!inList(list, name)) continue;
        }
        const rt = b.resolveTargetQuery(releaseQuery(name));
        const install_opts: std.Build.Step.InstallArtifact.Options = .{ .dest_dir = .{ .override = release_dir }, .pdb_dir = .disabled };
        const g = addGame(b, rt, .ReleaseFast, sdl.forRelease(rt.result.os.tag), b.fmt("openpush-{s}", .{name}), true);
        release.dependOn(&b.addInstallArtifact(g, install_opts).step);
    }
}

/// The game executable for a target.
fn addGame(b: *std.Build, target: std.Build.ResolvedTarget, optimize: std.builtin.OptimizeMode, sdl: SdlConfig, name: []const u8, strip: ?bool) *std.Build.Step.Compile {
    const os = target.result.os.tag;
    const mod = gameModule(b, target, optimize, sdl.mode != .runtime, strip);
    // Linux and macOS: the C library for dlopen() of SDL2, or for SDL2 itself.
    mod.link_libc = os != .windows or sdl.mode == .static;
    if (os == .windows) mod.linkSystemLibrary("user32", .{}); // message box when SDL2.dll is missing
    if (sdl.mode != .runtime) linkSdl(b, mod, os, sdl);
    const exe = b.addExecutable(.{ .name = name, .root_module = mod });
    if (os == .windows) exe.subsystem = if (sdl.console) .console else .windows;
    return exe;
}

/// A verification tool (no SDL2, no C library).
fn addTool(b: *std.Build, target: std.Build.ResolvedTarget, optimize: std.builtin.OptimizeMode, name: []const u8, root: []const u8) *std.Build.Step.Compile {
    return b.addExecutable(.{ .name = name, .root_module = b.createModule(.{
        .root_source_file = b.path(root),
        .target = target,
        .optimize = optimize,
    }) });
}

/// Links SDL2 from the -Dsdl2-dynamic / -Dsdl2-static path.
fn linkSdl(b: *std.Build, mod: *std.Build.Module, os: std.Target.Os.Tag, sdl: SdlConfig) void {
    var found = false;
    for (sdl2_subdirs) |sub| {
        const dir = b.pathJoin(&.{ sdl.path, sub });
        if (!isDir(b, dir)) continue;
        found = true;
        mod.addLibraryPath(.{ .cwd_relative = dir });
        // find the library at run time even outside the system directories
        if (sdl.mode == .dynamic and os != .windows) mod.addRPath(.{ .cwd_relative = dir });
    }
    if (!found) std.process.fatal("SDL2 location '{s}' does not exist", .{sdl.path});

    if (sdl.mode == .dynamic and os == .windows) {
        // The exe cannot start without SDL2.dll (Windows refuses to load it, often
        // silently), so install the DLL next to it, then link the import library.
        if (findFile(b, sdl.path, &.{"SDL2.dll"})) |dll| {
            b.getInstallStep().dependOn(&b.addInstallBinFile(.{ .cwd_relative = dll }, "SDL2.dll").step);
        } else {
            b.getInstallStep().dependOn(&b.addFail(b.fmt(
                "-Dsdl2-dynamic: SDL2.dll not found under '{s}'; the program would not start without it",
                .{sdl.path},
            )).step);
        }
        // MinGW (libSDL2.dll.a) or MSVC (SDL2.lib) import library; without one the
        // linker reads the exports of SDL2.dll itself.
        if (findFile(b, sdl.path, &.{ "libSDL2.dll.a", "SDL2.lib" })) |lib| {
            mod.addObjectFile(.{ .cwd_relative = lib });
            return;
        }
    }

    // The official Windows (MSVC) package names its static library SDL2-static.lib.
    const name = if (sdl.mode == .static and os == .windows and findFile(b, sdl.path, &.{"SDL2-static.lib"}) != null) "SDL2-static" else "SDL2";
    mod.linkSystemLibrary(name, .{
        .preferred_link_mode = if (sdl.mode == .static) .static else .dynamic,
        .search_strategy = .no_fallback,
        .use_pkg_config = .no,
    });
    if (sdl.mode == .static) {
        switch (os) {
            .windows => for (sdl2_windows_libs) |l| mod.linkSystemLibrary(l, .{ .use_pkg_config = .no }),
            .macos => {
                mod.linkSystemLibrary("iconv", .{ .use_pkg_config = .no });
                for (sdl2_macos_frameworks) |fw| mod.linkFramework(fw, .{});
            },
            else => for (sdl2_linux_libs) |l| mod.linkSystemLibrary(l, .{ .use_pkg_config = .no }),
        }
    }
}

/// The target query of a release target (`arch-os`); Linux builds target an old glibc so
/// that they run on most distributions.
fn releaseQuery(name: []const u8) std.Target.Query {
    const triple = if (std.mem.endsWith(u8, name, "-linux"))
        std.fmt.allocPrint(std.heap.page_allocator, "{s}-gnu.{s}", .{ name, release_glibc }) catch @panic("out of memory")
    else
        name;
    return std.Target.Query.parse(.{ .arch_os_abi = triple }) catch @panic("bad release target");
}

/// True if `name` appears in the comma-separated `list`.
fn inList(list: []const u8, name: []const u8) bool {
    var it = std.mem.tokenizeScalar(u8, list, ',');
    while (it.next()) |item| {
        if (std.mem.eql(u8, std.mem.trim(u8, item, " "), name)) return true;
    }
    return false;
}

/// The root module of the game: src/main.zig, with build_options.sdl_linked choosing
/// between SDL2 opened at run time and SDL2 resolved by the linker.
fn gameModule(b: *std.Build, target: std.Build.ResolvedTarget, optimize: std.builtin.OptimizeMode, sdl_linked: bool, strip: ?bool) *std.Build.Module {
    const options = b.addOptions();
    options.addOption(bool, "sdl_linked", sdl_linked);
    options.addOption([]const u8, "version", program_version);
    const mod = b.createModule(.{
        .root_source_file = b.path("src/main.zig"),
        .target = target,
        .optimize = optimize,
        .strip = strip,
    });
    mod.addOptions("build_options", options);
    return mod;
}

/// The first of `files` found in one of the SDL2 folders below `path`.
fn findFile(b: *std.Build, path: []const u8, files: []const []const u8) ?[]const u8 {
    for (sdl2_subdirs) |sub| {
        for (files) |file| {
            const p = b.pathJoin(&.{ path, sub, file });
            std.Io.Dir.cwd().access(b.graph.io, p, .{}) catch continue;
            return p;
        }
    }
    return null;
}

fn isDir(b: *std.Build, path: []const u8) bool {
    var d = std.Io.Dir.cwd().openDir(b.graph.io, path, .{}) catch return false;
    d.close(b.graph.io);
    return true;
}
