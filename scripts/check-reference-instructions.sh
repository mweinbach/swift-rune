#!/bin/sh
# Run save on the base revision, then check on the candidate with the same
# Linux worker, toolchain and RUNE_REF_BASELINE. The baseline never auto-updates.
set -eu
case "${1:-check}" in save|check) mode=${1:-check} ;; *)
    echo "usage: $0 [save|check]" >&2
    exit 2
esac
[ "$#" -le 1 ] || { echo "usage: $0 [save|check]" >&2; exit 2; }
[ "$(uname -s)" = Linux ] || { echo 'Linux and Valgrind required' >&2; exit 1; }
root=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
baseline=${RUNE_REF_BASELINE:-"$root/.build/rune-ref-instruction-baseline"}
if [ "$mode" = check ] && [ ! -f "$baseline" ]; then
    echo 'Missing baseline. Run save on the base revision first.' >&2
    exit 1
fi
command -v valgrind >/dev/null || { echo 'Valgrind required' >&2; exit 1; }
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
{ uname -m; swift --version; valgrind --version; } > "$tmp/toolchain"
if [ "$mode" = check ]; then
    sed '1d' "$baseline" > "$tmp/expected"
    cmp "$tmp/expected" "$tmp/toolchain" || { echo 'Toolchain changed' >&2; exit 1; }
fi

bin=${RUNE_REF_BIN:-}
if [ -z "$bin" ]; then
    swift build --package-path "$root" -c release --product rune-ref
    bin=$(swift build --package-path "$root" -c release --show-bin-path)/rune-ref
fi
# Collect only the non-inlined function, including callees. The mangled name
# may also carry a Swift optimizer specialization suffix.
valgrind --tool=callgrind --collect-atstart=no '--toggle-collect=*11steadyFrame_*' \
    --callgrind-out-file="$tmp/counts" "$bin" steady-frame
count=$(awk '/^events: Ir$/ { instructions = 1 }
    /^totals: [0-9]+$/ && instructions { print $2 }' "$tmp/counts")
[ "${count:-0}" -gt 0 ] || { echo 'Missing steady-frame instruction count' >&2; exit 1; }
if [ "$mode" = save ]; then
    mkdir -p "$(dirname "$baseline")"
    { echo "$count"; cat "$tmp/toolchain"; } > "$baseline"
    echo "Saved $count instructions"
else
    base=$(head -n 1 "$baseline")
    [ "${base:-0}" -gt 0 ] || { echo 'Invalid instruction baseline' >&2; exit 1; }
    awk -v a="$base" -v b="$count" 'BEGIN {
        printf "%d to %d instructions (%+.3f%%)\n", a, b, (b/a - 1) * 100
        if (b * 1000 > a * 1005) exit 1
    }'
fi
