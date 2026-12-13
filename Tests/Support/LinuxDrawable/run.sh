#!/usr/bin/env bash
# From the package root on Linux, run bash Tests/Support/LinuxDrawable/run.sh.
# Requires SDL2, Mesa OpenGL, Wayland, X11 (including xcb-shm), clang, pkg-config and Xvfb.
set -euo pipefail

here=$(cd "$(dirname "$0")" && pwd)
root=$(cd "$here/../../.." && pwd)
scratch=$(mktemp -d)
trap 'rm -rf -- "$scratch"' EXIT

# shellcheck disable=SC2046
clang -std=c11 -Wall -Wextra -Werror -O2 "$here/Upload.c" \
    $(pkg-config --cflags --libs x11 xcb xcb-shm) -o "$scratch/upload"
xvfb-run -a -s '-screen 0 800x600x24 +extension MIT-SHM' "$scratch/upload" shm
xvfb-run -a -s '-screen 0 800x600x24 -extension MIT-SHM' "$scratch/upload" socket

# shellcheck disable=SC2046
clang -std=c11 -Wall -Wextra -Werror \
    -I "$root/Sources/CRuneLinux/include" -I "$root/Sources/CRuneNotify/include" \
    "$here/Probe.c" "$root/Sources/CRuneLinux/"{RuneLinux,WaylandDisplay,LinuxWaylandTextInput,LinuxCPUFrames,X11CPUUpload,EmbedEGL,X11Pointer,X11ResizeSync}.c \
    "$root/Sources/CRuneLinux/LinuxWindowGeometry.c" "$root/Sources/CRuneLinux/LinuxNotificationWindow.c" \
    "$root/Sources/CRuneNotify/LinuxWindowFocus.c" \
    $(pkg-config --cflags --libs sdl2 wayland-client wayland-egl x11 xext xi x11-xcb xcb xcb-shm gl egl) -ldl -lm -pthread -o "$scratch/probe"
SDL_VIDEODRIVER=x11 xvfb-run -a -s '-screen 0 1280x900x24 +extension GLX' "$scratch/probe"
