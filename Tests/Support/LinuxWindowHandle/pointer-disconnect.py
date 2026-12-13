"""Losing the observer's X11 connection must not terminate Rune or block teardown."""

import os
import select
import subprocess
import sys


def line(process):
    if not select.select([process.stdout], [], [], 10)[0]:
        raise TimeoutError(f"No response from {process.args[0]}")
    return process.stdout.readline().strip()


def cleanup(process):
    if process.poll() is None:
        process.kill()
        process.wait()


def exercise(probe):
    # Xvfb chooses a free display. Stop this specific child server
    # only, leaving the test runner's own X11 display untouched.
    server = subprocess.Popen(
        ["Xvfb", "-screen", "0", "640x480x24", "-displayfd", "1", "-nolisten", "tcp"],
        stdout=subprocess.PIPE,
    )
    try:
        number = line(server)
        assert number.isdigit(), number
        env = dict(os.environ, DISPLAY=":" + number.decode(), RUNE_TEST_PRIVATE_DISPLAY="1")
        child = subprocess.Popen(
            [probe, "--disconnect"], env=env, stdin=subprocess.PIPE, stdout=subprocess.PIPE
        )
        try:
            if line(child) != b"observing":
                raise RuntimeError("The X11 reader failed to start")
            server.terminate()
            server.wait(timeout=10)
            result, _ = child.communicate(b"\n", timeout=10)
            assert child.returncode == 0 and result.strip() == b"stopped", (child.returncode, result)
        finally:
            cleanup(child)
    finally:
        cleanup(server)
    print("X11 pointer reader survived a disconnected server")


if __name__ == "__main__":
    exercise(sys.argv[1])
