#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/../../.."
out=$(mktemp -d)
trap 'rm -rf "$out"' EXIT
src=Sources/CRuneAndroid
# dlsym runs exactly once per process, just as on a device.
for api in 24 33 35 36 36_PARTIAL 36_INCREASE_ONLY; do
    flags=(-DAPI="${api%%_*}")
    if [[ $api == *_* ]]; then flags+=("-D${api#*_}"); fi
    "${CC:-cc}" -std=c11 -D_GNU_SOURCE -D__ANDROID__ -I"$src" -I"$src/include" \
        -Wall -Wextra -Werror -rdynamic "${flags[@]}" ${CFLAGS:-} \
        "$src"/Android{PerfHint,FrameTarget}.c Tests/Support/AndroidPerfHint/Probe.c \
        -pthread -ldl -o "$out/test"
    "$out/test"
    echo "Android performance hints $api passed"
done
