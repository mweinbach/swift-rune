#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")"
gl=../../../Sources/CRuneGL
out=$(mktemp -d)
trap 'rm -rf "$out"' EXIT
"${CC:-clang}" -std=c11 -Wall -Wextra -Werror "$@" -I"$gl" -I"$gl/include" \
    main.c "$gl/pass_timer.c" -o "$out/timer"
"$out/timer"
