#!/usr/bin/env bash
# From the package root on Linux. Both Wayland servers and Xvfb are private.
set -euo pipefail
services=Sources/CRuneDesktopServices
support=Tests/Support/LinuxClipboard
out=$(mktemp -d)
trap 'rm -rf "$out"' EXIT
sources=("$services"/{storage,wayland_primary,selection,selection_x11,selection_wayland}.c "$support/Detached.c")
build() {
    # Compiling wayland_primary here shares the namespaced scanner interfaces.
    # The hosted device code is not linked into this standalone probe.
    "${CC:-clang}" -std=gnu11 -Wall -Wextra -Werror -Wno-unused-parameter \
        -ffunction-sections -fdata-sections -Wl,--gc-sections -I "$services/include" \
        "${sources[@]}" "$@" $(pkg-config --cflags --libs glib-2.0 wayland-client xcb sdl2) -pthread
}
build -DRUNE_PRIVATE_WAYLAND_TEST "$support/ControlServer.c" $(pkg-config --cflags --libs wayland-server) -o "$out/server"
for mode in ext wlr; do XDG_RUNTIME_DIR="$out" timeout 20 "$out/server" "$mode"; done
build -o "$out/probe"
unset WAYLAND_DISPLAY WAYLAND_SOCKET
Xvfb -displayfd 1 -screen 0 600x400x24 -nolisten tcp -noreset > "$out/display" &
pid=$!
trap 'kill "$pid" 2>/dev/null || true; wait "$pid" || true; rm -rf "$out"' EXIT
for ((i=0;i<100;i++)); do [[ -s "$out/display" ]] && break; sleep 0.05; done
test -s "$out/display"
DISPLAY=":$(cat "$out/display")" timeout 20 "$out/probe"
