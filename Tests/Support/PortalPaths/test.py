#!/usr/bin/env python3
"""Exercise local path opening on a private Linux session bus without launching any viewer.

Run /usr/bin/python3 Tests/Support/PortalPaths/test.py on a system with GIO, PyGObject,
dbus-run-session and a C compiler.
"""

import ctypes
import os
from pathlib import Path
import shlex
import subprocess
import sys
import tempfile
import threading

from gi.repository import Gio, GLib

ROOT = Path(__file__).resolve().parents[3]
NAME = "org.freedesktop.portal.Desktop"
PATH = "/org/freedesktop/portal/desktop"
FILE_MANAGER = "org.freedesktop.FileManager1"
REQUEST = "org.freedesktop.portal.Request"
METHODS = """
<arg type="s" direction="in"/><arg type="h" direction="in"/>
<arg type="a{sv}" direction="in"/><arg type="o" direction="out"/>
"""
API = Gio.DBusNodeInfo.new_for_xml(f"""
<node>
  <interface name="org.freedesktop.host.portal.Registry">
    <method name="Register"><arg type="s" direction="in"/><arg type="a{{sv}}" direction="in"/></method>
  </interface>
  <interface name="org.freedesktop.portal.OpenURI">
    <method name="OpenFile">{METHODS}</method>
    <method name="OpenDirectory">{METHODS}</method>
  </interface>
  <interface name="{FILE_MANAGER}">
    <method name="ShowItems"><arg type="as" direction="in"/><arg type="s" direction="in"/></method>
  </interface>
</node>""")


class Portal:
    def __init__(self):
        flags = Gio.DBusConnectionFlags.AUTHENTICATION_CLIENT | Gio.DBusConnectionFlags.MESSAGE_BUS_CONNECTION
        self.bus = Gio.DBusConnection.new_for_address_sync(os.environ["DBUS_SESSION_BUS_ADDRESS"], flags, None, None)
        self.calls = []
        self.names = {}
        self.status = 0
        self.error = None
        self.show = True
        self.problem = None
        for i, interface in enumerate(API.interfaces):
            path = PATH if i < 2 else "/org/freedesktop/FileManager1"
            self.bus.register_object(path, interface, self.method, None, None)
        for name in (NAME, FILE_MANAGER):
            self.bus.call_sync("org.freedesktop.DBus", "/org/freedesktop/DBus", "org.freedesktop.DBus",
                               "RequestName", GLib.Variant("(su)", (name, 0)),
                               GLib.VariantType.new("(u)"), Gio.DBusCallFlags.NONE, 3000, None)

    def method(self, bus, sender, path, interface, method, args, invocation):
        self.calls.append(method)
        try:
            if method == "ShowItems":
                assert args.unpack() == ([self.target.as_uri()], "")
                if self.show:
                    invocation.return_value(GLib.Variant("()", ()))
                else:
                    invocation.return_dbus_error("org.freedesktop.DBus.Error.UnknownMethod", "no selection")
                return
            if method == "Register":
                assert args.unpack() == ("test.rune.FileBrowser", {})
                self.names[sender] = args.unpack()[0]
                invocation.return_value(GLib.Variant("()", ()))
                return
            assert self.names.get(sender) == "test.rune.FileBrowser"
            if self.error:
                invocation.return_dbus_error(self.error, "denied")
                return
            parent, handle, options = args.unpack()
            assert parent == ""
            fd = invocation.get_message().get_unix_fd_list().get(handle)
            with os.fdopen(fd, "rb") as file:
                assert file.read() == b"from Rune"
            token = options["handle_token"]
            assert token.startswith("rune_open_path_")
            request = f"{PATH}/request/custom/{token}"
            # A signal can arrive before the method reply. The returned object path
            # can also differ from the one predicted from the handle token.
            bus.emit_signal(sender, request, REQUEST, "Response", GLib.Variant("(ua{sv})", (self.status, {})))
            invocation.return_value(GLib.Variant("(o)", (request,)))
        except Exception as exc:
            self.problem = exc
            invocation.return_dbus_error("org.freedesktop.DBus.Error.Failed", "fixture failed")


def client(library):
    fn = ctypes.CDLL(str(library)).rune_linux_open_path
    fn.argtypes = (ctypes.c_char_p, ctypes.c_char_p, ctypes.c_char_p, ctypes.c_int)
    fn.restype = ctypes.c_int
    path = library.parent / "-file #1 ✨.txt"
    path.write_bytes(b"from Rune")

    def request(reveal=False):
        return fn(os.fsencode(path), path.as_uri().encode(), b"test.rune.FileBrowser", int(reveal))

    assert request() == 0  # missing service permits xdg-open fallback
    portal = Portal()
    portal.target = path
    loop = GLib.MainLoop.new(None, False)
    thread = threading.Thread(target=loop.run, daemon=True)
    thread.start()
    try:
        assert request(True) == 1 and portal.calls == ["ShowItems"]
        portal.show = False
        assert request(True) == 1 and portal.calls[-3:] == ["ShowItems", "Register", "OpenDirectory"]
        for status in (0, 1, 2, 8):
            portal.status = status
            assert request() == (1 if status <= 2 else -1)
            assert portal.calls[-2:] == ["Register", "OpenFile"]
        portal.error = "org.freedesktop.DBus.Error.UnknownMethod"
        assert request() == 0
        portal.error = "org.freedesktop.portal.Error.NotAllowed"
        assert request() == -1
        path.unlink()
        assert request() == -1
        print("Linux path dispatch passed FileManager1, fd handoff, fallback, cancellation and rejection")
    finally:
        loop.quit()
        thread.join()
        if portal.problem:
            raise portal.problem


def run():
    with tempfile.TemporaryDirectory(prefix="rune-portal-paths-") as tmp:
        folder = Path(tmp)
        source = ROOT / "Sources/CRuneDesktopServices"
        library = folder / "libpaths.so"
        flags = shlex.split(subprocess.check_output(["pkg-config", "--cflags", "--libs", "gio-2.0"], text=True))
        subprocess.run([os.environ.get("CC", "cc"), "-std=gnu11", "-fPIC", "-shared", "-pthread",
                        "-I", str(source / "include"), str(source / "open_path.c"),
                        str(source / "portal_request.c"),
                        "-o", str(library), *flags], check=True)
        # No activation directories, eliminating the possibility of invoking a real portal.
        config = folder / "bus.conf"
        config.write_text(f"""<busconfig><type>session</type><listen>unix:tmpdir={tmp}</listen>
          <policy context="default"><allow own="*"/><allow send_destination="*"/>
          <allow receive_sender="*"/></policy></busconfig>""")
        subprocess.run(["dbus-run-session", "--config-file", str(config), "--", sys.executable,
                        str(Path(__file__).resolve()), "--client", str(library)], check=True, timeout=25)


if __name__ == "__main__":
    if len(sys.argv) == 3 and sys.argv[1] == "--client":
        client(Path(sys.argv[2]))
    else:
        run()
