#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/../../.."
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
"${CC:-cc}" -Wall -Wextra -Werror -std=c11 -pthread -I Sources/CRuneDesktopServices/include \
  Tests/Support/X11ShortcutRepeat/Probe.c $(pkg-config --cflags --libs xcb) -o "$tmp/test"
"$tmp/test"
