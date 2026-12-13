#!/usr/bin/env bash
# Requires Mesa, a session bus, Xvfb and X11 development headers.
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
if [[ -z ${RUNE_SUBPIXEL_PROBE:-} ]]; then
    swift build --package-path "$here" --product SubpixelOrderProbe
    RUNE_SUBPIXEL_PROBE="$(swift build --package-path "$here" --show-bin-path)/SubpixelOrderProbe"
fi
scratch=$(mktemp -d)
trap 'rm -rf -- "$scratch"' EXIT
cc "$here/Settings.c" -o "$scratch/settings" -lX11
cat >"$scratch/fonts.conf" <<'XML'
<?xml version="1.0"?>
<!DOCTYPE fontconfig SYSTEM "urn:fontconfig:fonts.dtd">
<fontconfig>
  <include>/etc/fonts/fonts.conf</include>
  <match target="font"><edit name="rgba" mode="assign"><const>rgb</const></edit></match>
</fontconfig>
XML
export XDG_RUNTIME_DIR="$scratch" FONTCONFIG_FILE="$scratch/fonts.conf"
export GDK_BACKEND=x11 SDL_VIDEODRIVER=x11 LIBGL_ALWAYS_SOFTWARE=1
unset RUNE_TEXT_SUBPIXEL RUNE_TEXT_PANEL RUNE_TEXT_LCD_FILTER RUNE_TEXT_OLED_SUBPIXEL WAYLAND_DISPLAY
xvfb-run -a -s '-screen 0 800x600x24 +extension GLX' bash -euo pipefail -s -- "$RUNE_SUBPIXEL_PROBE" <<'RUN'
probe=$1
check_order() {
    local setting=$1 expected=$2 ready="$XDG_RUNTIME_DIR/ready"
    rm -f "$ready"
    "$XDG_RUNTIME_DIR/settings" "$setting" "$ready" &
    owner=$!
    trap 'kill "$owner" 2>/dev/null || true' EXIT
    for ((i=0; i<200; i++)); do
        if [[ -e $ready ]]; then break; fi
        sleep 0.01
    done
    [[ -e $ready ]]
    dbus-run-session -- timeout -k 2s 20s "$probe" --font-smoothing windfoil-rgb >"$XDG_RUNTIME_DIR/out"
    cat "$XDG_RUNTIME_DIR/out"
    grep -Fxq "system rgb window $expected" "$XDG_RUNTIME_DIR/out"
    kill "$owner"
    wait "$owner" || true
    trap - EXIT
}
check_order resources bgr
check_order owner flat
check_order numeric flat
check_order truncated bgr
RUN
