#!/usr/bin/env python3
"""Run with /usr/bin/python3 Tests/Support/PortalPrint/test.py on Linux.

This launches a private bus without activation directories. All jobs go to a
local fixture. The test cannot invoke a spooler or reach the user's desktop.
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
  <interface name="org.freedesktop.portal.Print">
    <method name="PreparePrint">
      <arg type="s" direction="in"/><arg type="s" direction="in"/>
      <arg type="a{sv}" direction="in"/><arg type="a{sv}" direction="in"/>
      <arg type="a{sv}" direction="in"/><arg type="o" direction="out"/>
    </method>
    <method name="Print">
      <arg type="s" direction="in"/><arg type="s" direction="in"/>
      <arg type="h" direction="in"/><arg type="a{sv}" direction="in"/>
      <arg type="o" direction="out"/>
    </method>
  </interface>
</node>""")

PDF = b"%PDF-1.4\n\x00\x01\x02\xff\n%%EOF"
JOB = "Label 🖍"


class Portal:
    def __init__(self):
        flags = Gio.DBusConnectionFlags.AUTHENTICATION_CLIENT | Gio.DBusConnectionFlags.MESSAGE_BUS_CONNECTION
        self.bus = Gio.DBusConnection.new_for_address_sync(os.environ["DBUS_SESSION_BUS_ADDRESS"], flags, None, None)
        self.calls = []
        self.names = {}
        self.status = 0
        self.ticket = GLib.Variant("u", 391)
        self.fail_at = "PreparePrint"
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
            assert self.names[sender] == "dev.rune.portaltest"
            parent, job, *body, options = args.unpack()
            assert parent == "" and job == JOB
            self.calls.append(method)
            token = options.pop("handle_token")
            assert token not in self.tokens
            self.tokens.add(token)
            values = {}
            if method == "PreparePrint":
                assert token.startswith("rune_prepare_print_")
                assert options == {"modal": True}
                settings, setup = body
                assert settings == {"orientation": "landscape", "n-copies": "3"}
                assert setup == {"PPDName": "A4", "Orientation": "landscape",
                                 "Width": 210.0, "Height": 297.0, "MarginTop": 1.5,
                                 "MarginBottom": 2.5, "MarginLeft": 3.5, "MarginRight": 4.5}
                if self.ticket is not None:
                    values = {"token": self.ticket}
            else:
                assert method == "Print"
                assert token.startswith("rune_print_")
                self.names.pop(sender)
                if self.ticket is not None and self.ticket.get_type_string() == "u":
                    assert options == {"token": self.ticket.get_uint32(), "modal": True}
                else:
                    assert options == {"modal": True}
                message = invocation.get_message()
                fds = message.get_unix_fd_list()
                assert fds.get_length() == 1 and body == [0]
                with os.fdopen(fds.get(0), "rb") as doc:
                    assert doc.read() == PDF
            if method == self.fail_at and self.error:
                invocation.return_dbus_error(self.error, "rejected")
                return
            request = f"{PATH}/request/nonstandard/{token}"
            if method == self.fail_at and self.disconnect:
                invocation.return_value(GLib.Variant("(o)", (request,)))
                bus.flush_sync(None)
                bus.close_sync(None)
                return
            # Exercise both signal orders on paths not predictable from the token.
            status = self.status if method == self.fail_at else 0
            if method == "Print":
                invocation.return_value(GLib.Variant("(o)", (request,)))
            bus.emit_signal(sender, request, REQUEST, "Response",
                            GLib.Variant("(ua{sv})", (status, values)))
            if method == "PreparePrint":
                invocation.return_value(GLib.Variant("(o)", (request,)))
        except Exception as exc:
            self.problem = exc
            invocation.return_dbus_error("org.freedesktop.DBus.Error.Failed", "fixture failed")


class Page(ctypes.Structure):
    _fields_ = [(name, ctypes.c_double) for name in ("width", "height", "top", "bottom", "left", "right")]


def client(library):
    lib = ctypes.CDLL(str(library))
    fn = lib.rune_linux_print_pdf
    fn.argtypes = (ctypes.c_char_p, ctypes.c_int, ctypes.c_char_p, ctypes.c_char_p,
                   ctypes.c_char_p, ctypes.c_uint32, Page, ctypes.POINTER(ctypes.c_uint32),
                   ctypes.POINTER(ctypes.c_char_p))
    fn.restype = ctypes.c_int
    lib.rune_print_free.argtypes = (ctypes.c_char_p,)
    lib.rune_print_free.restype = None

    def request():
        with tempfile.TemporaryFile() as file:
            file.write(PDF)
            file.seek(0)
            error = ctypes.c_char_p()
            status = ctypes.c_uint32()
            result = fn(b"dev.rune.portaltest", file.fileno(), JOB.encode(), b"A4", b"landscape", 3,
                        Page(210.0, 297.0, 1.5, 2.5, 3.5, 4.5), ctypes.byref(status), ctypes.byref(error))
            message = error.value.decode() if error.value else None
            lib.rune_print_free(error)
            assert os.fstat(file.fileno()).st_size == len(PDF)
            return result, status.value if result == 1 else None, message

    unavailable = (0, None, None)
    assert request() == unavailable
    portal = Portal()
    loop = GLib.MainLoop()
    thread = threading.Thread(target=loop.run)
    thread.start()
    try:
        for ticket in (GLib.Variant("u", 391), GLib.Variant("u", 0), None, GLib.Variant("s", "bad")):
            portal.ticket = ticket
            assert request() == (1, 0, None)
        for method in ("PreparePrint", "Print"):
            portal.fail_at = method
            for code in (1, 2, 9):
                portal.status = code
                portal.calls.clear()
                assert request() == (1, code, None)
                expected = ["PreparePrint"] if method == "PreparePrint" else ["PreparePrint", "Print"]
                assert portal.calls == expected
            portal.status = 0
            portal.error = "org.freedesktop.DBus.Error.UnknownMethod"
            assert request() == unavailable
            portal.error = "org.freedesktop.portal.Error.NotAllowed"
            result, _, error = request()
            assert result == -1 and "rejected" in error
            portal.error = None
        portal.disconnect = True
        assert request() == (-1, None, "XDG Print portal disconnected")
        print("XDG print portal passed preparation, descriptor, cancellation and fallback checks")
    finally:
        loop.quit()
        thread.join()
        if portal.problem:
            raise portal.problem


def run():
    with tempfile.TemporaryDirectory(prefix="rune-print-test-") as tmp:
        folder = Path(tmp)
        source = ROOT / "Sources/CRuneDesktopServices"
        library = folder / "libprint.so"
        flags = shlex.split(subprocess.check_output(["pkg-config", "--cflags", "--libs", "gio-2.0"], text=True))
        subprocess.run([os.environ.get("CC", "cc"), "-std=gnu11", "-fPIC", "-shared", "-pthread",
                        "-I", str(source / "include"), str(source / "print.c"),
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
