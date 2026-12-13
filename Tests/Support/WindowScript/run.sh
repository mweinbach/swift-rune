#!/usr/bin/env bash
# Run with Mesa, X11, Xvfb, Weston, a session bus and a Swift debug build.
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
if [[ -z ${RUNE_WINDOW_SCRIPT_PROBE:-} ]]; then
    swift build --package-path "$here" --product WindowScriptProbe
    RUNE_WINDOW_SCRIPT_PROBE="$(swift build --package-path "$here" --show-bin-path)/WindowScriptProbe"
fi
scratch=$(mktemp -d)
trap 'rm -rf -- "$scratch"' EXIT
export XDG_RUNTIME_DIR="$scratch" LIBGL_ALWAYS_SOFTWARE=1
# Exercise system motion and leave after hover. Limit all events to Xvfb.
cc -x c - -o "$scratch/move" -lX11 <<'C'
#include <X11/Xlib.h>
int main(void) {
    Display *d = XOpenDisplay(NULL);
    if (!d) return 1;
    Window root = DefaultRootWindow(d);
    XWarpPointer(d, None, root, 0, 0, 0, 0, 615, 443);
    XWarpPointer(d, None, root, 0, 0, 0, 0, 520, 385);
    XWarpPointer(d, None, root, 0, 0, 0, 0, 1190, 825);
    XSync(d, False);
    XCloseDisplay(d);
    return 0;
}
C

xvfb-run -a -s '-screen 0 1280x900x24 +extension GLX' bash -euo pipefail -s -- \
    "$RUNE_WINDOW_SCRIPT_PROBE" "$here/steps.json" <<'SERVERS'
probe=$1
steps=$2
out="$XDG_RUNTIME_DIR/output"
run_script() {
    : >"$out"
    dbus-run-session -- timeout -k 2s 20s "$probe" --window-script "$steps" "$@" >"$out" &
    local pid=$!
    for ((i=0; i<300; i++)); do
        if grep -q '^rune-mark hover ' "$out" || ! kill -0 "$pid" 2>/dev/null; then break; fi
        sleep 0.04
    done
    "$XDG_RUNTIME_DIR/move"
    wait "$pid" || { cat "$out"; return 1; }
    cat "$out"
    [[ $(grep -c '^rune-script-window main$' "$out") == 1 ]]
    [[ $(grep -c '^rune-mark hover 0 ' "$out") == 1 ]]
    [[ $(grep -c '^rune-script-done 0\.6 ' "$out") == 1 ]]
    grep -q '^PASS scripted hover, click, wheel and key$' "$out"
    ! grep -q '^rune-script-error ' "$out"
}
export GDK_BACKEND=x11 SDL_VIDEODRIVER=x11
unset WAYLAND_DISPLAY
run_script
run_script --window main
export WAYLAND_DISPLAY=rune-window-script
weston -B x11-backend.so --shell=kiosk-shell.so --width=900 --height=640 \
    --renderer=pixman --idle-time=0 --no-config --socket="$WAYLAND_DISPLAY" --log="$XDG_RUNTIME_DIR/weston.log" &
server=$!
trap 'kill "$server" 2>/dev/null || true; wait "$server" || true' EXIT
for ((i=0; i<100; i++)); do
    [[ -S $XDG_RUNTIME_DIR/$WAYLAND_DISPLAY ]] && break
    sleep 0.05
done
[[ -S $XDG_RUNTIME_DIR/$WAYLAND_DISPLAY ]] || { cat "$XDG_RUNTIME_DIR/weston.log"; exit 1; }
export SDL_VIDEODRIVER=wayland GDK_BACKEND=wayland SDL_VIDEO_WAYLAND_PREFER_LIBDECOR=0
run_script
run_script --window main
SERVERS
