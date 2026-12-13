#!/usr/bin/env bash
# Package the upstream spell.wasm ABI and Swift's pinned Unicode segmentation
# in a single zero-import guest. Consumers only need the shipped resource.
set -euo pipefail
revision=b6db6aed5a00ec9dd75e065baaad68731487102e
root=$(cd "$(dirname "$0")/.." && pwd)
source_dir=${RUNE_UPSTREAM_DIR:-"$root/../rune"}
assets="$root/Sources/Rune/Resources/Web"
output="$assets/rune-spellbook.wasm"
check=false
usage() {
    echo "Usage: $0 [--source /path/to/anomalyco/rune] [--check] [--out /path/to/spell.wasm]"
}
while (($#)); do
    case "$1" in
        --source) source_dir=${2:?missing source path}; shift 2 ;;
        --check) check=true; shift ;;
        --out) output=${2:?missing output path}; shift 2 ;;
        --help|-h) usage; exit ;;
        *) usage >&2; exit 2 ;;
    esac
done

build=$(mktemp -d)
trap 'rm -rf "$build"' EXIT
git -C "$source_dir" archive "$revision" tools/spell-wasm/src crates/rune-spell/src/wire.rs LICENSE |
    tar -xf - -C "$build"
mkdir -p "$build/swift"
cp -R "$root"/scripts/browser-spellbook/{Cargo.toml,Cargo.lock,src} "$build/swift/"
printf '\n#[path = "../../tools/spell-wasm/src/lib.rs"]\nmod guest;\n' >>"$build/swift/src/lib.rs"
export RUSTUP_TOOLCHAIN=1.99.1
cache=${CARGO_HOME:-"$HOME/.cargo"}
export CARGO_ENCODED_RUSTFLAGS="--remap-path-prefix=$cache=/cargo"$'\x1f'"--remap-path-prefix=$build=/rune"
cargo build --locked --target wasm32-unknown-unknown --release \
    --manifest-path "$build/swift/Cargo.toml" --target-dir "$build/target"
guest="$build/target/wasm32-unknown-unknown/release/rune_spellbook.wasm"
if "$check"; then
    cmp "$guest" "$output"
    cmp "$build/LICENSE" "$assets/rune-spellbook-LICENSE.txt"
else
    mkdir -p "$(dirname "$output")"
    install -m 644 "$guest" "$output"
    if [[ "$output" == "$assets/rune-spellbook.wasm" ]]; then
        install -m 644 "$build/LICENSE" "$assets/rune-spellbook-LICENSE.txt"
    fi
fi
