"""Exercise output transitions independently of window size or scale changes."""

from contextlib import contextmanager
import json
import os
from pathlib import Path
import select
import subprocess
import sys
import tempfile
import time


def wait(description, sample):
    deadline = time.monotonic() + 8
    while time.monotonic() < deadline:
        result = sample()
        if result:
            return result
        time.sleep(0.04)
    raise RuntimeError(f"Timed out waiting for {description}")


@contextmanager
def private_compositor():
    with tempfile.TemporaryDirectory() as temp:
        directory = Path(temp)
        env = dict(os.environ, XDG_RUNTIME_DIR=temp, WLR_BACKENDS="headless", WLR_RENDERER="pixman",
                   WLR_HEADLESS_OUTPUTS="2", WLR_LIBINPUT_NO_DEVICES="1", WLR_NO_HARDWARE_CURSORS="1")
        for key in ("DISPLAY", "WAYLAND_DISPLAY", "SWAYSOCK", "I3SOCK"):
            env.pop(key, None)
        config = directory / "config"
        config.write_text("xwayland disable\nseat * fallback true\n"
                          "output HEADLESS-1 mode 800x600 position 0 0\n"
                          "output HEADLESS-2 mode 800x600 position 800 0\n"
                          "default_floating_border none\n"
                          'for_window [title="^Rune geometry probe$"] floating enable\n')
        with (directory / "sway.log").open("w") as log:
            server = subprocess.Popen(["sway", "-c", config], env=env, stdout=log, stderr=log)
            try:
                env["SWAYSOCK"] = str(wait("Sway IPC", lambda: next(directory.glob("sway-ipc*.sock"), None)))
                env["WAYLAND_DISPLAY"] = wait("the nested Wayland socket", lambda: next(
                    (p.name for p in directory.glob("wayland-*") if p.is_socket()), None))
                yield dict(env, SDL_VIDEODRIVER="wayland", RUNE_TEST_GEOMETRY_IPC="1")
            finally:
                server.terminate()
                server.wait(timeout=5)


def exercise(path, env):
    child = subprocess.Popen([path], env=env, stdin=subprocess.PIPE, stdout=subprocess.PIPE)

    def read(op=b"?"):
        child.stdin.write(op)
        child.stdin.flush()
        assert select.select([child.stdout], [], [], 4)[0], "No geometry sample"
        row = tuple(map(int, child.stdout.readline().split()))
        assert len(row) == 4, row
        return row

    def expect(total, active):
        last = None

        def sample():
            nonlocal last
            last = read()
            return last if last[:3] == (total, active, int(active > 0)) else None

        try:
            return wait(f"{active} entered of {total} live outputs", sample)
        except RuntimeError as exc:
            raise AssertionError(f"{exc}, observed {last}") from exc

    def command(text):
        result = json.loads(subprocess.check_output(["swaymsg", "-r", text], env=env, timeout=4))
        assert all(item["success"] for item in result), result

    def move(x):
        command(f'[title="^Rune geometry probe$"] move absolute position {x} px 100 px')

    try:
        expect(2, 1)
        move(100)
        expect(2, 1)
        assert read(b"d") == (2, 1, 1, 0)
        move(740)
        assert expect(2, 2)[3] == 0
        move(900)
        assert expect(2, 1)[3] == 0
        command("output HEADLESS-1 disable")
        expect(1, 1)
        command("output HEADLESS-1 enable")
        expect(2, 1)
        assert read(b"r") == (1, 0, 0, 1)
        assert read() == (1, 0, 0, 0)
        child.stdin.write(b"q")
        child.stdin.flush()
        assert child.wait(timeout=5) == 0
        print("Wayland output overlap, live removal, re-entry and duplicate events passed")
    finally:
        if child.poll() is None:
            child.kill()
            child.wait()


if __name__ == "__main__":
    with private_compositor() as environment:
        exercise(sys.argv[1], environment)
