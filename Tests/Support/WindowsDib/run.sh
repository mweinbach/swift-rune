#!/usr/bin/env bash
# The same damage, copy and wake reducers that serve the Win32 host.
set -euo pipefail
out=$(mktemp -d)
trap 'rm -rf "$out"' EXIT
"${CC:-clang}" -std=c11 -Wall -Wextra -Werror -ISources/CRuneWin32 "$@" \
    Tests/Support/WindowsDib/Plan.c -o "$out/plan"
"$out/plan"
