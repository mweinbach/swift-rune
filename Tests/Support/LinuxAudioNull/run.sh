#!/usr/bin/env bash
# Exercise the Linux output backends without connecting to the desktop sound
# server. Pass a prebuilt Swift Testing command as arguments to reuse a build.
set -euo pipefail
here="$(cd "$(dirname "$0")" && pwd)"
root="$(cd "$here/../../.." && pwd)"
if (($#)); then
    tests=("$@")
else
    tests=(swift test --package-path "$root")
fi
run_case() {
    "${tests[@]}" --filter "LinuxAudioNullTests/$1"
}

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
printf 'autospawn = no\n' >"$tmp/client.conf"
printf 'pcm.default { type null }\n' >"$tmp/null.conf"
: >"$tmp/unconfigured.conf"
export PULSE_CLIENTCONFIG="$tmp/client.conf"
export PULSE_SERVER="unix:$tmp/unavailable"
export ALSA_CONFIG_PATH="$tmp/null.conf"

RUNE_LINUX_AUDIO_ALSA_TEST=1 run_case alsaNullFallbackPlaysPausesFlushesAndDrains
# A desktop test binary can already link libasound indirectly. An empty
# configuration exercises the combined OpenFailed path on those hosts too.
ALSA_CONFIG_PATH="$tmp/unconfigured.conf" RUNE_LINUX_AUDIO_MISSING_LIBS_TEST=1 \
    run_case missingLibrariesPreserveSilentOutput

if ! command -v pulseaudio >/dev/null; then
    echo "Skipped PulseAudio null tests because pulseaudio is unavailable"
    exit 0
fi

mkdir "$tmp/runtime" "$tmp/state"
export PULSE_SERVER="unix:$tmp/server"
export PULSE_RUNTIME_PATH="$tmp/runtime"
export PULSE_STATE_PATH="$tmp/state"
search_path=()
if [[ -n "${PULSE_MODULE_PATH:-}" ]]; then search_path=(-p "$PULSE_MODULE_PATH"); fi
HOME="$tmp" XDG_RUNTIME_DIR="$tmp" pulseaudio -n "${search_path[@]}" \
    --daemonize=no --exit-idle-time=-1 --disable-shm=yes --use-pid-file=no \
    --high-priority=no --realtime=no --log-target=stderr \
    -L "module-null-sink sink_name=rune_null rate=48000 channels=2" \
    -L "module-native-protocol-unix socket=$tmp/server auth-anonymous=1" \
    >"$tmp/pulse.log" 2>&1 &
server=$!
for _ in {1..100}; do
    if [[ -S "$tmp/server" ]]; then break; fi
    if ! kill -0 "$server" 2>/dev/null; then break; fi
    sleep 0.05
done
if [[ ! -S "$tmp/server" ]]; then
    cat "$tmp/pulse.log" >&2
    exit 1
fi
RUNE_LINUX_AUDIO_NULL_TEST=1 run_case pulseNullClockPauseResumeFlushAndDrain

# Terminate only the private child above, once the test confirms that its
# clock is advancing. The test checks the loss event and its wake count.
RUNE_LINUX_AUDIO_DROP_MARKER="$tmp/drop" run_case pulseDisconnectReportsOneLoss &
test_pid=$!
while [[ ! -f "$tmp/drop" ]] && kill -0 "$test_pid" 2>/dev/null; do
    sleep 0.01
done
if [[ -f "$tmp/drop" ]]; then
    kill -KILL "$server"
    wait "$server" 2>/dev/null || true
    server=""
fi
wait "$test_pid"
test -f "$tmp/drop"
