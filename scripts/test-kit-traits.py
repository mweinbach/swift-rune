#!/usr/bin/env python3
"""Verify the public RuneKit component set built by SwiftPM, including omitted types."""

import argparse
import json
from pathlib import Path
import subprocess
import tempfile

ROOT = Path(__file__).resolve().parents[1]
WIDGETS = {
    "AnsiLog": "AnsiLog",
    "Chart": "LineChart<Void>",
    "CodeEditor": "CodeEditor<Void>",
    "MediaViewer": "MediaViewer<Void>",
    "NodeGraph": "NodeGraph<Void>",
    "NumberPad": "NumberPad<Void>",
    "Sortable": "SortableList<Void>",
    "SwipeRow": "SwipeRow<Void, String>",
    "Timeline": "Timeline<Void>",
    "WheelPicker": "WheelPicker<Void, String>",
    "ZoomPan": "Canvas<Void>",
}
PROFILES = {
    "default": ([], set(WIDGETS)),
    "minimal": (["RuneKitCoreOnly"], set()),
    "chart": (["RuneKitCoreOnly", "RuneKitChart"], {"Chart"}),
    "media": (["RuneKitCoreOnly", "RuneKitMediaViewer"], {"MediaViewer", "Timeline", "ZoomPan"}),
    "studio": (["RuneKitCoreOnly", "RuneKitStudio"], set(WIDGETS)),
}


def check(directory, profile):
    # Use the compiler, target and Clang module paths SwiftPM selected, so native
    # platform imports in Rune remain visible without a second package build.
    description = json.loads((directory / "description.json").read_text())
    info = next(
        item for item in description["swiftCommands"].values()
        if item["moduleName"] == "RuneKitCoreTests"
    )
    compiler = [info["executable"], "-typecheck", "-I", info["importPath"]]
    arguments = iter(info["otherArguments"])
    for item in arguments:
        if item in ("-target", "-sdk", "-Xcc", "-F", "-module-cache-path", "-swift-version"):
            compiler.extend((item, next(arguments)))
    _, enabled = PROFILES[profile]
    with tempfile.TemporaryDirectory() as scratch:
        source = Path(scratch) / "WidgetProbe.swift"

        def probe(names):
            lines = [
                "import RuneKit",
                "import RuneKitCore",
                "import RuneHeadless",
                "typealias CoreButton = RuneKitCore.Button<Void>",
                "typealias BareButton = RuneHeadless.Button<Void>",
                "let sameKit: RuneKit.Kit = RuneKitCore.Kit.neutral(dark: false)",
            ]
            for widget in sorted(names):
                lines.append(f"typealias Test{widget} = RuneKitCore.{WIDGETS[widget]}")
            source.write_text("\n".join(lines) + "\n")
            return subprocess.run(compiler + [str(source)], text=True, capture_output=True)

        present = probe(enabled)
        if present.returncode:
            raise SystemExit(present.stderr)
        missing = set(WIDGETS) - enabled
        if missing:
            absent = probe(missing)
            errors = [line for line in absent.stderr.splitlines() if "error:" in line]
            for widget in sorted(missing):
                name = WIDGETS[widget].split("<", 1)[0]
                if absent.returncode == 0 or not any(f"'{name}'" in line for line in errors):
                    raise SystemExit(f"Expected {name} to be absent in {profile}.\n{absent.stderr}")
    print(f"{profile} verified {len(enabled)} included and {len(missing)} omitted widgets", flush=True)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("profiles", nargs="*", metavar="PROFILE",
                        help="default, minimal, chart, media or studio (defaults to all five)")
    parser.add_argument("--bin-path", type=Path,
                        help="reuse an existing SwiftPM build for one matching profile")
    parser.add_argument("--scratch-path", type=Path, help="SwiftPM build directory")
    args = parser.parse_args()
    profiles = args.profiles or list(PROFILES)
    if set(profiles) - PROFILES.keys():
        parser.error("unknown profile")
    if args.bin_path and (len(profiles) != 1 or args.scratch_path):
        parser.error("--bin-path takes one existing profile and no --scratch-path")
    for name in profiles:
        if args.bin_path:
            check(args.bin_path.resolve(), name)
            continue
        build = ["swift", "build", "--target", "RuneKitCoreTests"]
        if args.scratch_path:
            build.extend(["--scratch-path", str(args.scratch_path.resolve())])
        traits, _ = PROFILES[name]
        if traits:
            build.extend(["--traits", ",".join(traits)])
        subprocess.run(build, cwd=ROOT, check=True)
        path = subprocess.check_output(build + ["--show-bin-path"], text=True, cwd=ROOT)
        check(Path(path.strip()), name)


if __name__ == "__main__":
    main()
