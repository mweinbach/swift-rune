#!/usr/bin/env python3
"""Test the Flatpak notification portal and FDO fallback on a private D-Bus.

Requires dbus-run-session and python3-gi. Extra arguments replace the default
Swift test command, for example when running a previously built test binary.
"""
import os
from pathlib import Path
import subprocess
import sys

if __name__ == "__main__" and sys.argv[1:2] != ["--inside"]:
    os.execvp("dbus-run-session", ["dbus-run-session", "--", sys.executable,
              str(Path(__file__).resolve()), "--inside", *sys.argv[1:]])

from gi.repository import Gio, GLib

PORTAL = "org.freedesktop.portal.Desktop"
OBJECT = "/org/freedesktop/portal/desktop"
NOTIFICATION = "org.freedesktop.portal.Notification"
FDO = "org.freedesktop.Notifications"
XML = f"""<node>
<interface name="org.freedesktop.DBus.Properties"><method name="Get">
<arg type="s" direction="in"/><arg type="s" direction="in"/><arg type="v" direction="out"/>
</method></interface>
<interface name="{NOTIFICATION}">
<method name="AddNotification"><arg type="s" direction="in"/><arg type="a{{sv}}" direction="in"/></method>
<method name="RemoveNotification"><arg type="s" direction="in"/></method>
</interface>
<interface name="{FDO}"><method name="GetCapabilities"><arg type="as" direction="out"/></method></interface>
</node>"""


def own(bus, service, release=False):
    # Allow replacement, replace the current owner, never queue.
    args = GLib.Variant("(s)", (service,)) if release else GLib.Variant("(su)", (service, 7))
    result = bus.call_sync("org.freedesktop.DBus", "/org/freedesktop/DBus", "org.freedesktop.DBus",
                           "ReleaseName" if release else "RequestName", args,
                           GLib.VariantType("(u)"), Gio.DBusCallFlags.NONE, 1000)
    assert result.unpack() == (1,), result
    return False


class Portal:
    def __init__(self):
        self.first = Gio.bus_get_sync(Gio.BusType.SESSION)
        flags = (Gio.DBusConnectionFlags.AUTHENTICATION_CLIENT |
                 Gio.DBusConnectionFlags.MESSAGE_BUS_CONNECTION)
        self.second = Gio.DBusConnection.new_for_address_sync(os.environ["DBUS_SESSION_BUS_ADDRESS"],
                                                            flags, None)
        self.version = 0
        self.posts = []
        self.removes = []
        self.probes = []
        self.errors = []
        for bus in [self.first, self.second]:
            for interface in Gio.DBusNodeInfo.new_for_xml(XML).interfaces:
                path = "/org/freedesktop/Notifications" if interface.name == FDO else OBJECT
                bus.register_object(path, interface, self.handle)
        own(self.first, PORTAL)
        own(self.first, FDO)

    def handle(self, bus, sender, path, interface, name, params, reply):
        try:
            args = params.unpack()
            if name == "GetCapabilities":
                # This is only valid *after* an actual portal has gone away.
                assert self.removes, "FDO bypassed portal access denial"
                self.probes.append("fdo")
                reply.return_dbus_error("org.freedesktop.DBus.Error.AccessDenied", "FDO is denied")
                if self.removes == [2]:
                    self.version = 1
                    GLib.idle_add(own, self.first, PORTAL)
            elif name == "Get":
                assert args == (NOTIFICATION, "version")
                self.probes.append(self.version)
                if not self.version:
                    reply.return_dbus_error("org.freedesktop.portal.Error.NotAllowed", "Access denied")
                    self.version = 2
                    GLib.idle_add(own, self.second, PORTAL)
                else:
                    reply.return_value(GLib.Variant("(v)", (GLib.Variant("u", self.version),)))
            elif name == "AddNotification":
                key, note = args
                assert key == "n-🦦"
                assert note["title"] == f"v{self.version}" and note["body"] == "Inbox\nA < B", note
                assert note["default-action"] == "default"
                assert note["priority"] == "high"
                assert note.get("category") == ("dev.rune.inbox" if self.version == 2 else None)
                assert note["buttons"] == [{"label": "Read", "action": "rune.action.app.view"}]
                self.posts.append(self.version)
                extra = []
                if self.version == 2:
                    assert note["sound"] == "silent", note
                    extra = [GLib.Variant("s", "ignored"),
                             GLib.Variant("a{sv}", {"activation-token": GLib.Variant("s", "xdg-activation")})]
                else:
                    assert "sound" not in note, note
                reply.return_value(None)
                bus.emit_signal(sender, OBJECT, NOTIFICATION, "ActionInvoked",
                                GLib.Variant("(ssav)", (key, note["buttons"][0]["action"], extra)))
            elif name == "RemoveNotification":
                assert args == ("n-🦦",)
                self.removes.append(self.version)
                reply.return_value(None)
                GLib.idle_add(own, bus, PORTAL, True)
            else:
                raise AssertionError(name)
        except Exception as error:
            self.errors.append(repr(error))
            print("Portal mock failed", repr(error), file=sys.stderr)
            reply.return_dbus_error("org.freedesktop.DBus.Error.Failed", repr(error))


def main():
    portal = Portal()
    command = sys.argv[2:] or ["swift", "test", "--filter", "LinuxNotificationPortalTests"]
    child = subprocess.Popen(command, env={**os.environ, "RUNE_TEST_NOTIFICATION_PORTAL_BUS": "1",
                                           "FLATPAK_ID": "dev.rune.portal.test"})
    loop = GLib.MainLoop()

    def tick():
        if child.poll() is None:
            return True
        loop.quit()
        return False

    GLib.timeout_add(50, tick)
    try:
        loop.run()
    finally:
        if child.poll() is None:
            child.terminate()
            child.wait()
    if child.returncode:
        return child.returncode
    assert not portal.errors, portal.errors
    assert portal.posts == [2, 1] and portal.removes == [2, 1]
    assert portal.probes == [0, 2, "fdo", 1, "fdo"], portal.probes
    print("Explicit denial, owner replacement, versioned portal actions and FDO fallback passed.")
    return 0


if __name__ == "__main__":
    sys.exit(main())
