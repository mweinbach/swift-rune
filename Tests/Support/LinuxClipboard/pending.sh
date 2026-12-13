#!/usr/bin/env bash
# From the package root. No running display or clipboard required.
set -euo pipefail
out=$(mktemp -d)
trap 'rm -rf "$out"' EXIT
"${CC:-clang}" -std=gnu11 -Wall -Wextra -Werror -I Sources/CRuneDesktopServices \
    Tests/Support/LinuxClipboard/Pending.c "$@" $(pkg-config --cflags --libs glib-2.0) \
    -pthread -o "$out/probe"
timeout 10 "$out/probe"
