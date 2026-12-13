#!/usr/bin/env bash
# Compile the GTK overlay drag bridge and test on a new private X display.
set -euo pipefail
root=$(cd "$(dirname "$0")/../../.." && pwd)
cd "$root"
tmp=$(mktemp -d)
trap 'if [[ -n "${server:-}" ]]; then kill "$server" 2>/dev/null || true; wait "$server" || true; fi; rm -rf "$tmp"' EXIT
service=Sources/CRuneDesktopServices
"${CC:-clang}" -std=gnu11 -Wall -Wextra -Werror -Wno-unused-parameter \
    -ffunction-sections -Wl,--gc-sections -I "$service/include" \
    "$service"/{linux_drag,x11_drag,LinuxOverlayDrop,storage}.c Tests/Support/LinuxOverlay/Drag.c \
    $(pkg-config --cflags --libs sdl2 gtk+-3.0 x11 xtst) -o "$tmp/probe"
Xvfb -nolisten tcp -screen 0 800x600x24 -displayfd 3 3>"$tmp/display" &
server=$!
for _ in {1..80}; do [[ -s "$tmp/display" ]] && break; sleep 0.05; done
read -r display < "$tmp/display"
[[ "$display" =~ ^[0-9]+$ ]]
DISPLAY=":$display" GDK_BACKEND=x11 NO_AT_BRIDGE=1 timeout 15 "$tmp/probe" --private-display
