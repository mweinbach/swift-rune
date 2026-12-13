#!/usr/bin/env bash
set -euo pipefail
here="$(cd "$(dirname "$0")" && pwd)"
root="$(cd "$here/../../.." && pwd)"
tmp="$(mktemp -d)"
server=""
cleanup() {
    if [[ -n "$server" ]]; then
        kill -TERM "$server" 2>/dev/null || true
        wait "$server" 2>/dev/null || true
    fi
    rm -rf "$tmp"
}
trap cleanup EXIT
"${CC:-clang}" -std=c11 -D_POSIX_C_SOURCE=200809L -Wall -Wextra -Werror \
    -I "$root/Sources/CRuneLinux/include" "$here/Probe.c" -o "$tmp/probe" -pthread -ldl
"$tmp/probe"

# Optionally run Swift end-to-end checks with a prebuilt test executable or
# Tests/Support/LinuxAudioInput/run.sh swift test --package-path .
if (($# == 0)); then exit 0; fi
tests=("$@" --filter "LinuxAudioInputTests/privateNullCaptureAndDeviceLoss")
printf 'autospawn = no\n' >"$tmp/client.conf"
printf 'pcm.rune_silence { type null }\n' >"$tmp/null.conf"
: >"$tmp/empty.conf"
export RUNE_AUDIO_INPUT_FIXTURE="$tmp"
export PULSE_CLIENTCONFIG="$tmp/client.conf"
export PULSE_SERVER="unix:$tmp/unavailable"
export ALSA_CONFIG_PATH="$tmp/null.conf"
"${tests[@]}"

if ! command -v pulseaudio >/dev/null; then
    echo "Skipped PulseAudio capture because pulseaudio is unavailable"
    exit 0
fi
mkdir "$tmp/runtime" "$tmp/state"
export PULSE_SERVER="unix:$tmp/server"
export PULSE_RUNTIME_PATH="$tmp/runtime"
export PULSE_STATE_PATH="$tmp/state"
export ALSA_CONFIG_PATH="$tmp/empty.conf"
search_path=()
if [[ -n "${PULSE_MODULE_PATH:-}" ]]; then search_path=(-p "$PULSE_MODULE_PATH"); fi
HOME="$tmp" XDG_RUNTIME_DIR="$tmp" pulseaudio -n "${search_path[@]}" \
    --daemonize=no --exit-idle-time=-1 --disable-shm=yes --use-pid-file=no \
    --high-priority=no --realtime=no --log-target=stderr \
    -L "module-null-sink sink_name=rune_playback rate=48000 channels=2" \
    -L "module-null-source source_name=rune_silence rate=48000 channels=2" \
    -L "module-native-protocol-unix socket=$tmp/server auth-anonymous=1" \
    >"$tmp/pulse.log" 2>&1 &
server=$!
for _ in {1..100}; do
    if [[ -S "$tmp/server" ]] || ! kill -0 "$server" 2>/dev/null; then break; fi
    sleep 0.05
done
if [[ ! -S "$tmp/server" ]]; then
    cat "$tmp/pulse.log" >&2
    exit 1
fi

# Disconnect the private daemon after the stream reports two successful reads.
"${tests[@]}" &
test_pid=$!
while [[ ! -f "$tmp/drop" ]] && kill -0 "$test_pid" 2>/dev/null; do
    sleep 0.02
done
if [[ -f "$tmp/drop" ]]; then
    kill -KILL "$server"
    wait "$server" 2>/dev/null || true
    server=""
fi
wait "$test_pid"
test -f "$tmp/drop"
