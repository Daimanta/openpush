# OpenPush

OpenPush is an open source reimplementation of the DOS game "Pushover", originally released in 1992 by Ocean Software. This project creates an executable that compiles natively to Windows and Linux but does not include the original data files. The programming language used is Zig (0.17)

# How to play
Copy the executable `OpenPush` into the `Pushover` folder and execute it. F11 or Alt-Enter enters full screen.

# How to build
First install SDL2 on your system. This build was tested and compiled using MSYS2 on Windows. Afterwards use
```
zig build -Dsdl2-dynamic=[MY_SDL2_DIR]
```
The resulting file should be openPush(.exe) in ./zig-out/bin

# Development

This project was made by Léon van der Kaap, mostly programmed by Claude Code. Requests are always welcome.
