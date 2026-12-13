#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/../../.."
out=$(mktemp -d)
trap 'rm -rf "$out"' EXIT
dir=Tests/Support/AndroidRetention
"${CC:-cc}" -std=c11 -D_GNU_SOURCE -D__ANDROID__ -I"$dir" -ISources/CRuneAndroid/include \
    -Wall -Wextra -Werror ${CFLAGS:-} Sources/CRuneAndroid/AndroidRetentionWatch.c "$dir/Probe.c" -o "$out/test"
"$out/test"
