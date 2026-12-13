#!/usr/bin/env bash
# Regenerate the optional standalone browser guest from a local Rune clone.
# SwiftPM, native applications and consumers of the packaged guest need no Rust installation.
set -euo pipefail

revision=f2e1580ed65a896b214b4c039e051a341de573f1
toolchain=1.99.1
source_dir=${RUNE_UPSTREAM_DIR:-}
assets="$(cd "$(dirname "$0")" && pwd)/mermaid"
output="$assets/mermaid.wasm"
check=false
usage() {
    echo "Usage: $0 --source /path/to/anomalyco/rune [--check] [--out /path/to/mermaid.wasm]"
}
while (($#)); do
    case "$1" in
        --source) source_dir=${2:?missing source path}; shift 2 ;;
        --check) check=true; shift ;;
        --out) output=${2:?missing output path}; shift 2 ;;
        --help|-h) usage; exit 0 ;;
        *) usage >&2; exit 2 ;;
    esac
done
if [[ -z "$source_dir" ]]; then usage >&2; exit 2; fi

build=$(mktemp -d)
trap 'rm -rf "$build"' EXIT
# Archive the pinned revision so edits in the caller's working copy cannot
# change the result. The guest depends only on its own standalone Rune shim.
git -C "$source_dir" archive "$revision" tools/mermaid-wasm crates/rune-mermaid/src LICENSE |
    tar -xf - -C "$build"
export RUSTUP_TOOLCHAIN="$toolchain"
export RUSTFLAGS="--remap-path-prefix=$build=/rune -C link-arg=--max-memory=67108864"
cargo build --offline --locked --release --target wasm32-unknown-unknown \
    --manifest-path "$build/tools/mermaid-wasm/Cargo.toml" --target-dir "$build/target"
guest="$build/target/wasm32-unknown-unknown/release/mermaid_wasm.wasm"
if "$check"; then
    cmp "$guest" "$output"
    cmp "$build/LICENSE" "$assets/LICENSE"
else
    mkdir -p "$(dirname "$output")"
    install -m 644 "$guest" "$output"
    if [[ "$output" == "$assets/mermaid.wasm" ]]; then
        install -m 644 "$build/LICENSE" "$assets/LICENSE"
    fi
fi
