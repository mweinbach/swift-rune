#!/usr/bin/env python3
"""Exercise typed payloads across two Swift Rune windows on a private desktop.

Run python3 scripts/test-linux-payload.py [--wayland].
Requires Xvfb, xdotool and dbus-run-session. Wayland also requires Weston.
"""
import argparse
from contextlib import ExitStack
import os
from pathlib import Path
import re
import runpy
import subprocess
import sys
import tempfile
import time


helpers = runpy.run_path(str(Path(__file__).with_name("test-linux-drag-out.py")))
command = helpers["command"]
wait_for = helpers["wait_for"]


def x11_rect(title):
    window = command("xdotool", "search", "--onlyvisible", "--name", f"^{title}$").splitlines()[-1]
    geometry = command("xdotool", "getwindowgeometry", "--shell", window)
    return {k: int(v) for k, v in re.findall(r"^(X|Y|WIDTH|HEIGHT)=(-?[0-9]+)$", geometry, re.M)}


def wayland_rects(pid, env, process):
    pattern = re.compile(
        rf"View [0-9]+ \(role xdg_toplevel, PID {pid},[^\n]*\):\s*"
        r"position: \((-?\d+), (-?\d+)\) -> \((-?\d+), (-?\d+)\)"
    )
    windows = []
    changed = time.monotonic()
    raised = False

    def mapped():
        nonlocal changed, raised
        current = []
        for rect in pattern.findall(command("weston-debug", "scene-graph", env=env)):
            x, y, right, bottom = map(int, rect)
            if right > x and bottom > y:
                current.append(dict(X=x, Y=y, WIDTH=right - x, HEIGHT=bottom - y))
        if current != windows:
            windows[:] = current
            changed = time.monotonic()
        if len(current) != 2 or time.monotonic() - changed < 0.6:
            return False
        # Weston picks its own coordinates and can stack the large receiver
        # completely over the source. The scene graph is front-to-back. Use
        # the desktop shell switcher once if the small source is underneath.
        if current[0]["WIDTH"] > current[1]["WIDTH"]:
            if not raised:
                command("xdotool", "mousemove", "30", "30")
                command("xdotool", "key", "Super_L+Tab")
                changed = time.monotonic()
                raised = True
            return False
        return True

    wait_for(mapped, "two stable Wayland windows", [process])
    return windows


def test(args):
    with tempfile.TemporaryDirectory(prefix="rune-payload-") as directory, ExitStack() as cleanup:
        tmp = Path(directory)
        ready = tmp / "ready"
        env = dict(os.environ, RUNE_TEST_PAYLOAD_ROUTE=str(ready), SDL_VIDEODRIVER="x11",
                   GDK_BACKEND="x11", LIBGL_ALWAYS_SOFTWARE="1")
        if args.wayland:
            helpers["wayland_desktop"](tmp, env, cleanup)
        runner = [str(args.runner.resolve())] if args.runner else ["swift", "test"]
        process = subprocess.Popen([*runner, "--filter", "LinuxPayloadRoutingTests"], env=env)
        cleanup.callback(helpers["stop"], process)
        wait_for(ready.is_file, "payload sender and receiver", [process], timeout=600)
        if args.wayland:
            source, dest = wayland_rects(int(ready.read_text()), env, process)
        else:
            source, dest = x11_rect("Rune payload source"), x11_rect("Rune payload target")
        start = (source["X"] + source["WIDTH"] // 2, source["Y"] + source["HEIGHT"] // 2)
        finish = helpers["wayland_drop_point"](source, dest)
        helpers["drag"](start, finish)
        if process.wait(timeout=35) != 0:
            raise RuntimeError(f"Payload transfer failed from {source} to {dest}")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--wayland", action="store_true")
    parser.add_argument("--runner", type=Path, help="Standalone Swift Testing runner")
    parser.add_argument("--private-display", action="store_true", help=argparse.SUPPRESS)
    arguments = parser.parse_args()
    if arguments.private_display:
        test(arguments)
    else:
        subprocess.run(["dbus-run-session", "--", "xvfb-run", "-a", "-s", "-screen 0 1500x900x24",
                        sys.executable, __file__, "--private-display", *sys.argv[1:]], check=True)
