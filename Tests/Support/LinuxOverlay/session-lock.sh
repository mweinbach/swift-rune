#!/usr/bin/env bash
# Exercise ext-session-lock-v1 or wp_fractional_scale_v1 only inside a new private headless Sway.
set -euo pipefail
cd "$(dirname "$0")/../../.."
tmp=$(mktemp -d)
trap 'if [[ -n "${server:-}" ]]; then kill "$server" 2>/dev/null || true; wait "$server" || true; fi; rm -rf "$tmp"' EXIT
fixture=SessionLock
if [[ ${1:-} == --fractional ]]; then fixture=Fractional; shift; fi
if [[ $# -eq 0 ]]; then
    "${CC:-clang}" -std=gnu11 -Wall -Wextra -Werror -Wno-unused-parameter -ffunction-sections -Wl,--gc-sections \
        -ISources/CRuneLinux/include -ISources/CRuneLinux -ISources/CRuneNotify/include \
        -ISources/CRuneGPUSelection/include \
        Sources/CRuneLinux/{LinuxSessionLock,LinuxOverlay,RuneLinux,WaylandDisplay,LinuxWaylandTextInput,X11Pointer,X11ResizeSync}.c \
        Sources/CRuneGPUSelection/LinuxDevice.c Tests/Support/LinuxOverlay/"$fixture".c \
        $(pkg-config --cflags --libs gtk+-3.0 sdl2 egl gl xi xext x11 wayland-client wayland-egl) \
        -lm -ldl -o "$tmp/probe"
    set -- "$tmp/probe"
fi
mkdir -m 700 "$tmp/runtime"
export XDG_RUNTIME_DIR="$tmp/runtime" WLR_BACKENDS=headless WLR_HEADLESS_OUTPUTS=2
export WLR_RENDERER=pixman WLR_LIBINPUT_NO_DEVICES=1 LIBGL_ALWAYS_SOFTWARE=1 NO_AT_BRIDGE=1
unset DISPLAY WAYLAND_DISPLAY WAYLAND_SOCKET SWAYSOCK I3SOCK
printf 'output * resolution 1280x720\nseat seat0 fallback true\n' > "$tmp/config"
sway -c "$tmp/config" >"$tmp/log" 2>&1 &
server=$!
for _ in {1..100}; do
    compgen -G "$XDG_RUNTIME_DIR/sway-ipc*.sock" >/dev/null && break
    if ! kill -0 "$server" 2>/dev/null; then cat "$tmp/log" >&2; exit 1; fi
    sleep 0.05
done
socket=$(find "$XDG_RUNTIME_DIR" -type s -name 'wayland-*' -print -quit)
ipc=$(find "$XDG_RUNTIME_DIR" -type s -name 'sway-ipc*.sock' -print -quit)
[[ -S "$socket" && -S "$ipc" ]]
export WAYLAND_DISPLAY="${socket##*/}" SWAYSOCK="$ipc"
export SDL_VIDEODRIVER=wayland SDL_AUDIODRIVER=dummy GDK_BACKEND=wayland
timeout 25 "$@" --private-headless-sway "$XDG_RUNTIME_DIR"
