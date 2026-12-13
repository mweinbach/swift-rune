#!/usr/bin/env bash
set -eu
cd "$(dirname "$0")"
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
"${CXX:-clang++}" -std=c++17 -Wall -Wextra -Werror "$@" Reducer.cpp -o "$work/reducer"
"$work/reducer"
case $(uname -s) in
    MINGW*|MSYS*|CYGWIN*)
        "${CXX:-clang++}" -std=c++17 -I../../../Sources/CRuneWin32/include "$@" Native.cpp \
            -o "$work/pane.exe" -luser32 -lole32 -luuid
        "$work/pane.exe"
        ;;
esac
