#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/../../.."
dir=Tests/Support/AndroidViewBridge
out=$(mktemp -d)
trap 'rm -rf "$out"' EXIT
jdk="${JAVA_HOME:-$(dirname "$(dirname "$(readlink -f "$(command -v javac)")")")}"
"${CC:-cc}" -std=c11 -D__ANDROID__ -fPIC -shared -pthread -Wall -Wextra -Werror \
    -I"$dir" -ISources/CRuneAndroid -ISources/CRuneAndroid/include -I"$jdk/include" -I"$jdk/include/linux" \
    Sources/CRuneAndroid/AndroidBridgeShims.c "$dir/Probe.c" -o "$out/probe.so"
"$jdk/bin/javac" -J-Djava.home="$jdk" -encoding UTF-8 --release 8 -Xlint:-options -d "$out" "$dir/Probe.java"
"${JAVA:-$jdk/bin/java}" -ea -Xcheck:jni -cp "$out" Probe "$out/probe.so"
