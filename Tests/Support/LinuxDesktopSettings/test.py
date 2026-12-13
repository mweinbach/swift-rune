#!/usr/bin/env python3
"""Run the native settings tests against a local portal with no desktop service activation.

Invoke with a prebuilt Swift Testing executable that accepts --filter, e.g.
  /usr/bin/python3 Tests/Support/LinuxDesktopSettings/test.py .build/debug/SwiftRunePackageTests.xctest
"""

import os
from pathlib import Path
import subprocess
import sys
import tempfile

from gi.repository import Gio, GLib

NAME = "org.freedesktop.portal.Desktop"
PATH = "/org/freedesktop/portal/desktop"
API = "org.freedesktop.portal.Settings"
GROUP = "dev.rune.test.settings"


def portal_method(bus, sender, path, interface, method, args, reply):
    group, key = args.unpack()
    if group != GROUP:
        reply.return_dbus_error("org.freedesktop.portal.Error.NotFound", "unknown group")
        return

    def update(name, value):
        bus.emit_signal(None, PATH, API, "SettingChanged", GLib.Variant("(ssv)", (GROUP, name, value)))

    if key == "legacy" and method != "Read":
        reply.return_dbus_error("org.freedesktop.DBus.Error.UnknownMethod", "ReadOne unsupported")
        return
    if key == "race":
        update(key, GLib.Variant("s", "latest"))
    elif key == "advance":
        update("flag", GLib.Variant("b", False))
        update("flag", GLib.Variant("b", False))
        update("legacy", GLib.Variant("v", GLib.Variant("s", "changed")))
        update("legacy", GLib.Variant("(ss)", ("ignore", "malformed")))
    elif key == "complete":
        update("flag", GLib.Variant("b", True))
        update("race", GLib.Variant("s", "done"))

    values = {
        "flag": GLib.Variant("b", True),
        "signed": GLib.Variant("n", -42),
        "unsigned": GLib.Variant("t", 2**64 - 1),
        "real": GLib.Variant("d", 1.625),
        "legacy": GLib.Variant("v", GLib.Variant("s", "Café 🚀")),
        "race": GLib.Variant("s", "stale"),
        "advance": GLib.Variant("q", 7),
        "complete": GLib.Variant("y", 8),
    }
    reply.return_value(GLib.Variant("(v)", (values[key],)))


def client(runner):
    flags = Gio.DBusConnectionFlags.AUTHENTICATION_CLIENT | Gio.DBusConnectionFlags.MESSAGE_BUS_CONNECTION
    bus = Gio.DBusConnection.new_for_address_sync(os.environ["DBUS_SESSION_BUS_ADDRESS"], flags, None, None)
    methods = "".join(f'<method name="{method}"><arg type="s" direction="in"/>'
                      '<arg type="s" direction="in"/><arg type="v" direction="out"/></method>'
                      for method in ("ReadOne", "Read"))
    node = Gio.DBusNodeInfo.new_for_xml(f'<node><interface name="{API}">{methods}</interface></node>')
    bus.register_object(PATH, node.interfaces[0], portal_method, None, None)
    bus.call_sync("org.freedesktop.DBus", "/org/freedesktop/DBus", "org.freedesktop.DBus",
                  "RequestName", GLib.Variant("(su)", (NAME, 0)),
                  GLib.VariantType.new("(u)"), Gio.DBusCallFlags.NONE, 3000, None)
    env = {**os.environ, "RUNE_TEST_SETTINGS_PORTAL": "1", "GSETTINGS_BACKEND": "memory"}
    with subprocess.Popen([runner, "--filter", "DesktopSettingPortalTests"], env=env) as tests:
        loop = GLib.MainLoop.new(None, False)

        def poll():
            if tests.poll() is None:
                return True
            loop.quit()
            return False

        GLib.timeout_add(25, poll)
        loop.run()
        sys.exit(tests.wait())


if __name__ == "__main__":
    if len(sys.argv) == 3 and sys.argv[1] == "--client":
        client(sys.argv[2])
    if len(sys.argv) != 2:
        sys.exit("pass the Swift Testing executable as the only argument")
    with tempfile.TemporaryDirectory() as tmp:
        config = Path(tmp) / "bus.conf"
        config.write_text(f"""<busconfig><type>session</type><listen>unix:tmpdir={tmp}</listen>
          <policy context="default"><allow own="*"/><allow send_destination="*"/>
          <allow receive_sender="*"/></policy></busconfig>""")
        subprocess.run(["dbus-run-session", "--config-file", str(config), "--", sys.executable,
                        str(Path(__file__).resolve()), "--client", str(Path(sys.argv[1]).resolve())],
                       timeout=40, check=True)
