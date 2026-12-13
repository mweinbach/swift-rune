#!/usr/bin/env bash
# Compile against the Android SDK. On a desktop JVM, replace only the device
# services used by the probe with deterministic video and stream fixtures.
set -euo pipefail
cd "$(dirname "$0")/../../.."
dir=Tests/Support/AndroidMedia
out=$(mktemp -d)
trap 'rm -rf "$out"' EXIT
jdk="${JAVA_HOME:-$(dirname "$(dirname "$(readlink -f "$(command -v javac)")")")}"
sdk="${ANDROID_JAR:-${ANDROID_HOME:-}/platforms/android-35/android.jar}"
if [[ ! -f "$sdk" ]]; then
    echo 'Set ANDROID_JAR to an Android platform android.jar' >&2
    exit 1
fi
"${CC:-cc}" -std=c11 -D__ANDROID__ -fPIC -shared -pthread -Wall -Wextra -Werror \
    -I"$dir" -ISources/CRuneAndroid/include -I"$jdk/include" -I"$jdk/include/linux" \
    Sources/CRuneAndroid/AndroidMedia.c "$dir/Probe.c" -o "$out/probe.so"
compile=("$jdk/bin/javac" -J-Djava.home="$jdk" -encoding UTF-8 --release 8 -Xlint:-options -d "$out")
"${compile[@]}" -classpath "$sdk" android/src/main/java/dev/rune/RuneMediaPlayer.java
"${compile[@]}" -classpath "$out:$sdk" "$dir/Probe.java" "$dir"/android/*/*.java
"${JAVA:-$jdk/bin/java}" -ea -Xcheck:jni -cp "$out:$sdk" Probe "$out/probe.so"
