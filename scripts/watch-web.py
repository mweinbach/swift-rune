"""Rebuild Swift Rune's browser app on changes to local SwiftPM inputs."""

import json
import os
from pathlib import Path
import subprocess
import sys
import time


def package_inputs(roots):
    """Follow local dependencies without resolving remote packages or parsing Swift."""
    pending = set(roots)
    packages = set()
    trees = set()
    swift = ['xcrun', 'swift'] if sys.platform == 'darwin' else ['swift']
    while pending:
        root = pending.pop()
        if root in packages:
            continue
        packages.add(root)
        # Keep the usual inputs live even while a manifest has errors.
        trees.update(root / name for name in ('Sources', 'Source', 'src', 'srcs', 'Plugins', 'scripts'))
        if not (root / 'Package.swift').is_file():
            continue
        try:
            manifest = json.loads(subprocess.check_output(
                swift + ['package', '--package-path', str(root), 'dump-package'],
                stderr=subprocess.DEVNULL))
        except (OSError, subprocess.CalledProcessError, ValueError):
            continue  # The build itself will report manifest errors.
        for target in manifest.get('targets', []):
            if target.get('type') != 'test' and target.get('path') is not None:
                trees.add((root / target['path']).resolve())
        for dep in manifest.get('dependencies', []):
            for local in dep.get('fileSystem', []):
                pending.add((root / local['path']).resolve())
    # Some packages explicitly declare every target under Sources.
    return packages, {tree for tree in trees if trees.isdisjoint(tree.parents)}


def snapshot(inputs, excluded):
    """Include additions, removals and edits during a build. Skip generated files."""
    packages, trees = inputs
    seen = {}

    def add(path):
        try:
            stat = path.stat()
        except OSError:
            return  # Deleted between walk and stat.
        seen[path] = (stat.st_mtime_ns, stat.st_size)

    for root in packages:
        add(root / 'Package.swift')
        add(root / 'Package.resolved')
        for manifest in root.glob('Package@swift-*.swift'):
            add(manifest)
    for tree in trees:
        if tree in excluded or not excluded.isdisjoint(tree.parents):
            continue
        for here, dirs, files in os.walk(tree):
            base = Path(here)
            dirs[:] = [d for d in dirs if not d.startswith('.') and
                       d not in ('node_modules', '__pycache__') and base / d not in excluded]
            for name in files:
                if not name.startswith('.'):
                    add(base / name)
    return seen


def watch(script, package, out, scratch, *args):
    roots = {Path(package).resolve(), Path(script).resolve().parent.parent}
    excluded = {Path(path).resolve() for path in (out, scratch) if path}
    env = dict(os.environ, RUNE_WEB_WATCH_BUILD='1')
    print('Watching Swift Rune sources. Press Ctrl-C to stop.', file=sys.stderr)
    inputs = package_inputs(roots)
    while True:
        before = snapshot(inputs, excluded)
        if subprocess.call(['bash', script, *args], env=env):
            print('Build failed. Waiting for source changes.', file=sys.stderr)
        while True:
            time.sleep(0.5)
            current = snapshot(inputs, excluded)
            if current != before:
                if any(p.name.startswith('Package') and p.suffix == '.swift'
                       and before.get(p) != current.get(p) for p in before.keys() | current.keys()):
                    inputs = package_inputs(roots)
                break


if __name__ == '__main__':
    try:
        watch(*sys.argv[1:])
    except KeyboardInterrupt:
        sys.exit(130)
