#!/usr/bin/env python3
"""Exercise the public sleep guards against isolated logind, ScreenSaver and portal services.

Run /usr/bin/python3 Tests/Support/LinuxKeepAwake/test.py <Swift Testing executable>.
"""
import os
from pathlib import Path
import select
import subprocess
import sys
import tempfile

from gi.repository import Gio, GLib


LOGIN = "org.freedesktop.login1"
SCREEN = "org.freedesktop.ScreenSaver"
PORTAL = "org.freedesktop.portal.Desktop"
INHIBIT = "org.freedesktop.portal.Inhibit"
REQUEST = "org.freedesktop.portal.Request"
PRIMARY = "/org/freedesktop/ScreenSaver"
ALTERNATE = "/ScreenSaver"


def exercise(runner, mode):
    address = os.environ["DBUS_SESSION_BUS_ADDRESS"]
    flags = Gio.DBusConnectionFlags.AUTHENTICATION_CLIENT | Gio.DBusConnectionFlags.MESSAGE_BUS_CONNECTION
    bus = Gio.DBusConnection.new_for_address_sync(address, flags, None, None)
    calls = []
    pipes = []
    pending = {}
    problems = []

    def register(path, interface, methods):
        xml = f'<node><interface name="{interface}">'
        for name, args, result in methods:
            xml += f'<method name="{name}">'
            for arg in args:
                xml += f'<arg type="{arg}" direction="in"/>'
            if result:
                xml += f'<arg type="{result}" direction="out"/>'
            xml += '</method>'
        info = Gio.DBusNodeInfo.new_for_xml(xml + '</interface></node>')
        bus.register_object(path, info.interfaces[0], method, None, None)

    def method(_bus, sender, path, interface, name, parameters, reply):
        args = parameters.unpack()
        calls.append((interface, path, name))
        try:
            if interface == LOGIN + ".Manager":
                assert args == ("sleep", "rune", "Background build", "block"), args
                if mode == "portal":
                    reply.return_dbus_error("org.freedesktop.DBus.Error.AccessDenied", "sandbox")
                    return
                read, write = os.pipe()
                pipes.append(read)
                fds = Gio.UnixFDList.new()
                index = fds.append(write)
                os.close(write)
                reply.return_value_with_unix_fd_list(GLib.Variant("(h)", (index,)), fds)
                return
            if interface == SCREEN:
                if name == "Inhibit":
                    assert args == ("rune", "Slide show"), args
                    if mode == "portal" or (mode == "alternate" and path == PRIMARY):
                        reply.return_dbus_error("org.freedesktop.DBus.Error.UnknownObject", "unavailable")
                        return
                    pending[path] = sender
                    reply.return_value(GLib.Variant("(u)", (0xDEAD1234,)))
                else:
                    assert args == (0xDEAD1234,) and pending.pop(path) == sender
                    # The system guard is still held when the display is released.
                    assert len(pipes) == 1 and not select.select(pipes, [], [], 0)[0]
                    reply.return_value(None)
                return
            if interface == INHIBIT:
                window, flags, options = args
                assert mode == "portal" and window == "" and flags in (4, 12), args
                assert options["reason"] == ("Background build" if flags == 4 else "Slide show")
                handle = "/org/freedesktop/portal/desktop/request/test/" + options["handle_token"]
                assert handle not in pending
                pending[handle] = (sender, flags)
                register(handle, REQUEST, [("Close", [], None)])
                reply.return_value(GLib.Variant("(o)", (handle,)))
                return
            assert interface == REQUEST and name == "Close" and args == ()
            # Display releases first, then the second of the two system guards.
            assert pending.pop(path) == (sender, 12 if pending else 4)
            reply.return_value(None)
        except Exception as error:
            problems.append((interface, path, name, args, repr(error)))
            reply.return_dbus_error("org.freedesktop.DBus.Error.Failed", "unexpected call")

    register("/org/freedesktop/login1", LOGIN + ".Manager", [("Inhibit", "ssss", "h")])
    for path in [PRIMARY, ALTERNATE]:
        register(path, SCREEN, [("Inhibit", "ss", "u"), ("UnInhibit", "u", None)])
    register("/org/freedesktop/portal/desktop", INHIBIT, [("Inhibit", ["s", "u", "a{sv}"], "o")])
    for service in [LOGIN, SCREEN, PORTAL]:
        reply = bus.call_sync("org.freedesktop.DBus", "/org/freedesktop/DBus", "org.freedesktop.DBus",
                              "RequestName", GLib.Variant("(su)", (service, 0)), GLib.VariantType.new("(u)"),
                              Gio.DBusCallFlags.NONE, 3000, None)
        assert reply.unpack() == (1,)
    env = {**os.environ, "DBUS_SYSTEM_BUS_ADDRESS": address, "RUNE_TEST_SLEEP_BUS": "1"}
    with subprocess.Popen([runner, "--filter", "nativeGuardTransport"], env=env) as tests:
        loop = GLib.MainLoop()
        def poll():
            if tests.poll() is None:
                return True
            loop.quit()
            return False
        GLib.timeout_add(25, poll)
        loop.run()
        assert tests.wait() == 0
    assert not problems, problems
    assert not pending, pending
    assert len([c for c in calls if c[0] == LOGIN + ".Manager"]) == 1, calls
    assert [c[1] for c in calls if c[0] == SCREEN and c[2] == "Inhibit"] == (
        [PRIMARY] if mode == "primary" else [PRIMARY, ALTERNATE]), calls
    if mode == "portal":
        assert sum(c[0] == INHIBIT for c in calls) == sum(c[0] == REQUEST for c in calls) == 2, calls
    else:
        assert sum(c[2] == "UnInhibit" for c in calls) == 1, calls
        assert len(pipes) == 1 and select.select(pipes, [], [], 2)[0] == pipes
        assert os.read(pipes[0], 1) == b""
        os.close(pipes[0])
    print(f"{mode} sleep guard transport passed ({len(calls)} calls)")


if __name__ == "__main__":
    if len(sys.argv) == 4 and sys.argv[1] == "--service":
        exercise(sys.argv[2], sys.argv[3])
    elif len(sys.argv) == 2:
        with tempfile.TemporaryDirectory() as tmp:
            config = Path(tmp) / "bus.conf"
            config.write_text(f"""<busconfig><type>session</type><listen>unix:tmpdir={tmp}</listen>
              <policy context="default"><allow own="*"/><allow send_destination="*"/>
              <allow receive_sender="*"/></policy></busconfig>""")
            for mode in ("primary", "alternate", "portal"):
                subprocess.run(["dbus-run-session", "--config-file", str(config), "--", sys.executable,
                                str(Path(__file__).resolve()), "--service", str(Path(sys.argv[1]).resolve()), mode],
                               timeout=40, check=True)
    else:
        sys.exit("Pass the Swift Testing executable as the only argument")
