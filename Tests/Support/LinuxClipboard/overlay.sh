#!/usr/bin/env bash
# From the package root on Linux. All compositor traffic is over socketpair.
set -euo pipefail
services=Sources/CRuneDesktopServices
out=$(mktemp -d)
trap 'rm -rf "$out"' EXIT
sources=("$services"/{GtkAccessibility,storage,linux,wayland_drag_icon,wayland_clipboard,wayland_drag,wayland_payload,wayland_file_drop,wayland_primary,wayland_pointer,wayland_touch,clipboard_watch_linux,clipboard_watch_wayland}.c Sources/CRuneLinuxA11y/{Accessibility,GLibWake}.c)
"${CC:-clang}" -std=gnu11 -Wall -Wextra -Werror -Wno-unused-parameter \
    -ffunction-sections -fdata-sections -Wl,--gc-sections -I "$services/include" -I Sources/CRuneLinuxA11y/include \
    "${sources[@]}" Tests/Support/LinuxClipboard/Overlay.c \
    $(pkg-config --cflags --libs sdl2 gtk+-3.0 wayland-client wayland-server atk-bridge-2.0 atspi-2 xkbcommon xcb x11) \
    -pthread -lm -o "$out/probe"
for mode in live eof missing primary; do timeout 20 "$out/probe" "$mode"; done
