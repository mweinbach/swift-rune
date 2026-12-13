#!/usr/bin/env python3
"""Audit upstream anomalyco/rune changes and map them to swift-rune targets."""

import argparse
import codecs
import json
import os
import re
import subprocess
import sys
from collections import defaultdict


RUST_PUB_RE = re.compile(
    r"^[+-]\s*(?:pub(?:\([^)]*\))?\s+)?(?:async\s+)?(?:unsafe\s+)?(?:const\s+)?"
    r"(fn|struct|enum|trait|type|mod|const|static)\s+([A-Za-z_][A-Za-z0-9_]*)"
)
RUST_STRICT_PUB_RE = re.compile(
    r"^[+-]\s*pub(?:\([^)]*\))?\s+(?:async\s+)?(?:unsafe\s+)?(?:const\s+)?"
    r"(fn|struct|enum|trait|type|mod)\s+([A-Za-z_][A-Za-z0-9_]*)"
)
WGSL_ENTRY_RE = re.compile(
    r"^[+-]\s*(?:@(vertex|fragment|compute)[^\n]*\s*)?fn\s+([A-Za-z_][A-Za-z0-9_]*)"
)


def run_git(repo: str, args: list[str]) -> str:
    res = subprocess.run(
        ["git", "-C", repo, *args],
        capture_output=True,
        text=True,
        check=False,
    )
    if res.returncode != 0:
        raise RuntimeError(f"git {' '.join(args)} failed: {res.stderr.strip()}")
    return res.stdout


def load_json(path: str) -> dict:
    with open(path, "r", encoding="utf-8") as f:
        return json.load(f)


# Keep in sync with RuneParityCLI/RustScanner.swift.
SOURCE_SUFFIXES = (
    ".rs", ".wgsl", ".js", ".mjs", ".ts", ".tsx", ".wasm", ".metallib", ".dxbc",
    ".kt", ".java", ".swift", ".h", ".hpp", ".c", ".cpp", ".m", ".mm", ".py", ".sh", ".ps1",
)


def build_lookup(umap: dict):
    """Match individual files before the nearest enclosing executable or crate."""
    modules, owners = {}, {}
    crates = umap.get("crates", []) + umap.get("themes", [])
    for entry in crates:
        prefix = entry["upstreamPath"].rstrip("/")
        owners[prefix] = entry
        for module in entry.get("moduleMappings", []):
            path = module["upstream"]
            modules[path if path.startswith(prefix + "/") else prefix + "/" + path] = module
    for key in ("examples", "crateExamples", "extraBins"):
        for entry in umap.get(key, []):
            owners[entry["upstreamPath"].rstrip("/")] = entry
    for module in umap.get("extraMappings", []):
        modules[module["upstream"]] = module
    explicit = {
        entry["upstreamPath"].rstrip("/") for entry in crates
        if umap.get("version", 1) >= 2 or entry.get("moduleMappings")
    }
    return modules, owners, explicit


def map_changed_file(path: str, modules, owners, explicit):
    module = modules.get(path)
    prefix = path
    while prefix and prefix not in owners:
        prefix = prefix.rpartition("/")[0]
    entry = owners.get(prefix, {})
    mapped = entry.get("status") != "missing"
    if module is not None:
        mapped = mapped and module.get("status") != "missing"
        files = module["swift"]
    else:
        mapped = mapped and bool(entry) and not (
            prefix in explicit and path.lower().endswith(SOURCE_SUFFIXES)
        )
        files = [entry["swiftPath"]] if entry.get("swiftPath") else []
    target = (module or {}).get("swiftTarget") or entry.get("swiftTarget")
    return {
        "swiftTarget": target or ("(unassigned)" if mapped or entry else "(unmapped)"),
        "testTarget": (module or {}).get("testTarget") or entry.get("testTarget") or "",
        "swiftFiles": files,
        "mapped": mapped,
    }


def matches_filter(crate_filter, path, target):
    if not crate_filter:
        return True
    root = "/".join(path.split("/")[:2])
    return crate_filter in (target, root, root.rsplit("/", 1)[-1])


def scan_unmapped(upstream: str, swift_root: str, umap: dict, crate_filter: str | None):
    lookup = build_lookup(umap)
    modules, owners, _ = lookup
    unmapped_crates, unmapped_examples, unmapped_files = [], [], []
    missing_mappings, swift_paths = set(), set()
    status_counts = defaultdict(int)
    ignored = {"target", "node_modules"}
    for section in ("crates", "themes", "examples", "tools"):
        base = os.path.join(upstream, section)
        for folder, dirs, files in os.walk(base):
            dirs[:] = sorted(d for d in dirs if d not in ignored and not d.startswith("."))
            if folder == base and section != "tools":
                for name in dirs:
                    path = section + "/" + name
                    if path not in owners and matches_filter(crate_filter, path, None):
                        (unmapped_examples if section == "examples" else unmapped_crates).append(path)
            for name in files:
                if name.startswith(".") or not name.lower().endswith(SOURCE_SUFFIXES):
                    continue
                path = os.path.relpath(os.path.join(folder, name), upstream).replace(os.sep, "/")
                info = map_changed_file(path, *lookup)
                if not info["mapped"] and matches_filter(crate_filter, path, info["swiftTarget"]):
                    unmapped_files.append(path)

    for path, entry in owners.items():
        if not matches_filter(crate_filter, path, entry.get("swiftTarget")):
            continue
        if entry.get("swiftPath"):
            swift_paths.add(entry["swiftPath"])
        swift_paths.update(entry.get("swiftOnly", []))
        if entry.get("status") == "missing":
            missing_mappings.add(path)
    for path, module in modules.items():
        if crate_filter and not matches_filter(crate_filter, path, map_changed_file(path, *lookup)["swiftTarget"]):
            continue
        if module.get("status"):
            status_counts[module["status"]] += 1
        if module.get("status") == "missing":
            missing_mappings.add(path)
        swift_paths.update(module["swift"])
    return {
        "unmappedCrates": sorted(unmapped_crates),
        "unmappedFiles": sorted(unmapped_files),
        "unmappedExamples": sorted(unmapped_examples),
        "missingSwiftPaths": sorted(sw for sw in swift_paths if not os.path.exists(os.path.join(swift_root, sw))),
        "missingMappings": sorted(missing_mappings),
        "statusBreakdown": dict(sorted(status_counts.items())),
    }


def changed_paths(upstream: str, revision_range: str):
    fields = iter(run_git(upstream, ["diff", "--name-status", "-z", revision_range]).split("\0"))
    for status in fields:
        if not status:
            break
        path = next(fields)
        if status.startswith(("R", "C")):
            path = next(fields)
        yield status, path


def extract_symbols(upstream: str, since: str, to_ref: str, files: list[str]) -> dict[str, list[dict]]:
    if not files:
        return {}
    diff_text = run_git(upstream, ["diff", "--unified=0", f"{since}..{to_ref}", "--", *files])
    symbols_by_file: dict[str, list[dict]] = defaultdict(list)
    old_file = current_file = None
    seen = set()

    for line in diff_text.splitlines():
        if line.startswith("diff --git "):
            current_file = None
            old_file = None
            continue
        if line.startswith(("--- ", "+++ ")):
            path = line[4:].split("\t", 1)[0]
            if path.startswith('"') and path.endswith('"'):
                # Git C-quotes tabs, newlines and octal-escaped UTF-8 bytes.
                path = os.fsdecode(codecs.escape_decode(path[1:-1].encode())[0])
            if line.startswith("--- "):
                old_file = path.removeprefix("a/")
            else:
                current_file = old_file if path == "/dev/null" else path.removeprefix("b/")
            continue
        if current_file is None:
            continue
        if line.startswith(("+++", "---", "@@")):
            continue
        if not line.startswith(("+", "-")):
            continue

        change = "added" if line.startswith("+") else "removed"
        if current_file.endswith(".wgsl"):
            m = WGSL_ENTRY_RE.match(line)
            if m:
                kind = f"wgsl:{m.group(1) or 'fn'}"
                name = m.group(2)
                key = (current_file, change, kind, name)
                if key not in seen:
                    seen.add(key)
                    symbols_by_file[current_file].append(
                        {"change": change, "kind": kind, "name": name}
                    )
        else:
            m = RUST_STRICT_PUB_RE.match(line)
            if m:
                kind, name = m.group(1), m.group(2)
                key = (current_file, change, kind, name)
                if key not in seen:
                    seen.add(key)
                    symbols_by_file[current_file].append(
                        {"change": change, "kind": kind, "name": name}
                    )
    return dict(symbols_by_file)


def main():
    script_dir = os.path.dirname(os.path.abspath(__file__))
    default_map = os.path.abspath(os.path.join(script_dir, "..", "references", "upstream-map.json"))
    default_swift_root = os.path.abspath(os.path.join(script_dir, "..", "..", "..", ".."))

    parser = argparse.ArgumentParser(description="Audit upstream anomalyco/rune delta vs swift-rune.")
    parser.add_argument("--upstream", required=True, help="Path to upstream anomalyco/rune git clone")
    parser.add_argument("--since", help="Base commit SHA (defaults to syncedCommit in .upstream-sync.json)")
    parser.add_argument("--to", default="HEAD", help="Target git ref (default: HEAD)")
    parser.add_argument("--crate", help="Filter to a specific crate or Swift target")
    parser.add_argument("--symbols", action="store_true", help="Extract added/removed Rust pub & WGSL symbols")
    parser.add_argument("--json", action="store_true", help="Output machine-readable JSON")
    parser.add_argument("--map", default=default_map, help="Path to upstream-map.json")
    parser.add_argument("--swift-root", default=default_swift_root, help="Path to swift-rune repo root")
    args = parser.parse_args()

    umap = load_json(args.map)
    sync_file = os.path.join(args.swift_root, ".upstream-sync.json")
    since = args.since
    if not since and os.path.exists(sync_file):
        since = load_json(sync_file).get("syncedCommit")

    head_sha = run_git(args.upstream, ["rev-parse", args.to]).strip()
    unmapped_report = scan_unmapped(args.upstream, args.swift_root, umap, args.crate)

    lookup = build_lookup(umap)

    commits = []
    changed_files = []
    symbols_by_file = {}
    checklist_by_target: dict[str, dict] = {}

    if since:
        log_out = run_git(args.upstream, ["log", "--oneline", f"{since}..{args.to}"]).strip()
        if log_out:
            commits = log_out.splitlines()
        for status, rel_path in changed_paths(args.upstream, f"{since}..{args.to}"):
            info = map_changed_file(rel_path, *lookup)
            if not matches_filter(args.crate, rel_path, info["swiftTarget"]):
                continue
            changed_files.append({"status": status, "upstream": rel_path, **info})
            target = info["swiftTarget"]
            bucket = checklist_by_target.setdefault(
                target,
                {
                    "swiftTarget": target,
                    "testTarget": info["testTarget"],
                    "upstreamFiles": [],
                    "swiftFiles": set(),
                },
            )
            bucket["upstreamFiles"].append({"status": status, "path": rel_path})
            for sf in info["swiftFiles"]:
                bucket["swiftFiles"].add(sf)

        if args.symbols and changed_files:
            code_files = [
                c["upstream"] for c in changed_files if c["upstream"].endswith((".rs", ".wgsl"))
            ]
            symbols_by_file = extract_symbols(args.upstream, since, args.to, code_files)

    checklist = []
    for target, data in sorted(checklist_by_target.items()):
        test_cmd = (
            f"xcrun swift test --filter {data['testTarget']}"
            if data["testTarget"]
            else "(build/run executable target)"
        )
        checklist.append(
            {
                "swiftTarget": target,
                "testTarget": data["testTarget"],
                "testCommand": test_cmd,
                "swiftFiles": sorted(data["swiftFiles"]),
                "upstreamFiles": data["upstreamFiles"],
            }
        )

    result = {
        "upstream": args.upstream,
        "since": since,
        "to": head_sha,
        "commitsAhead": len(commits),
        "commits": commits,
        "mappingAudit": unmapped_report,
        "changedFiles": changed_files,
        "symbols": symbols_by_file,
        "portingChecklist": checklist,
    }

    if args.json:
        print(json.dumps(result, indent=2))
        return

    print("=== Upstream Parity & Delta Audit ===")
    print(f"Upstream : {args.upstream}")
    print(f"Range    : {since or '(none)'} .. {head_sha}")
    print(f"Commits  : {len(commits)}")
    print("")
    print("--- Mapping Coverage ---")
    print(f"Unmapped crates/themes : {len(unmapped_report['unmappedCrates'])}")
    for c in unmapped_report["unmappedCrates"]:
        print(f"  - {c}")
    print(f"Unmapped src files     : {len(unmapped_report['unmappedFiles'])}")
    for f in unmapped_report["unmappedFiles"][:30]:
        print(f"  - {f}")
    print(f"Unmapped examples      : {len(unmapped_report['unmappedExamples'])}")
    for ex in unmapped_report["unmappedExamples"]:
        print(f"  - {ex}")
    print(f"Missing Swift paths    : {len(unmapped_report['missingSwiftPaths'])}")
    for mp in unmapped_report["missingSwiftPaths"]:
        print(f"  - {mp}")
    if unmapped_report.get("statusBreakdown"):
        summary = ", ".join(f"{k}={v}" for k, v in unmapped_report["statusBreakdown"].items())
        print(f"Mapping statuses       : {summary}")
    if unmapped_report.get("missingMappings"):
        print(f"Missing mappings       : {len(unmapped_report['missingMappings'])}")
        for mm in unmapped_report["missingMappings"][:30]:
            print(f"  - {mm}")
        if len(unmapped_report["missingMappings"]) > 30:
            print(f"  ... ({len(unmapped_report['missingMappings']) - 30} more)")

    if commits:
        print("")
        print("--- Commits ---")
        for c in commits[:30]:
            print(f"  {c}")

    if checklist:
        print("")
        print("--- Per-Target Swift Porting Checklist ---")
        for item in checklist:
            print(f"[{item['swiftTarget']}] -> {item['testCommand']}")
            for sf in item["swiftFiles"]:
                print(f"  Swift   : {sf}")
            for uf in item["upstreamFiles"]:
                print(f"  Upstream: ({uf['status']}) {uf['path']}")
                for sym in symbols_by_file.get(uf["path"], []):
                    print(f"    * {sym['change']} {sym['kind']} {sym['name']}")
    elif since:
        print("")
        print("No changed upstream files in range.")


if __name__ == "__main__":
    main()
