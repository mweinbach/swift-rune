#!/usr/bin/env bash
# Linux dependencies: clang, pkg-config, GIO, Wayland client/server,
# Xlib + Xlib-xcb, XCB, dbus-run-session, Xvfb and xauth.
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
linux=$(cd "$here/../../../Sources/CRuneLinux" && pwd)
tmp=$(mktemp -d)
trap 'rm -rf -- "$tmp"' EXIT
flags=(-std=c11 -Wall -Wextra -Werror -pthread -I "$linux" -I "$linux/include")
sources=("$linux/LinuxMenuWindow.c" "$linux/WaylandDisplay.c")
deps=(gio-2.0 wayland-client x11-xcb xcb)
clang "${flags[@]}" "${sources[@]}" "$here/Wayland.c" \
    $(pkg-config --cflags --libs "${deps[@]}" wayland-server) -o "$tmp/Wayland"
clang "${flags[@]}" "${sources[@]}" "$here/Bus.c" "$linux/LinuxMenuBus.c" "$linux/LinuxMenuProtocol.c" \
    $(pkg-config --cflags --libs "${deps[@]}") -o "$tmp/Bus"
export G_DEBUG=fatal-warnings
timeout 20 "$tmp/Wayland"
timeout 20 dbus-run-session -- xvfb-run -a -s "-screen 0 320x240x24 -nolisten tcp" "$tmp/Bus"
