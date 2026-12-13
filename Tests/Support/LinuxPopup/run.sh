#!/usr/bin/env bash
# Run the real X11 popup event dispatcher against an isolated display.
set -euo pipefail
cd "$(dirname "$0")/../../.."
out=$(mktemp -d)
trap 'rm -rf "$out"' EXIT
"${CC:-cc}" -std=gnu11 -ffunction-sections -fdata-sections -Wl,--gc-sections \
    -ISources/CRuneLinux/include -ISources/CRuneLinux -ISources/CRuneGPUSelection/include \
    -ISources/CRuneNotify/include $(pkg-config --cflags sdl2 gtk+-3.0 wayland-client egl xkbcommon) \
    Tests/Support/LinuxPopup/X11Keys.c Sources/CRuneLinux/LinuxPopup.c \
    $(pkg-config --libs sdl2 x11 xext egl xkbcommon wayland-client) -lm -o "$out/xkeys"
SDL_VIDEODRIVER=x11 xvfb-run -a -s "-screen 0 1200x900x24 -nolisten tcp" "$out/xkeys"

"${CC:-cc}" -std=gnu11 -Wall -Wextra -Werror -ISources/CRuneLinux/include -ISources/CRuneLinux \
    Tests/Support/LinuxPopup/XkbModifiers.c $(pkg-config --cflags --libs xkbcommon) -o "$out/modifiers"
"$out/modifiers"

# No compositor, display or global input injection is used for this half.
l=Sources/CRuneLinux
"${CC:-cc}" -std=gnu11 -ffunction-sections -fdata-sections -Wl,--gc-sections -Wl,--wrap=eglSwapBuffers \
    -I"$l/include" -I"$l" -ISources/CRuneGPUSelection/include -ISources/CRuneNotify/include \
    $(pkg-config --cflags sdl2 gtk+-3.0 wayland-client wayland-egl wayland-server egl xkbcommon) \
    Tests/Support/LinuxPopup/WaylandWire.c "$l"/{LinuxPopup,LinuxPopupWaylandInput,LinuxPopupX11,WaylandSerial,WaylandDisplay}.c \
    $(pkg-config --libs glib-2.0 sdl2 x11 xext egl xkbcommon wayland-client wayland-egl wayland-server) \
    -lm -pthread -o "$out/wire"
"$out/wire"
