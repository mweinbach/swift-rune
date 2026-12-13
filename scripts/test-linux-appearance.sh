#!/usr/bin/env bash
# Use a private bus and in-memory GSettings. No desktop session is required.
set -euo pipefail
cd "$(dirname "$0")/.."
dir=$(mktemp -d)
trap 'rm -rf "$dir"' EXIT
"${CC:-cc}" -Wall -Wextra -Werror -std=gnu11 -ISources/CRuneLinux/include \
    Tests/Support/LinuxAppearance/Probe.c Sources/CRuneLinux/LinuxAppearance.c \
    $(pkg-config --cflags --libs gio-2.0) -o "$dir/check"
G_DEBUG=fatal-warnings GSETTINGS_BACKEND=memory dbus-run-session -- "$dir/check"
