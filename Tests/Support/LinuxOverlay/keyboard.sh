#!/bin/bash
# Requires GTK 3, SDL2, libXtst, Xvfb, xauth and xkbcommon.
set -euo pipefail
cd "$(dirname "$0")/../../.."
scratch=$(mktemp -d)
trap 'rm -rf "$scratch"' EXIT
clang -std=gnu11 -Wall -Wextra -Werror Tests/Support/LinuxOverlay/XkbText.c \
    $(pkg-config --cflags --libs glib-2.0 xkbcommon) -o "$scratch/xkb"
"$scratch/xkb"
clang -std=gnu11 -Wall -Wextra -Werror -Wno-unused-parameter -ffunction-sections -Wl,--gc-sections \
    -ISources/CRuneLinux/include -ISources/CRuneLinux -ISources/CRuneNotify/include \
    -ISources/CRuneGPUSelection/include Sources/CRuneLinux/{LinuxOverlay,RuneLinux,LinuxWaylandTextInput,X11Pointer,X11ResizeSync}.c \
    Sources/CRuneGPUSelection/LinuxDevice.c Tests/Support/LinuxOverlay/Keyboard.c \
    $(pkg-config --cflags --libs gtk+-3.0 sdl2 egl xi xtst xext x11 wayland-client wayland-egl) \
    -lm -ldl -o "$scratch/keyboard"
SDL_VIDEODRIVER=x11 GDK_BACKEND=x11 GTK_IM_MODULE=gtk-im-context-simple \
    xvfb-run -a -s "-screen 0 800x600x24" "$scratch/keyboard"
