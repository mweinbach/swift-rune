#!/usr/bin/env bash
# Requires Mesa software EGL, SDL2, X11/Xlib-xcb, Wayland, Xvfb and Weston.
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
if [[ -z ${RUNE_EMBED_PROBE:-} ]]; then
    swift build --package-path "$here" --product EmbedProbe
    RUNE_EMBED_PROBE="$(swift build --package-path "$here" --show-bin-path)/EmbedProbe"
fi
scratch=$(mktemp -d)
trap 'rm -rf -- "$scratch"' EXIT
export XDG_RUNTIME_DIR="$scratch" LIBGL_ALWAYS_SOFTWARE=1
xvfb-run -a -s '-screen 0 800x600x24 +extension GLX' bash -euo pipefail -s -- "$RUNE_EMBED_PROBE" <<'SERVERS'
SDL_VIDEODRIVER=x11 timeout -k 2 30 "$1" xlib
SDL_VIDEODRIVER=x11 timeout -k 2 30 "$1" xcb
export WAYLAND_DISPLAY=rune-embed
weston -B x11-backend.so --renderer=pixman --shell=kiosk-shell.so --no-config \
    --width=640 --height=480 --idle-time=0 --socket="$WAYLAND_DISPLAY" --log="$XDG_RUNTIME_DIR/weston.log" &
server=$!
trap 'kill "$server" 2>/dev/null || true; wait "$server" || true' EXIT
for ((i=0; i<100; i++)); do
    [[ -S $XDG_RUNTIME_DIR/$WAYLAND_DISPLAY ]] && break
    sleep 0.05
done
[[ -S $XDG_RUNTIME_DIR/$WAYLAND_DISPLAY ]] || { cat "$XDG_RUNTIME_DIR/weston.log"; exit 1; }
SDL_VIDEODRIVER=wayland SDL_VIDEO_WAYLAND_PREFER_LIBDECOR=0 timeout -k 2 30 "$1" wayland
SERVERS
