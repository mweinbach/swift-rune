#!/usr/bin/env bash
set -euo pipefail
here="$(cd "$(dirname "$0")" && pwd)"
root="$(cd "$here/../../.." && pwd)"
scratch="$(mktemp -d)"
trap 'rm -rf "$scratch"' EXIT
"${CC:-clang}" -std=c11 -Wall -Wextra -Werror -pthread -I "$root/Sources/CRuneLinux" \
    -I "$root/Sources/CRuneLinux/include" "$here/Probe.c" "$root/Sources/CRuneLinux/WaylandDisplay.c" -o "$scratch/probe" $(pkg-config --cflags --libs wayland-client)
timeout 10 "$scratch/probe"
