#!/usr/bin/env bash
# Run one private cross-backend probe. This deliberately starts with only a
# worker and a live X11 owner, then attaches the first SDL Wayland window.
# Pass the Swift Testing executable and any runner-specific options.
set -euo pipefail
if [ "$#" -eq 0 ]; then echo "usage: $0 /path/to/test-runner [runner options]" >&2; exit 2; fi
unset DISPLAY WAYLAND_DISPLAY WAYLAND_SOCKET DBUS_SESSION_BUS_ADDRESS
scratch=$(mktemp -d)
trap 'rm -rf "$scratch"' EXIT
export XDG_RUNTIME_DIR="$scratch" XDG_CACHE_HOME="$scratch/cache"
Xvfb -displayfd 1 -screen 0 1200x900x24 -nolisten tcp -noreset >"$scratch/display" &
xpid=$!
wpid=
cleanup() {
    if [[ -n $wpid ]]; then kill "$wpid" 2>/dev/null || true; wait "$wpid" || true; fi
    kill "$xpid" 2>/dev/null || true
    wait "$xpid" || true
    rm -rf "$scratch"
}
trap cleanup EXIT
for i in {1..200}; do [[ -s $scratch/display ]] && break; sleep .05; done
read -r number <"$scratch/display"
[[ $number =~ ^[0-9]+$ ]] || exit 1
export DISPLAY=:$number
weston -B x11 --renderer=pixman --socket=rune-handoff --idle-time=0 \
    --shell=kiosk-shell.so --no-config --width=800 --height=600 --log="$scratch/weston.log" &
wpid=$!
for i in {1..200}; do
    [[ -S $scratch/rune-handoff ]] && break
    kill -0 "$wpid" 2>/dev/null || break
    sleep .05
done
[[ -S $scratch/rune-handoff ]] || { cat "$scratch/weston.log"; exit 1; }
export WAYLAND_DISPLAY=rune-handoff SDL_VIDEODRIVER=wayland GDK_BACKEND=wayland
export LIBGL_ALWAYS_SOFTWARE=1 RUNE_TEST_LINUX_CLIPBOARD_HANDOFF=1
timeout 75 "$@" --no-parallel --filter LinuxSelectionHandoffTests
