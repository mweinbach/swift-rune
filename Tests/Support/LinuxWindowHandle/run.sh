#!/usr/bin/env bash
# Run on Linux with SDL2, OpenGL, Wayland, X11/Xi/Xext/Xrandr/XTest/Xlib-xcb/xcb-shm, clang,
# pkg-config, Xvfb and Weston. With Sway and Python 3 it also checks the tiler's
# placement decision. To check the Swift builder, set RUNE_FLOAT_APP to the
# FloatApp executable from swift build --package-path Tests/Support/LinuxWindowHandle.
# Install twm to exercise a reparented X11 window.
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
root=$(cd "$here/../../.." && pwd)
scratch=$(mktemp -d)
trap 'rm -rf -- "$scratch"' EXIT

clock=(-std=c11 -Wall -Wextra -Werror -I "$root/Sources/CRuneDesktopServices/include")
clang "${clock[@]}" "$here/Clock.c" "$root/Sources/CRuneDesktopServices/clock_linux.c" -o "$scratch/Clock"
"$scratch/Clock"
clang "${clock[@]}" -D_POSIX_C_SOURCE=200809L "$here/Clock.c" -o "$scratch/InlineClock"
"$scratch/InlineClock"

clang -std=c11 -Wall -Wextra -Werror -I "$root/Sources/CRuneDesktopServices/include" \
    -I "$root/Sources/CRuneDesktopServices" "$here/WaylandPointer.c" \
    "$root/Sources/CRuneDesktopServices/wayland_pointer.c" \
    $(pkg-config --cflags --libs wayland-client) -o "$scratch/WaylandPointer"
"$scratch/WaylandPointer"
clang -std=c11 -Wall -Wextra -Werror -I "$root/Sources/CRuneLinux/include" \
    "$here/WaylandTextInput.c" -pthread "$root/Sources/CRuneLinux/WaylandDisplay.c" $(pkg-config --cflags --libs sdl2 wayland-client wayland-server) \
    -o "$scratch/WaylandTextInput"
"$scratch/WaylandTextInput"
clang -std=c11 -Wall -Wextra -Werror -I "$root/Sources/CRuneDesktopServices" \
    "$here/WaylandWheel.c" $(pkg-config --cflags wayland-client) -o "$scratch/WaylandWheel"
"$scratch/WaylandWheel"
clang -std=c11 -Wall -Wextra -Werror -I "$root/Sources/CRuneDesktopServices/include" \
    "$here/WaylandExport.c" -I "$root/Sources/CRuneLinux/include" "$root/Sources/CRuneLinux/WaylandDisplay.c" "$root/Sources/CRuneDesktopServices/wayland_export.c" \
    $(pkg-config --cflags --libs wayland-client sdl2) -pthread -o "$scratch/WaylandExport"
"$scratch/WaylandExport"

clang -std=c11 -D_POSIX_C_SOURCE=200809L -Wall -Wextra -Werror \
    -I "$root/Sources/CRuneLinux/include" "$here/DisplayIdentity.c" "$root/Sources/CRuneLinux/Displays.c" \
    $(pkg-config --cflags --libs sdl2 x11 wayland-client) -ldl -o "$scratch/DisplayIdentity"

clang -std=c11 -Wall -Wextra -Werror -I "$root/Sources/CRuneLinux/include" \
    "$here/DesktopPointer.c" "$root/Sources/CRuneLinux/"{X11DesktopPointer,X11Minimized}.c \
    $(pkg-config --cflags --libs x11 xtst xcb) -pthread -o "$scratch/DesktopPointer"
if command -v python3 >/dev/null; then
    python3 "$here/pointer-disconnect.py" "$scratch/DesktopPointer"
fi

clang -std=c11 -Wall -Wextra -Werror -I "$root/Sources/CRuneLinux/include" \
    "$here/NativeView.c" -pthread "$root/Sources/CRuneLinux/WaylandDisplay.c" "$root/Sources/CRuneLinux/LinuxNativeView.c" \
    $(pkg-config --cflags --libs x11 xext xcb wayland-client) -pthread -o "$scratch/NativeView"

# The probes exercise the same host objects. Compile that code once so
# every fixture tests the same implementation, even on a busy builder.
deps=(sdl2 gl egl wayland-egl wayland-client x11 xext xi x11-xcb xcb xcb-shm xtst)
host_flags=(-std=c11 -D_POSIX_C_SOURCE=200809L -Wall -Wextra -Werror -pthread
    -I "$root/Sources/CRuneLinux/include" -I "$root/Sources/CRuneNotify/include"
    $(pkg-config --cflags "${deps[@]}"))
host_libs=($(pkg-config --libs "${deps[@]}") -ldl -lm)
(
    cd "$scratch"
    clang "${host_flags[@]}" -c \
        "$root/Sources/CRuneLinux/"{RuneLinux,WaylandDisplay,LinuxWaylandTextInput,LinuxCPUFrames,X11CPUUpload,EmbedEGL,X11Pointer,X11ResizeSync,LinuxWindowChrome,LinuxWindowGeometry,LinuxNotificationWindow}.c \
        "$root/Sources/CRuneNotify/LinuxWindowFocus.c"
)
for fixture in Probe Reparent Float Alpha ResizeSync Chrome Pointer AppIcon AppIdentity WaylandReveal WaylandGeometry WaylandDisplayWake; do
    clang "${host_flags[@]}" "$here/$fixture.c" "$scratch"/*.o "${host_libs[@]}" -o "$scratch/$fixture"
done

xvfb-run -a -s '-screen 0 800x600x24 +extension GLX' bash -euo pipefail -s -- "$scratch" "$here" <<'SERVERS'
export XDG_RUNTIME_DIR=$1
export SDL_VIDEODRIVER=x11
RUNE_TEST_PRIVATE_DISPLAY=1 "$1/DisplayIdentity"
RUNE_TEST_PRIVATE_DISPLAY=1 "$1/NativeView"
RUNE_TEST_PRIVATE_DISPLAY=1 "$1/DesktopPointer"
"$1/AppIcon"
"$1/AppIdentity"
"$1/Pointer"
"$1/Alpha"
"$1/ResizeSync"
"$1/Chrome"
"$1/WaylandGeometry"
"$1/Float"
if [[ $EUID != 0 ]] && command -v sway >/dev/null && command -v swaymsg >/dev/null; then
    python3 "$2/float-sway.py" "$1/Float"
    python3 "$2/geometry-sway.py" "$1/WaylandGeometry"
    if [[ -n ${RUNE_FLOAT_APP:-} ]]; then python3 "$2/float-sway.py" "$RUNE_FLOAT_APP"; fi
fi
"$1/Reparent"
"$1/Probe"
if command -v twm >/dev/null; then
    printf '%s\n' RandomPlacement 'BorderWidth 5' 'TitleFont "fixed"' 'MenuFont "fixed"' 'ResizeFont "fixed"' \
        'IconFont "fixed"' 'IconManagerFont "fixed"' > "$1/twmrc"
    twm -f "$1/twmrc" > "$1/twm.log" 2>&1 &
    wm=$!
    trap 'kill "$wm" 2>/dev/null || true' EXIT
    RUNE_TEST_DECORATED=1 "$1/Probe"
    kill "$wm"
    wait "$wm" || true
    trap - EXIT
fi
export WAYLAND_DISPLAY=rune-window-handle
weston -B x11 --renderer=pixman --shell=desktop-shell.so --no-config --width=320 --height=200 \
    --socket="$WAYLAND_DISPLAY" --idle-time=0 --log="$1/weston.log" &
weston=$!
trap 'kill "$weston" 2>/dev/null || true; wait "$weston" || true' EXIT
for ((i=0; i<100; i++)); do
    [[ -S $XDG_RUNTIME_DIR/$WAYLAND_DISPLAY ]] && break
    sleep 0.05
done
output=$(sed -n 's/.*window id \([0-9]*\)$/\1/p' "$1/weston.log" | head -1)
[[ -n $output ]]
SDL_VIDEODRIVER=wayland "$1/Probe" "$output"
SDL_VIDEODRIVER=wayland "$1/Float"
SDL_VIDEODRIVER=wayland "$1/WaylandReveal"
SDL_VIDEODRIVER=wayland "$1/WaylandGeometry"
SDL_VIDEODRIVER=wayland "$1/WaylandDisplayWake"
SDL_VIDEODRIVER=wayland "$1/Chrome"
WAYLAND_DEBUG=client SDL_VIDEODRIVER=wayland "$1/AppIdentity" 2>"$1/identity.log"
for name in First Second; do
    [[ $(grep -Fc "set_app_id(\"dev.example.$name\")" "$1/identity.log") -eq 2 ]]
done
RUNE_TEST_PRIVATE_DISPLAY=1 SDL_VIDEODRIVER=wayland "$1/DisplayIdentity"
RUNE_TEST_PRIVATE_DISPLAY=1 SDL_VIDEODRIVER=wayland "$1/NativeView"
SERVERS
