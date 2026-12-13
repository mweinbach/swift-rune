#!/usr/bin/env bash
# Supply real pointer serials to two native layer windows without using
# the desktop or any of its input devices.
set -euo pipefail
cd "$(dirname "$0")/../../.."
tmp=$(mktemp -d)
cleanup() {
    if [[ -n "${sway_pid:-}" ]]; then kill "$sway_pid" 2>/dev/null || true; wait "$sway_pid" || true; fi
    if [[ -n "${x_pid:-}" ]]; then kill "$x_pid" 2>/dev/null || true; wait "$x_pid" || true; fi
    rm -rf "$tmp"
}
trap cleanup EXIT

svc=Sources/CRuneDesktopServices
"${CC:-clang}" -std=gnu11 -Wall -Wextra -Werror -Wno-unused-parameter -ffunction-sections -Wl,--gc-sections \
    -I"$svc/include" -ISources/CRuneLinux/include -ISources/CRuneLinux -ISources/CRuneNotify/include \
    -ISources/CRuneGPUSelection/include \
    Sources/CRuneLinux/{LinuxOverlay,RuneLinux,WaylandDisplay,LinuxWaylandTextInput,X11Pointer,X11ResizeSync}.c \
    Sources/CRuneGPUSelection/LinuxDevice.c "$svc"/{linux_drag,x11_drag,LinuxOverlayDrop,storage}.c \
    Tests/Support/LinuxOverlay/WaylandDrag.c \
    $(pkg-config --cflags --libs gtk+-3.0 sdl2 egl gl xi xext x11 wayland-client wayland-egl xtst) \
    -lm -ldl -o "$tmp/probe"
unset DISPLAY WAYLAND_DISPLAY WAYLAND_SOCKET SWAYSOCK I3SOCK DBUS_SESSION_BUS_ADDRESS AT_SPI_BUS_ADDRESS
mkdir -m 700 "$tmp/runtime"
export XDG_RUNTIME_DIR="$tmp/runtime" XDG_CACHE_HOME="$tmp/cache" XDG_CONFIG_HOME="$tmp/config"
export WLR_RENDERER=pixman WLR_LIBINPUT_NO_DEVICES=1 LIBGL_ALWAYS_SOFTWARE=1 NO_AT_BRIDGE=1
Xvfb -nolisten tcp -screen 0 800x600x24 -displayfd 3 3>"$tmp/display" >"$tmp/x.log" 2>&1 &
x_pid=$!
for _ in {1..100}; do [[ -s "$tmp/display" ]] && break; sleep 0.05; done
read -r display < "$tmp/display"
[[ "$display" =~ ^[0-9]+$ ]] && kill -0 "$x_pid" || { cat "$tmp/x.log" >&2; exit 1; }
printf 'xwayland disable\noutput * resolution 800x600\nseat seat0 fallback true\n' >"$tmp/sway.conf"
DISPLAY=":$display" WLR_BACKENDS=x11 WLR_X11_OUTPUTS=1 sway -c "$tmp/sway.conf" >"$tmp/sway.log" 2>&1 &
sway_pid=$!
for _ in {1..100}; do
    compgen -G "$XDG_RUNTIME_DIR/sway-ipc*.sock" >/dev/null && break
    if ! kill -0 "$sway_pid" 2>/dev/null; then cat "$tmp/sway.log" >&2; exit 1; fi
    sleep 0.05
done
socket=$(find "$XDG_RUNTIME_DIR" -type s -name 'wayland-*' -print -quit)
ipc=$(find "$XDG_RUNTIME_DIR" -type s -name 'sway-ipc*.sock' -print -quit)
[[ -S "$socket" && -S "$ipc" ]]
export WAYLAND_DISPLAY="${socket##*/}" SWAYSOCK="$ipc"
export SDL_VIDEODRIVER=wayland SDL_AUDIODRIVER=dummy GDK_BACKEND=wayland
timeout 25 "$tmp/probe" --private-sway "$XDG_RUNTIME_DIR" ":$display"
