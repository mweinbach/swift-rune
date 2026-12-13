#!/bin/sh
# Regenerates Metal libraries, source hashes (manifest.tsv) and artifact hashes (binaries.tsv)
# for Rune, RuneFX, and RuneLight across macOS, iOS, and iOS Simulator:
# - Sources/Rune/Resources/Metal/{macos,ios,ios_sim}/*.metallib
# - Sources/RuneFX/Resources/Metal/{macos,ios,ios_sim}/*.metallib
# - Sources/RuneLight/Resources/Metal/{macos,ios,ios_sim}/*.metallib
#
# Pass --test for a release/CI build. This requires all three SDKs and runs
# the binary freshness and source fallback tests after regenerating resources.
# App builds embed the committed `.metallib` resources via SwiftPM and do not run `xcrun` at build/launch time.
set -eu

cd "$(dirname "$0")/.."

verify=0
case $# in
    0) ;;
    1) case "$1" in
        --test) verify=1 ;;
        --help|-h) echo "usage: $0 [--test]"; exit 0 ;;
        *) echo "usage: $0 [--test]" >&2; exit 2 ;;
    esac ;;
    *) echo "usage: $0 [--test]" >&2; exit 2 ;;
esac

for sdk in macosx iphoneos iphonesimulator; do
    if ! xcrun -sdk "$sdk" --find metal >/dev/null 2>&1 ||
       ! xcrun -sdk "$sdk" --find metallib >/dev/null 2>&1; then
        if [ "$sdk" = macosx ] || [ "$verify" = 1 ]; then
            echo "error: missing $sdk Metal compiler or linker (install Xcode and Metal Toolchain)" >&2
            exit 1
        fi
    fi
done

# Stage outside the package targets on the same volume. A failed compile or
# interrupted release check must leave the committed libraries usable.
tmp="$(mktemp -d "$PWD/.rune-metallib.XXXXXX")"
cleanup() {
    if [ ! -f "$tmp/complete" ]; then
        for module in Rune RuneFX RuneLight; do
            root="Sources/$module/Resources/Metal"
            if [ -d "$tmp/previous/$module" ]; then
                if [ -d "$root" ]; then mv "$root" "$tmp/failed/$module"; fi
                mv "$tmp/previous/$module" "$root"
            fi
        done
    fi
    rm -rf "$tmp"
}
trap cleanup EXIT
trap 'exit 1' HUP INT TERM
mkdir -p "$tmp/previous" "$tmp/failed"

checksums="$tmp/metallib-checksums"
xcrun swiftc -O Sources/Rune/Render/MetallibManifest.swift scripts/generate-metallib-checksums.swift -o "$checksums"

dump_dir="$tmp/dump"
mkdir -p "$dump_dir"

if ! RUNE_DUMP_METALLIB_DIR="$dump_dir" xcrun swift test --filter "dumpBuiltinShadersForPrecompile" >"$tmp/dump.log" 2>&1; then
    cat "$tmp/dump.log" >&2
    exit 1
fi

compile_target() {
    key="$1"
    module="$2"
    committed="Sources/$module/Resources/Metal"
    dest_root="$tmp/built/$module"
    src_dir="$dump_dir/$key"
    if [ ! -d "$src_dir" ]; then
        echo "error: missing dumped MSL directory $src_dir" >&2
        exit 1
    fi

    if [ ! -s "$src_dir/manifest.tsv" ]; then
        echo "error: missing dumped Metal manifest for $module" >&2
        exit 1
    fi
    mkdir -p "$dest_root"
    cp "$src_dir/manifest.tsv" "$dest_root/manifest.tsv"

    for spec in macosx:macos iphoneos:ios iphonesimulator:ios_sim; do
        sdk="${spec%%:*}"
        platform="${spec#*:}"
        flags="$("$checksums" --flags "$platform")"
        air_dir="$tmp/air/$key/$platform"
        out_dir="$dest_root/$platform"
        mkdir -p "$air_dir" "$out_dir"

        if ! xcrun -sdk "$sdk" --find metal >/dev/null 2>&1 ||
           ! xcrun -sdk "$sdk" --find metallib >/dev/null 2>&1; then
            if [ "$verify" = 1 ] || [ "$sdk" = macosx ]; then exit 1; fi
            echo "warning: $sdk unavailable, retaining only unchanged $module binaries" >&2
            # All SDKs share the same source manifest. Never publish a new
            # source hash next to a pre-existing binary built from old MSL.
            if [ -f "$committed/manifest.tsv" ] && [ -f "$committed/binaries.tsv" ] &&
               "$checksums" --check "$committed"; then
                for lib in "$committed/$platform/"*.metallib; do
                    [ -f "$lib" ] || continue
                    name="$(basename "$lib" .metallib)"
                    if awk -v name="$name" '
                        FNR == NR && $1 == name { old = $2 }
                        FNR != NR && $1 == name && $2 == old && length(old) == 16 { ok = 1 }
                        END { exit !ok }' "$committed/manifest.tsv" "$src_dir/manifest.tsv"; then
                        cp "$lib" "$out_dir/"
                    fi
                done
            fi
            continue
        fi

        count=0
        for metal_file in "$src_dir"/*.metal; do
            [ -e "$metal_file" ] || continue
            base="$(basename "${metal_file%.metal}")"
            # shellcheck disable=SC2086
            xcrun -sdk "$sdk" metal $flags -c "$metal_file" -o "$air_dir/$base.air"
            xcrun -sdk "$sdk" metallib "$air_dir/$base.air" -o "$out_dir/$base.metallib"
            if [ "$(head -c 4 "$out_dir/$base.metallib")" != MTLB ]; then
                echo "error: invalid $module/$platform/$base.metallib" >&2
                exit 1
            fi
            count=$((count + 1))
        done
        if [ "$count" -eq 0 ]; then
            echo "error: no MSL sources dumped for $module" >&2
            exit 1
        fi
        echo "compiled $key/$platform ($count metallibs)"
    done
    "$checksums" --write "$dest_root"
}

compile_target rune Rune
compile_target runefx RuneFX
compile_target runelight RuneLight

for module in Rune RuneFX RuneLight; do
    root="Sources/$module/Resources/Metal"
    if [ -d "$root" ]; then mv "$root" "$tmp/previous/$module"; fi
    mv "$tmp/built/$module" "$root"
done

if [ "$verify" = 1 ]; then
    # A second build copies the freshly generated resources into SwiftPM's bundles.
    xcrun swift test --filter 'PrecompiledMetallibTests|RuneFXMetallibTests|RuneLightMetallibTests|MetallibManifestTests'
fi
touch "$tmp/complete"
