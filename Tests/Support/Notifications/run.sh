#!/usr/bin/env bash
# Check toast history and the persistent dispatcher on any C++17 host.
set -euo pipefail
cd "$(dirname "$0")"
out=$(mktemp -d)
trap 'rm -rf "$out"' EXIT
threads=(-pthread)
if [[ "${OS:-}" == Windows_NT ]]; then threads=(); fi
for name in WindowsToastHistory WindowsToastRemoval WindowsToastMta; do
    "${CXX:-clang++}" -std=c++17 "${threads[@]}" -Wall -Wextra -Werror "$@" "$name.cpp" -o "$out/$name"
    "$out/$name"
done
if [[ "${OS:-}" == Windows_NT ]]; then
    "${CXX:-clang++}" -std=c++17 -fexceptions "$@" WindowsToastWinRT.cpp -lole32 -lruntimeobject -o "$out/WindowsToastWinRT.exe"
    "$out/WindowsToastWinRT.exe"
fi
