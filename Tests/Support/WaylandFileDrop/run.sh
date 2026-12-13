#!/usr/bin/env bash
set -euo pipefail
here="$(cd "$(dirname "$0")" && pwd)"
root="$(cd "$here/../../.." && pwd)"
scratch="$(mktemp -d)"
trap 'rm -rf "$scratch"' EXIT
"${CC:-clang}" -std=gnu11 -Wall -Wextra -Werror -ffunction-sections -Wl,--gc-sections \
    -I "$root/Sources/CRuneDesktopServices/include" -I "$root/Sources/CRuneLinux/include" -pthread "$here/Probe.c" "$root/Sources/CRuneLinux/WaylandDisplay.c" \
    "$root/Sources/CRuneDesktopServices/storage.c" -o "$scratch/probe" \
    $(pkg-config --cflags --libs sdl2 glib-2.0 wayland-client wayland-server)
"$scratch/probe"
