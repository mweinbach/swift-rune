#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/../../.."
out=$(mktemp -d)
trap 'rm -rf "$out"' EXIT
javac --release 8 -d "$out" android/src/main/java/dev/rune/RuneContent.java Tests/Support/AndroidContent/Probe.java
java -ea -cp "$out" dev.rune.Probe
