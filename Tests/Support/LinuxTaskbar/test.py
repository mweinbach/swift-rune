#!/usr/bin/python3
"""Check real taskbar updates from the debug Rune Probe.swift using a private session bus."""

import argparse
import os
from pathlib import Path
import subprocess
import sys
import time

from gi.repository import Gio, GLib

DESKTOP = "dev.rune.BadgeProbe"
INTERFACE = "com.canonical.Unity.LauncherEntry"


def identity_hash():
    value = 0xCBF29CE484222325
    for byte in DESKTOP.encode():
        value = ((value ^ byte) * 0x100000001B3) % (1 << 64)
    return f"e{value:016x}"


def verify(app):
    context = GLib.MainContext.default()
    bus = Gio.bus_get_sync(Gio.BusType.SESSION)
    updates = []
    clients = []

    def incoming(_bus, sender, path, interface, name, parameters):
        uri, props = parameters.unpack()
        types = {}
        entries = parameters.get_child_value(1)
        for index in range(entries.n_children()):
            entry = entries.get_child_value(index)
            key = entry.get_child_value(0).get_string()
            types[key] = entry.get_child_value(1).get_variant().get_type_string()
        updates.append((sender, path, uri, props, types))

    def open_client():
        client = subprocess.Popen([app], stdin=subprocess.PIPE, text=True)
        clients.append(client)
        return client

    def send(client, request):
        client.stdin.write(request + "\n")
        client.stdin.flush()

    def next_update(count, progress=0.0, visible=False, urgent=False):
        deadline = time.monotonic() + 10
        while not updates:
            if time.monotonic() > deadline:
                raise RuntimeError(f"timed out waiting for count={count}, exit codes {[p.poll() for p in clients]}")
            if not context.iteration(False):
                time.sleep(0.005)
        sender, path, uri, props, types = updates.pop(0)
        assert uri == f"application://{DESKTOP}.desktop", uri
        assert path == "/com/canonical/unity/launcherentry/" + identity_hash(), path
        assert types == {"count": "x", "count-visible": "b", "progress": "d",
                         "progress-visible": "b", "urgent": "b"}, types
        assert props == {"count": count, "count-visible": count > 0, "progress": progress,
                         "progress-visible": visible, "urgent": urgent}, props
        return sender

    token = bus.signal_subscribe(None, INTERFACE, "Update", None, None, Gio.DBusSignalFlags.NONE, incoming)
    try:
        first = open_client()
        send(first, "set 1 2 busy")
        owner = next_update(2, 0.0, True)
        send(first, "set 2 4 paused")
        assert next_update(6, 1.0, True) == owner
        send(first, "set 2 4 paused")  # unchanged
        second = open_client()
        send(second, "set 1 7 error")
        assert next_update(13, 1.0, True, True) == owner
        send(second, "remove 1")
        assert next_update(6, 1.0, True) == owner
        send(second, "set 1 5 none")
        assert next_update(11, 1.0, True) == owner
        third = open_client()
        send(third, "set 1 1 none")
        assert next_update(12, 1.0, True) == owner
        third.kill()
        third.wait(timeout=4)
        assert next_update(11, 1.0, True) == owner
        first.kill()
        first.wait(timeout=4)
        promoted = next_update(5)
        assert promoted != owner
        send(second, "remove 1")
        assert next_update(0) == promoted
        send(second, "single")
        send(second, "set 1 10 none")
        assert next_update(10) == promoted
        send(second, "multi")
        send(second, "set 1 0 busy")
        assert next_update(0, 0.0, True) == promoted
        send(second, "remove 1")
        assert next_update(0) == promoted
        send(second, "quit")
        assert second.wait(timeout=8) == 0
        print("LauncherEntry D-Bus payloads, window counts, peers, disconnect, takeover and clearing passed")
    finally:
        bus.signal_unsubscribe(token)
        for client in clients:
            if client.poll() is None:
                client.kill()
            client.wait(timeout=5)
            client.stdin.close()


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--app", type=Path, required=True)
    parser.add_argument("--private-session", action="store_true", help=argparse.SUPPRESS)
    args = parser.parse_args()
    if args.private_session:
        verify(args.app.resolve())
    else:
        subprocess.run(["dbus-run-session", "--", sys.executable, __file__, "--app", str(args.app.resolve()),
                        "--private-session"], env=dict(os.environ, G_DEBUG="fatal-warnings"), check=True, timeout=60)
