#!/usr/bin/env bash
# Rebuild the Swift desktop, standalone WASI and browser math assets together.
# Keep upstream's exact guest bytes on hosts with different Rust source separators.
set -euo pipefail
revision=b6db6aed5a00ec9dd75e065baaad68731487102e
root=$(cd "$(dirname "$0")/.." && pwd)
source_dir=${RUNE_UPSTREAM_DIR:-"$root/../rune"}
output="$root/Sources/RuneKit/Resources/Math"
check=false
usage() {
    echo "Usage: $0 [--source /path/to/anomalyco/rune] [--check] [--out /path/to/math-directory]"
}
while (($#)); do
    case "$1" in
        --source) source_dir=${2:?missing source path}; shift 2 ;;
        --check) check=true; shift ;;
        --out) output=${2:?missing output directory}; shift 2 ;;
        --help|-h) usage; exit ;;
        *) usage >&2; exit 2 ;;
    esac
done

build=$(mktemp -d)
trap 'rm -rf "$build"' EXIT
git -C "$source_dir" archive "$revision" tools/ratex-math-wasm \
    crates/rune-kit-core/assets/math crates/rune-kit-core/src/math/wasm_hash.rs | tar -x -C "$build"
kit="$build/crates/rune-kit-core"
mv "$kit/assets/math" "$build/upstream"
mv "$kit/src/math/wasm_hash.rs" "$build/wasm_hash.rs"
(
    # Pick up the guest's rust-toolchain.toml for the packer and its nested build.
    cd "$build/tools/ratex-math-wasm"
    cargo run --locked --release --manifest-path pack/Cargo.toml
)

assets="$build/upstream"
cmp "$assets/katex-fonts.pack.deflate" "$kit/assets/math/katex-fonts.pack.deflate"
node "$root/scripts/check-math-guest.mjs" "$build"
if ! "$check"; then mkdir -p "$output"; fi
for name in ratex-math.wasm.deflate katex-fonts.pack.deflate FONT_NOTICE.txt OFL.txt; do
    if "$check"; then
        cmp "$assets/$name" "$output/$name"
    else
        install -m 644 "$assets/$name" "$output/$name"
    fi
done
