#!/bin/sh
# Packs the builds in zig-out/release into dist/ for a GitHub release:
#   openpush-<arch>-<os>.tar.gz   Linux and macOS: openpush, README.md
#   openpush-<arch>-windows.zip   openpush.exe, README.md, and SDL2.dll when
#                                 $SDL2_DLL names one (from the MinGW package)
set -eu
mkdir -p dist
for f in zig-out/release/openpush-*; do
    [ -f "$f" ] || continue
    name=$(basename "$f" .exe)
    stage=$(mktemp -d)
    mkdir "$stage/$name"
    case "$f" in
    *.exe)
        cp "$f" "$stage/$name/openpush.exe"
        cp README.md "$stage/$name/"
        if [ -n "${SDL2_DLL:-}" ] && [ -f "$SDL2_DLL" ]; then
            cp "$SDL2_DLL" "$stage/$name/"
        fi
        (cd "$stage" && zip -qr "$name.zip" "$name")
        mv "$stage/$name.zip" dist/
        ;;
    *)
        cp "$f" "$stage/$name/openpush"
        chmod +x "$stage/$name/openpush"
        cp README.md "$stage/$name/"
        tar -C "$stage" -czf "dist/$name.tar.gz" "$name"
        ;;
    esac
    rm -rf "$stage"
    echo "dist/$name: done"
done
ls -l dist
