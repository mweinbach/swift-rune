#!/usr/bin/env python3
"""Build PSBC v3 assets usable by both Rust Rune and Swift Rune.

Use this script for byte-for-byte reproduction with the Rust compiler.
Swift's precompileModule and precompileModuleStripped also produce portable
PSBC v3 modules and do not require Cargo.
"""
import argparse
import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile


DRIVER = r"""
use std::io::{Read, Write};

fn main() -> Result<(), Box<dyn std::error::Error>> {
    let path = std::env::args().nth(1).ok_or("expected a module path")?;
    let mut source = String::new();
    std::io::stdin().read_to_string(&mut source)?;
    let compile = if std::env::args().nth(2).as_deref() == Some("--strip") {
        rune_psychoscript::precompile_module_stripped
    } else {
        rune_psychoscript::precompile_module
    };
    let bytes = compile(&path, &source).map_err(|error| error.message)?;
    std::io::stdout().write_all(&bytes)?;
    Ok(())
}
"""


def build_driver(root: Path, directory: Path) -> Path:
    # Cargo may have artifacts from builds with several different feature
    # sets. Link the artifact emitted for this invocation.
    result = subprocess.run(
        ["cargo", "build", "--locked", "--no-default-features", "-p", "rune-psychoscript",
         "--features", "compiler", "--message-format=json-render-diagnostics"],
        check=True, cwd=root, stdout=subprocess.PIPE, text=True,
    )
    library = None
    for line in result.stdout.splitlines():
        item = json.loads(line)
        if item.get("reason") == "compiler-artifact" and item["target"]["name"] == "rune_psychoscript":
            library = next(Path(name) for name in item["filenames"] if name.endswith(".rlib"))
    if not library:
        raise RuntimeError("Cargo did not produce the Rune PsychoScript compiler library")
    driver = directory / ("psbc.exe" if os.name == "nt" else "psbc")
    deps = library.parent / "deps" if library.parent.name != "deps" else library.parent
    subprocess.run(
        ["rustc", "--edition=2024", "--extern", f"rune_psychoscript={library}",
         "-L", f"dependency={deps}", "-", "-o", str(driver)],
        cwd=root, check=True, input=DRIVER, text=True,
    )
    return driver


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--upstream", type=Path, default=os.getenv("UPSTREAM_DIR"),
                        help="trusted Rust Rune source checkout matching Swift Rune")
    parser.add_argument("--root", type=Path, default=Path.cwd(), help="script folder containing init.js or init.ts")
    parser.add_argument("--check", action="store_true", help="verify bytecode matches its source")
    parser.add_argument("--packages", action="store_true",
                        help="treat each top-level folder below --root as a separate package")
    parser.add_argument("--strip", action="store_true", help="omit source text from the PSBC payload")
    parser.add_argument("--out", type=Path, required=True, help="asset output directory")
    parser.add_argument("sources", nargs="+", type=Path, help="modules, relative to the script folder")
    args = parser.parse_args()
    if not args.upstream or not (args.upstream / "crates/rune-psychoscript/Cargo.toml").is_file():
        parser.error("provide a trusted Rust Rune checkout with --upstream or UPSTREAM_DIR")
    root, output = args.root.resolve(), args.out.resolve()
    with tempfile.TemporaryDirectory() as tmp:
        driver = build_driver(args.upstream.resolve(), Path(tmp))
        for path in args.sources:
            if path.is_absolute() or ".." in path.parts or path.suffix not in (".js", ".ts", ".jsx", ".tsx"):
                parser.error(f"expected a relative script path, got {path}")
            source = (root / path).resolve()
            dest = (output / (path.as_posix() + ".psbc")).resolve()
            if root not in source.parents or output not in dest.parents:
                parser.error(f"module path escapes its folder: {path}")
            if args.packages and len(path.parts) < 2:
                parser.error(f"missing package folder for {path}")
            name = Path(*path.parts[1:]) if args.packages else path
            data = subprocess.run(
                [str(driver), name.as_posix(), *(["--strip"] if args.strip else [])], check=True,
                input=source.read_bytes(), stdout=subprocess.PIPE,
            ).stdout
            if args.check:
                if not dest.is_file() or dest.read_bytes() != data:
                    parser.error(f"stale bytecode for {path}")
            else:
                dest.parent.mkdir(parents=True, exist_ok=True)
                dest.write_bytes(data)


if __name__ == "__main__":
    try:
        main()
    except (OSError, RuntimeError, subprocess.CalledProcessError) as error:
        sys.exit(str(error))
