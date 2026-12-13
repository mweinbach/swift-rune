#!/usr/bin/env bash
# The file choosers and pointer motions run on a disposable X11 server.
set -euo pipefail
root=$(cd "$(dirname "$0")/../../.." && pwd)
cd "$root"
scratch=$(mktemp -d)
trap 'if [[ -n "${server:-}" ]]; then kill "$server" 2>/dev/null || true; wait "$server" || true; fi; rm -rf "$scratch"' EXIT
linux=Sources/CRuneLinux
service=Sources/CRuneDesktopServices
flags=(-std=gnu11 -Wall -Wextra -Werror -Wno-unused-parameter -ffunction-sections -Wl,--gc-sections)
"${CC:-clang}" "${flags[@]}" -I "$linux/include" -I "$linux" -I Sources/CRuneNotify/include \
    -I Sources/CRuneGPUSelection/include \
    "$linux"/{LinuxOverlay,RuneLinux,LinuxWaylandTextInput,X11Pointer,X11ResizeSync}.c \
    Sources/CRuneGPUSelection/LinuxDevice.c Tests/Support/LinuxOverlay/FollowPointer.c \
    $(pkg-config --cflags --libs gtk+-3.0 sdl2 egl xi xtst xext x11 wayland-client wayland-egl) \
    -lm -ldl -o "$scratch/follow"
"${CC:-clang}" "${flags[@]}" -I Sources/CRuneLinuxA11y/include -I "$service/include" -I "$service" \
    "$service"/{linux,storage,portal_picker,GtkAccessibility}.c Sources/CRuneLinuxA11y/{Accessibility,GLibWake}.c Tests/Support/PortalFileDialogs/Cancel.c \
    $(pkg-config --cflags --libs gtk+-3.0 sdl2 x11 atk-bridge-2.0 atspi-2) -lm -o "$scratch/dismiss"
Xvfb -nolisten tcp -screen 0 800x600x24 -displayfd 3 3>"$scratch/display" &
server=$!
for _ in {1..80}; do [[ -s "$scratch/display" ]] && break; sleep 0.05; done
read -r display < "$scratch/display"
[[ "$display" =~ ^[0-9]+$ ]]
unset WAYLAND_DISPLAY
export DISPLAY=":$display" SDL_VIDEODRIVER=x11 GDK_BACKEND=x11 GSETTINGS_BACKEND=memory
export GTK_USE_PORTAL=0 NO_AT_BRIDGE=1 HOME="$scratch" XDG_CONFIG_HOME="$scratch/config"
export DBUS_SESSION_BUS_ADDRESS="unix:path=$scratch/no-bus"
timeout 15 "$scratch/follow" --private-display
timeout 15 "$scratch/dismiss" --private-display
