#!/usr/bin/env bash
set -euo pipefail

usage() {
    cat <<EOF
Usage: $0 <swift-sdk> <executable-product> [web options] [swift build options...]
  --out DIR             Stage the browser reactor, shaders, fonts and JS host
  --dual-gpu            Stage WebGPU and WebGL2 entry points and web-loader.mjs
  --no-html             Skip generating or updating the standalone index.html
  --watch               Rebuild on source changes and reload the generated page
  --size                Release with Swift -Osize and wasm-opt -Oz when available
  --opt                 Require wasm-opt -Oz after linking
  --size-report         Report Wasm sections, Swift modules and largest functions
  --report-json         Print the size report as JSON
  --names               Keep the function name section in the deployed artifact
  --dev                 Debug build without size optimizations
EOF
}

if [[ ${1:-} == -h || ${1:-} == --help ]]; then usage; exit 0; fi
if (( $# < 2 )); then usage >&2; exit 2; fi
script_dir=$(cd "$(dirname "$0")" && pwd)
invocation=("$@")
sdk=$1
product=$2
shift 2
dual=false
html=true
watch=false
package=.
scratch=
size=false
opt=false
dev=false
names=false
report=false
json=false
out=
configuration=debug
configuration_arg=false
build_options=()
while (( $# )); do
    case "$1" in
        --out|--out-dir)
            if (( $# < 2 )) || [[ -z $2 ]]; then usage >&2; exit 2; fi
            out=$2; shift 2 ;;
        --dual-gpu|--split-webgl) dual=true; shift ;;
        --no-html) html=false; shift ;;
        --watch) watch=true; shift ;;
        --package-path|--scratch-path|--build-path)
            if (( $# < 2 )) || [[ -z $2 ]]; then usage >&2; exit 2; fi
            build_options+=("$1" "$2"); shift 2 ;;
        --size) size=true; shift ;;
        -c|--configuration)
            if (( $# < 2 )) || [[ -z $2 ]]; then usage >&2; exit 2; fi
            configuration=$2; configuration_arg=true; shift 2 ;;
        --configuration=*)
            configuration=${1#*=}; configuration_arg=true; shift ;;
        --opt) opt=true; shift ;;
        --names) names=true; shift ;;
        --dev) dev=true; shift ;;
        --size-report|--report|--size-report=text|--report=text) report=true; shift ;;
        --report-json|--size-report=json|--report=json) report=true; json=true; shift ;;
        --help|-h) usage; exit 0 ;;
        --) shift; build_options+=("$@"); break ;;
        -Xswiftc|-Xcc|-Xlinker|-Xcxx|-Xbuild-tools-swiftc)
            if (( $# < 2 )); then usage >&2; exit 2; fi
            build_options+=("$1" "$2"); shift 2 ;;
        *) build_options+=("$1"); shift ;;
    esac
done
# SwiftPM options can also be forwarded after an explicit -- separator.
# Ignore option-like strings that are arguments to the compiler or linker.
previous=
for option in ${build_options[@]+"${build_options[@]}"}; do
    case "$previous" in
        -c|--configuration) configuration=$option; previous=; continue ;;
        --package-path) package=$option; previous=; continue ;;
        --scratch-path|--build-path) scratch=$option; previous=; continue ;;
        -Xswiftc|-Xcc|-Xlinker|-Xcxx|-Xbuild-tools-swiftc) previous=; continue ;;
    esac
    case "$option" in
        --configuration=*) configuration=${option#*=} ;;
        --package-path=*) package=${option#*=} ;;
        --scratch-path=*|--build-path=*) scratch=${option#*=} ;;
    esac
    previous=$option
done
if $watch && [[ ${RUNE_WEB_WATCH_BUILD:-} != 1 ]]; then
    exec python3 "$script_dir/watch-web.py" "$script_dir/build-web.sh" "$package" "$out" "$scratch" "${invocation[@]}"
fi
if $dev; then
    size=false
    opt=false
    configuration=debug
    configuration_arg=true
elif $size; then
    configuration=release
    configuration_arg=true
    build_options+=(-Xswiftc -Osize -Xcc -Oz -Xlinker --gc-sections)
    if command -v wasm-opt >/dev/null; then opt=true
    elif ! $opt; then echo "wasm-opt unavailable, using Swift size optimization alone" >&2
    fi
fi
if $opt && ! command -v wasm-opt >/dev/null; then
    echo "Install Binaryen to use --opt" >&2
    exit 2
fi
if $configuration_arg; then build_options+=(-c "$configuration"); fi
# SwiftPM can run with no additional options, including on Apple's Bash 3.2.
set -- ${build_options[@]+"${build_options[@]}"}
swift=(swift)
if [[ $(uname -s) == Darwin ]]; then
    swift=(xcrun swift)
fi
# Layout walks have nested Swift value types and exceed wasm-ld's 64 KiB default stack.
flags=(-Xcc -DRUNE_BROWSER_TEXT -Xswiftc -DRUNE_BROWSER_TEXT
       -Xcc -DRUNE_BROWSER_ASSETS=1 -Xswiftc -DRUNE_BROWSER_ASSETS
       -Xswiftc -Xclang-linker -Xswiftc -mexec-model=reactor -Xlinker -z -Xlinker stack-size=8388608)
# SwiftPM defaults to debug. Keep its symbol names for browser stack traces.
if [[ $configuration == release ]]; then
    # Keep Rune's four-wide geometry and color operations as WebAssembly SIMD and
    # let browser apps specialize Rune's layout and frame code for their state type.
    flags+=(-Xcc -msimd128 -Xswiftc -enable-cmo-everything)
    if $names || $report || $opt; then flags+=(-Xlinker --strip-debug)
    else flags+=(-Xlinker --strip-all)
    fi
fi
exports=(
    __main_void rune_web_enable rune_web_config rune_web_page_effects rune_web_window_title rune_web_window_height rune_web_page rune_web_full_window rune_web_wants_close rune_web_reset_renderer rune_web_buffer rune_web_font_response rune_web_late_font rune_web_fonts_changed rune_web_spelling_changed rune_web_storage_completed
    rune_web_next_wake rune_web_poll_visible rune_web_poll_hidden rune_web_occluded rune_web_live_pending rune_web_event rune_web_field rune_web_cursor rune_web_autoscroll rune_web_click_through rune_web_clipboard rune_web_clipboard_image rune_web_popup rune_web_secondary_claim rune_web_accessibility rune_web_enable_accessibility_patches rune_web_flush_accessibility rune_web_idle_text
    rune_web_cpu_frame rune_web_cpu_rect rune_web_cpu_blit
    rune_web_enable_captures rune_web_capture_requests rune_web_capture_packet rune_web_capture_result
    rune_web_frame rune_web_scene rune_web_outlines rune_web_enable_atlas_patches rune_web_enable_image_pages rune_web_enable_glyph_pages rune_web_enable_cycle_patches rune_web_enable_loop_patches rune_web_cached_layers rune_web_take_gpu_trim rune_web_ui_passes
    rune_web_enable_gpu_pose rune_web_scene_result rune_web_gpu_startup rune_web_gpu_lost rune_web_gpu_ready rune_web_shader_status rune_web_gpu_limits rune_web_restore_device_callbacks
    rune_web_islands rune_web_select_canvas rune_web_island_ready rune_web_island_failed
    rune_web_surface_submission rune_web_surface_complete rune_web_surface_health
    rune_web_surface_next rune_web_surface_push rune_web_surface_clear rune_web_surface_canvas rune_web_surface_error
    rune_web_video_enable rune_web_video_next rune_web_video_event rune_web_video_stream
    rune_web_recorder_next rune_web_recorder_event
    rune_web_lottie_enable rune_web_lottie_next rune_web_lottie_finish
    rune_web_worker_next rune_web_worker_event rune_web_worker_dispose
    rune_web_links rune_web_link_route rune_web_link_result rune_web_share
    rune_web_file_dialog rune_web_file_offer rune_web_file_settle rune_web_file_next rune_web_file_finish
    rune_web_dev_state_key rune_web_dev_state_restore rune_web_dev_state_save
    rune_web_drop_state rune_web_keep_awake rune_web_fullscreen rune_web_print rune_web_scroll_x rune_web_web_images rune_web_native_views rune_web_pointer_lock rune_web_touch_hold_confirm rune_web_touch_activation rune_web_touch_handles
    rune_web_image_enable rune_web_image_next rune_web_image_preflight rune_web_image_apng rune_web_image_frame rune_web_image_finish
    rune_web_dispose
)
if [[ $product == rune-psychoscript-panel ]]; then
    # WASI has no thread CPU clock. Keep the interpreter fast enough for
    # the normal script watchdog even with Swift's debug checks enabled.
    if [[ $configuration == debug ]]; then flags+=(-Xcc -O2); fi
    exports+=(psychoscript_bench psychoscript_bench_data)
elif [[ $product == rune-embed-host ]]; then
    exports+=(rune_embed_buffer rune_embed_configure rune_embed_dispatch rune_embed_drain rune_embed_dropped rune_embed_mounted)
fi
# Only the demo compositors link the additional WebGPU command stream.
flags+=(-Xlinker --export-if-defined=rune_demo_frame)
# Click and permission callbacks exist only in applications linking RuneNotify.
flags+=(-Xlinker --export-if-defined=rune_notify_web_event)
# The Web Speech callback is absent unless the app links RuneSpeech.
flags+=(-Xlinker --export-if-defined=rune_web_speech_event)
# These endpoints exist only in applications that link RuneKit.
for symbol in rune_web_mermaid_ready rune_web_mermaid_reply rune_web_mermaid_measure rune_web_highlights_ready rune_web_highlights_reply rune_web_math_enable rune_web_math_next rune_web_math_event rune_web_math_dispose; do
    flags+=(-Xlinker "--export-if-defined=$symbol")
done
for symbol in "${exports[@]}"; do
    flags+=(-Xlinker "--export=$symbol")
done
# Keep the original SwiftPM invocation (and its output path) for existing callers.
build=("${swift[@]}" build --swift-sdk "$sdk" --product "$product" "${flags[@]}" "$@")
if $json; then "${build[@]}" >&2; else "${build[@]}"; fi
if [[ -z $out ]] && ! $watch && ! $dual && ! $report && ! $opt && ! $size; then exit 0; fi

bin=$("${build[@]}" --show-bin-path)
input="$bin/$product.wasm"
if [[ ! -f $input ]]; then
    echo "No WASI product at $input" >&2
    exit 1
fi
if [[ -z $out ]]; then out="$bin/web/$product"; fi
mkdir -p "$out"
tmp=$(mktemp -d "$out/.rune-build.XXXXXXXX")
trap 'rm -rf "$tmp"' EXIT

analyze_wasm() {
    if command -v node >/dev/null; then node "$script_dir/wasm-size-report.mjs" "$@"
    elif command -v bun >/dev/null; then bun "$script_dir/wasm-size-report.mjs" "$@"
    else python3 "$script_dir/wasm-size-report.py" "$@"
    fi
}

named=$input
if $opt; then
    named="$tmp/optimized.wasm"
    wasm-opt "$input" -Oz -g --all-features -o "$named"
fi
file="$product.wasm"
if $dual; then file=app_bg.wasm; fi
if ! $names && [[ $configuration == release ]] && { $report || $opt; }; then
    analyze_wasm --strip-name "$named" "$tmp/$file"
else
    cp "$named" "$tmp/$file"
fi
# Verify the exact compressed bytes that will be shipped. Build in the
# temporary directory so a failed check leaves the old reactor and pair intact.
# These pins correspond to rune-kit-core/src/math/wasm_hash.rs.
stage_math() {
    local name=$1 expected=$2 digest
    local path="$tmp/math/$name"
    cp "$script_dir/../Sources/RuneKit/Resources/Math/$name" "$path"
    if command -v sha256sum >/dev/null; then
        digest=$(sha256sum < "$path")
    elif command -v shasum >/dev/null; then
        digest=$(shasum -a 256 < "$path")
    else
        digest=$(python3 -c 'import hashlib,sys; print(hashlib.sha256(sys.stdin.buffer.read()).hexdigest())' < "$path")
    fi
    if [[ ${digest%% *} != "$expected" ]]; then
        echo "SHA-256 mismatch for RuneKit math asset $name" >&2
        return 1
    fi
}
if LC_ALL=C grep -aFq 'rune_web_math_enable' "$tmp/$file"; then
    mkdir "$tmp/math"
    stage_math ratex-math.wasm.deflate 8167e4645ef3dd936699b69bed0cb9d3765a9e3dd8cc0c59e6700c02ff6eea4d
    stage_math katex-fonts.pack.deflate b6b5322233648fdfc75db5ba09ce653db71a6cc2bcaf00928eb1bcee4ec84d29
fi

shipped="$out/$file"
mv -f "$tmp/$file" "$shipped"

# Both renderers consume the same Swift scene protocol. Split the browser
# entry points and dynamically import the renderer selected by the loader.
if $dual; then
    ln "$shipped" "$tmp/app-webgl_bg.wasm" || cp "$shipped" "$tmp/app-webgl_bg.wasm"
    mv -f "$tmp/app-webgl_bg.wasm" "$out/app-webgl_bg.wasm"
    for backend in webgpu webgl2; do
        stem=app
        if [[ $backend == webgl2 ]]; then stem=app-webgl; fi
        cat >"$out/$stem.js" <<EOF
import { mountRuneVariant } from './Web/rune-web-variant.mjs';
export default function init(options) {
    return mountRuneVariant('$backend', new URL('./${stem}_bg.wasm', import.meta.url), options);
}
EOF
    done
    cp "$script_dir/web-loader.mjs" "$out/"
fi
for resources in Web GL Fonts; do
    mkdir -p "$out/$resources"
    cp -R "$script_dir/../Sources/Rune/Resources/$resources/." "$out/$resources/"
done
# The legacy Web path and the standard spell.wasm path share one guest.
ln -f "$out/Web/rune-spellbook.wasm" "$out/spell.wasm" ||
    cp "$out/Web/rune-spellbook.wasm" "$out/spell.wasm"
# The reactor fetches this pair lazily. Standalone WASI commands still
# embed it, and products which don't link math need neither file.
if [[ -d "$tmp/math" ]]; then
    mkdir -p "$out/math"
    mv -f "$tmp/math/"*.deflate "$out/math/"
fi
if LC_ALL=C grep -aFq 'rune_web_mermaid_ready' "$shipped"; then
    cp "$script_dir/mermaid/mermaid.wasm" "$out/"
    cp "$script_dir/mermaid/LICENSE" "$out/mermaid-LICENSE"
fi
if LC_ALL=C grep -aFq 'rune_web_highlights_ready' "$shipped"; then
    cp "$script_dir/highlights/highlights.wasm" "$out/"
    cp "$script_dir/highlights/LICENSE.md" "$out/highlights-LICENSE.md"
fi
# The standalone page is optional. Removing the marker transfers ownership
# to the author, including when switching between single and dual builds.
marker='<!-- generated by Swift Rune build-web.sh: delete this line to keep your edits -->'
stamp=
if $watch; then stamp="$(date +%s)-$RANDOM-$$"; fi
if $html; then
    if [[ ! -e $out/index.html ]] || grep -qF "$marker" "$out/index.html"; then
        escaped=$(printf '%s' "$product" | sed 's/&/\&amp;/g;s/"/\&quot;/g;s/</\&lt;/g;s/>/\&gt;/g')
        cat > "$tmp/index.html" <<HTML
<!doctype html>
$marker
<html lang="en">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width,initial-scale=1,viewport-fit=cover">
<meta name="color-scheme" content="light dark">
<title>Rune</title>
<style>
html,body{margin:0;width:100%;height:100%;touch-action:pinch-zoom}
html:has([data-rune-band]),body:has([data-rune-band]){height:auto;touch-action:pan-x pan-y pinch-zoom}
#status{font:16px system-ui;padding:24px}
:focus-visible{outline:2px solid var(--rune-focus,Highlight);outline-offset:2px}
</style>
</head>
<body>
<main id="status" aria-live="polite">Loading…</main>
<script type="module" src="./Web/rune-web-start.mjs" data-product="$escaped" data-dual="$dual" data-stamp="$stamp"></script>
</body>
</html>
HTML
        mv -f "$tmp/index.html" "$out/index.html"
    else
        echo "Kept $out/index.html (custom page)" >&2
    fi
fi
echo "Staged $shipped" >&2
if $report; then
    if $json; then analyze_wasm --wasm "$shipped" --named "$named" --json
    else analyze_wasm --wasm "$shipped" --named "$named"
    fi
fi
if $watch; then
    printf '%s\n' "$stamp" > "$tmp/.stamp"
    mv -f "$tmp/.stamp" "$out/.stamp"
elif [[ -f "$out/.stamp" && ! -L "$out/.stamp" && $(cat "$out/.stamp") =~ ^[0-9]+-[0-9]+-[0-9]+$ ]]; then
    # Retire only stamps we generated. An authored page may still carry
    # its original data-stamp when --no-html or the marker preserves it.
    rm -f "$out/.stamp"
fi
