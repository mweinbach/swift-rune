#!/usr/bin/env python3
"""Run /usr/bin/python3 Tests/Support/LinuxPower/idle.py <Swift Testing executable>.

Each case owns a disposable session bus. The fake Mutter and ScreenSaver
services report scripted durations without using or observing real user input.
"""

import os
from pathlib import Path
import subprocess
import sys

from gi.repository import Gio, GLib

MUTTER = "org.gnome.Mutter.IdleMonitor"
SAVER = "org.freedesktop.ScreenSaver"
M, P, F = "/org/gnome/Mutter/IdleMonitor/Core", "/org/freedesktop/ScreenSaver", "/ScreenSaver"
CASES = {
    "preference": [(M, 1250), (M, None), (P, None), (F, 15), (F, 45), (F, None), (M, 90_000)],
    "malformed": [(M, "42"), (P, 42), (F, 2**32 - 1)],
    "maximum": [(M, 2**64 - 1)],
    "timeout": [(M, "stall"), (P, 50)],
}


def serve(runner, mode):
    address = os.environ["DBUS_SESSION_BUS_ADDRESS"]
    flags = Gio.DBusConnectionFlags.AUTHENTICATION_CLIENT | Gio.DBusConnectionFlags.MESSAGE_BUS_CONNECTION
    bus = Gio.DBusConnection.new_for_address_sync(address, flags, None, None)
    for name in [MUTTER, SAVER]:
        result = bus.call_sync("org.freedesktop.DBus", "/org/freedesktop/DBus", "org.freedesktop.DBus",
                               "RequestName", GLib.Variant("(su)", (name, 4)), None,
                               Gio.DBusCallFlags.NONE, 1000, None)
        assert result.unpack() == (1,)
    plan = CASES[mode]
    calls, held = [], []
    types = {M: "s", P: "t", F: "u"} if mode == "malformed" else {M: "t", P: "u", F: "u"}

    def method(_bus, sender, path, _interface, _name, params, request):
        index = len(calls)
        calls.append((path, sender, params.unpack()))
        value = plan[index][1] if index < len(plan) and path == plan[index][0] else None
        if value is None:
            request.return_dbus_error("org.freedesktop.DBus.Error.UnknownMethod", "Backend unavailable")
        elif value == "stall":
            held.append(request)
        else:
            request.return_value(GLib.Variant(f"({types[path]})", (value,)))

    for path in [M, P, F]:
        interface = MUTTER if path == M else SAVER
        name = "GetIdletime" if path == M else "GetSessionIdleTime"
        xml = (f'<node><interface name="{interface}"><method name="{name}">'
               f'<arg type="{types[path]}" direction="out"/></method></interface></node>')
        info = Gio.DBusNodeInfo.new_for_xml(xml)
        bus.register_object(path, info.interfaces[0], method, None, None)

    executable = [runner, "--no-parallel", "--filter", "observesPrivateIdleBus"]
    loop = GLib.MainLoop()
    with subprocess.Popen(executable, env={**os.environ, "RUNE_TEST_SYSTEM_IDLE": mode}) as tests:
        def poll():
            if tests.poll() is None:
                return GLib.SOURCE_CONTINUE
            loop.quit()
            return GLib.SOURCE_REMOVE

        GLib.timeout_add(10, poll)
        loop.run()
        assert tests.returncode == 0, (mode, tests.returncode, calls)
        assert [path for path, _, _ in calls] == [path for path, _ in plan], (mode, calls)
        assert len(set(sender for _, sender, _ in calls)) == 1, "The same connection should be reused"
        assert all(args == () for _, _, args in calls)
    print(f"Private system idle service {mode} passed", flush=True)


if __name__ == "__main__":
    if len(sys.argv) == 2:
        for case in CASES:
            subprocess.run(["dbus-run-session", "--", sys.executable, "-B", str(Path(__file__).resolve()),
                            sys.argv[1], "--private", case], check=True, timeout=25)
    elif len(sys.argv) == 4 and sys.argv[2] == "--private":
        serve(sys.argv[1], sys.argv[3])
    else:
        raise SystemExit(__doc__)
