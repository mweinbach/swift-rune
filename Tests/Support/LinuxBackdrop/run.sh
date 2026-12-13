#!/usr/bin/env bash
set -euo pipefail
here="$(cd "$(dirname "$0")" && pwd)"
root="$(cd "$here/../../.." && pwd)"
tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT
"${CC:-clang}" -std=c11 -Wall -Wextra -Werror -ffunction-sections -Wl,--gc-sections \
    -I "$root/Sources/CRuneLinux/include" -pthread "$here/Probe.c" "$root/Sources/CRuneLinux/WaylandDisplay.c" -o "$tmp/probe" \
    $(pkg-config --cflags --libs sdl2 wayland-client wayland-server)
"$tmp/probe"
