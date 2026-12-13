#!/usr/bin/env python3
"""Run with /usr/bin/python3 Tests/Support/PortalLoginItem/test.py on Linux.

This launches a private bus without activation directories. No autostart file
is written and no request can reach the user's desktop portal.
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
REQUEST = "org.freedesktop.portal.Request"
API = Gio.DBusNodeInfo.new_for_xml("""
<node>
  <interface name="org.freedesktop.host.portal.Registry">
    <method name="Register"><arg type="s" direction="in"/><arg type="a{sv}" direction="in"/></method>
  </interface>
  <interface name="org.freedesktop.portal.Background">
    <method name="RequestBackground"><arg type="s" direction="in"/>
      <arg type="a{sv}" direction="in"/><arg type="o" direction="out"/></method>
  </interface>
</node>""")


class Portal:
    def __init__(self):
        flags = Gio.DBusConnectionFlags.AUTHENTICATION_CLIENT | Gio.DBusConnectionFlags.MESSAGE_BUS_CONNECTION
        self.bus = Gio.DBusConnection.new_for_address_sync(os.environ["DBUS_SESSION_BUS_ADDRESS"], flags, None, None)
        self.calls = []
        self.names = {}
        self.status = 0
        self.values = {}
        self.error = None
        self.problem = None
        self.disconnect = False
        self.tokens = set()
        for interface in API.interfaces:
            self.bus.register_object(PATH, interface, self.method, None, None)
        reply = self.bus.call_sync("org.freedesktop.DBus", "/org/freedesktop/DBus", "org.freedesktop.DBus",
                                   "RequestName", GLib.Variant("(su)", (NAME, 0)),
                                   GLib.VariantType.new("(u)"), Gio.DBusCallFlags.NONE, 3000, None)
        assert reply.unpack() == (1,)

    def method(self, bus, sender, path, interface, method, args, invocation):
        try:
            if method == "Register":
                assert args.unpack() == ("dev.rune.portaltest", {})
                self.names[sender] = args.unpack()[0]
                invocation.return_value(GLib.Variant("()", ()))
                return
            assert method == "RequestBackground"
            assert self.names.pop(sender) == "dev.rune.portaltest"
            parent, options = args.unpack()
            assert parent == ""
            token = options.pop("handle_token")
            assert token.startswith("rune_login_item_") and token not in self.tokens
            self.tokens.add(token)
            self.calls.append(options)
            if self.error:
                invocation.return_dbus_error(self.error, "rejected")
                return
            request = f"{PATH}/request/nonstandard/{token}"
            if self.disconnect:
                invocation.return_value(GLib.Variant("(o)", (request,)))
                bus.flush_sync(None)
                bus.close_sync(None)
                return
            # Response may precede the RPC reply on a non-predicted path.
            bus.emit_signal(sender, request, REQUEST, "Response",
                            GLib.Variant("(ua{sv})", (self.status, self.values)))
            invocation.return_value(GLib.Variant("(o)", (request,)))
        except Exception as exc:
            self.problem = exc
            invocation.return_dbus_error("org.freedesktop.DBus.Error.Failed", "fixture failed")


def client(library):
    lib = ctypes.CDLL(str(library))
    fn = lib.rune_linux_login_item
    fn.argtypes = (ctypes.c_char_p, ctypes.c_int, ctypes.POINTER(ctypes.c_char_p),
                   ctypes.POINTER(ctypes.c_char_p))
    fn.restype = ctypes.c_int
    lib.rune_login_item_free.argtypes = (ctypes.c_char_p,)
    lib.rune_login_item_free.restype = None

    def request(enabled=True, args=()):
        command = (ctypes.c_char_p * (len(args) + 1))(*(arg.encode() for arg in args))
        result = ctypes.c_char_p()
        code = fn(b"dev.rune.portaltest", enabled, command, ctypes.byref(result))
        message = result.value.decode() if result.value else None
        lib.rune_login_item_free(result)
        return code, message

    unavailable = (-2, "XDG Background portal is unavailable")
    assert request() == unavailable
    portal = Portal()
    loop = GLib.MainLoop.new(None, False)
    thread = threading.Thread(target=loop.run, daemon=True)
    thread.start()
    try:
        assert request() == (1, None)
        standard = {"autostart": True, "background": True, "dbus-activatable": False}
        assert portal.calls[-1] == standard
        argv = ["Rune Notes", "--hidden", "💫", "/my path", "$HOME", "%u"]
        assert request(args=argv) == (1, None)
        assert portal.calls[-1] == {**standard, "commandline": argv}
        assert request(False, argv) == (0, None)
        assert portal.calls[-1] == {"autostart": False, "background": False, "dbus-activatable": False}
        portal.values = {"autostart": GLib.Variant("b", False)}
        assert request() == (0, None)
        portal.values = {"autostart": GLib.Variant("b", True)}
        assert request(False) == (1, None)
        portal.values = {"autostart": GLib.Variant("s", "no")}
        assert request() == (1, None)
        portal.status = 1
        assert request() == (-3, "background portal request was cancelled")
        for code in (2, 9):
            portal.status = code
            assert request() == (-1, f"background portal returned response {code}")
        portal.error = "org.freedesktop.DBus.Error.UnknownMethod"
        assert request() == unavailable
        portal.error = "org.freedesktop.portal.Error.NotAllowed"
        code, error = request()
        assert code == -1 and "rejected" in error
        portal.error = None
        portal.disconnect = True
        assert request() == (-1, "background portal disconnected before replying")
        print("Flatpak login item portal passed command-line, consent, error and disconnection checks")
    finally:
        loop.quit()
        thread.join()
        if portal.problem:
            raise portal.problem


def run():
    with tempfile.TemporaryDirectory(prefix="rune-login-test-") as tmp:
        folder = Path(tmp)
        source = ROOT / "Sources/CRuneDesktopServices"
        library = folder / "liblogin.so"
        flags = shlex.split(subprocess.check_output(["pkg-config", "--cflags", "--libs", "gio-2.0"], text=True))
        subprocess.run([os.environ.get("CC", "cc"), "-std=gnu11", "-fPIC", "-shared", "-pthread",
                        "-I", str(source / "include"), str(source / "login_item.c"),
                        str(source / "portal_request.c"), "-o", str(library), *flags], check=True)
        config = folder / "bus.conf"
        config.write_text(f"""<busconfig><type>session</type><listen>unix:tmpdir={tmp}</listen>
          <policy context="default"><allow own="*"/><allow send_destination="*"/>
          <allow receive_sender="*"/></policy></busconfig>""")
        subprocess.run(["dbus-run-session", "--config-file", str(config), "--", sys.executable,
                        str(Path(__file__).resolve()), "--client", str(library)], check=True, timeout=30)


if __name__ == "__main__":
    if len(sys.argv) == 3 and sys.argv[1] == "--client":
        client(Path(sys.argv[2]))
    else:
        run()
