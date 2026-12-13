#!/usr/bin/env python3
"""Run with /usr/bin/python3 Tests/Support/LinuxPower/test.py <Swift Testing executable>.

The host case additionally needs an isolated X11 or Wayland display and
RUNE_TEST_NATIVE_WINDOWS=1. No system services or real sleep controls are used.
"""

import os
import subprocess
import sys
from pathlib import Path
from gi.repository import Gio, GLib

LOGIN = "org.freedesktop.login1"
ROOT = "/org/freedesktop/login1"
SESSION = ROOT + "/session/test"
MANAGER = LOGIN + ".Manager"


def serve(runner, mode):
    address = os.environ["DBUS_SESSION_BUS_ADDRESS"]
    flags = Gio.DBusConnectionFlags.AUTHENTICATION_CLIENT | Gio.DBusConnectionFlags.MESSAGE_BUS_CONNECTION
    connection = Gio.DBusConnection.new_for_address_sync(address, flags, None, None)
    result = connection.call_sync("org.freedesktop.DBus", "/org/freedesktop/DBus", "org.freedesktop.DBus",
                                  "RequestName", GLib.Variant("(su)", (LOGIN, 4)), None,
                                  Gio.DBusCallFlags.NONE, 1000, None)
    assert result.unpack() == (1,)
    info = Gio.DBusNodeInfo.new_for_xml(f"""
        <node><interface name="{MANAGER}">
        <method name="GetSessionByPID"><arg type="u" direction="in"/><arg type="o" direction="out"/></method>
        <method name="GetSession"><arg type="s" direction="in"/><arg type="o" direction="out"/></method>
        </interface></node>
    """)
    calls = []
    blocked = []

    def publish():
        def sleep(value):
            connection.emit_signal(None, ROOT, MANAGER, "PrepareForSleep", GLib.Variant("(b)", (value,)))

        def lock(value, path=SESSION, interface=LOGIN + ".Session"):
            changed = {"LockedHint": value}
            connection.emit_signal(None, path, "org.freedesktop.DBus.Properties", "PropertiesChanged",
                                   GLib.Variant("(sa{sv}as)", (interface, changed, [])))

        sleep(True)
        lock(GLib.Variant("b", False), path=ROOT + "/session/other")
        lock(GLib.Variant("b", False), interface="org.example.Other")
        lock(GLib.Variant("s", "invalid"))
        lock(GLib.Variant("b", True))
        lock(GLib.Variant("b", True))
        lock(GLib.Variant("b", False))
        sleep(False)
        connection.flush_sync(None)
        return GLib.SOURCE_REMOVE

    def method(_bus, _sender, _path, _interface, name, parameters, reply):
        args = parameters.unpack()
        calls.append((name, args))
        if mode == "interrupted":
            blocked.append(reply)
            return
        if name == "GetSessionByPID" and mode in ("fallback", "headless"):
            reply.return_dbus_error(LOGIN + ".NoSessionForPID", "not registered")
            return
        if mode == "headless":
            reply.return_dbus_error(LOGIN + ".NoSuchSession", "no session")
        else:
            reply.return_value(GLib.Variant("(o)", (SESSION,)))
        GLib.timeout_add(250, publish)

    connection.register_object(ROOT, info.interfaces[0], method, None, None)
    env = {**os.environ, "DBUS_SYSTEM_BUS_ADDRESS": address}
    if mode == "hosts":
        env["RUNE_TEST_POWER_HOSTS"] = "1"
        case = "logindFansOutInHostOrder"
    else:
        env["RUNE_TEST_POWER_BUS"] = mode
        case = "logindTransitions"
    loop = GLib.MainLoop()
    with subprocess.Popen([runner, "--filter", case, "--no-parallel"], env=env) as tests:
        def poll():
            if tests.poll() is None:
                return GLib.SOURCE_CONTINUE
            loop.quit()
            return GLib.SOURCE_REMOVE
        GLib.timeout_add(10, poll)
        loop.run()
        assert tests.returncode == 0, (mode, tests.returncode, calls)
        expected = [("GetSessionByPID", (tests.pid,))]
        if mode in ("fallback", "headless"):
            expected.append(("GetSession", ("auto",)))
        assert calls == expected, (mode, calls, expected)
    print(f"Power watcher {mode} passed", flush=True)


if __name__ == "__main__":
    if len(sys.argv) == 3:
        serve(sys.argv[1], sys.argv[2])
    else:
        modes = ["direct", "fallback", "headless", "interrupted"]
        if os.environ.get("RUNE_TEST_NATIVE_WINDOWS") == "1":
            modes.append("hosts")
        for mode in modes:
            subprocess.run(["dbus-run-session", "--", sys.executable, __file__, str(Path(sys.argv[1]).resolve()), mode],
                           check=True, timeout=20)
