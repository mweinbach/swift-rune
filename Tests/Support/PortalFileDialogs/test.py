#!/usr/bin/env python3
"""Run FileChooser worker and Request.Close integration on an isolated bus.

Requires Gio, PyGObject, dbus-run-session, pkg-config and a C compiler.
No desktop portal or user-facing application is started.
"""

import ctypes as c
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
OPEN = """
<arg type="s" direction="in"/><arg type="s" direction="in"/>
<arg type="a{sv}" direction="in"/><arg type="o" direction="out"/>
"""
API = Gio.DBusNodeInfo.new_for_xml(f"""
<node>
  <interface name="org.freedesktop.host.portal.Registry">
    <method name="Register"><arg type="s" direction="in"/><arg type="a{{sv}}" direction="in"/></method>
  </interface>
  <interface name="org.freedesktop.portal.FileChooser">
    <method name="OpenFile">{OPEN}</method><method name="SaveFile">{OPEN}</method>
  </interface>
  <interface name="{REQUEST}"><method name="Close"/></interface>
</node>""")


class Portal:
    def __init__(self):
        flags = Gio.DBusConnectionFlags.AUTHENTICATION_CLIENT | Gio.DBusConnectionFlags.MESSAGE_BUS_CONNECTION
        self.bus = Gio.DBusConnection.new_for_address_sync(os.environ["DBUS_SESSION_BUS_ADDRESS"], flags, None, None)
        self.registered = set()
        self.tokens = set()
        self.status = 0
        self.fail = None
        self.uris = ["file:///tmp/test%20file.txt#ignored", "file://LOCALHOST/tmp/a%3Fb?ignored"]
        self.last = None
        self.waiting = threading.Event()
        self.closed = []
        self.pending = None
        self.problem = None
        for interface in API.interfaces[:2]:
            self.bus.register_object(PATH, interface, self.method, None, None)
        self.bus.call_sync("org.freedesktop.DBus", "/org/freedesktop/DBus", "org.freedesktop.DBus",
                           "RequestName", GLib.Variant("(su)", (NAME, 0)),
                           GLib.VariantType.new("(u)"), Gio.DBusCallFlags.NONE, 3000, None)

    def method(self, bus, sender, path, interface, method, args, invocation):
        try:
            if method == "Register":
                assert args.unpack() == ("test.rune.Picker", {})
                self.registered.add(sender)
                invocation.return_value(GLib.Variant("()", ()))
                return
            if method == "Close":
                self.closed.append(path)
                if self.pending:
                    self.pending.return_value(GLib.Variant("(o)", (path,)))
                    self.pending = None
                invocation.return_value(GLib.Variant("()", ()))
                return
            parent, title, options = args.unpack()
            token = options["handle_token"]
            assert token not in self.tokens
            self.tokens.add(token)
            if title != "deadline":
                assert sender in self.registered
                assert token.startswith("rune_file_dialog_")
                assert options["modal"]
                assert bytes(options["current_folder"]) == b"/tmp/rune\0"
            if self.fail:
                invocation.return_dbus_error(self.fail, "refused")
                return
            request = f"{PATH}/request/alternative/{token}"
            self.last = (method, parent, options)
            if title == "race":
                predicted = f"{PATH}/request/{sender.lstrip(':').replace('.', '_')}/{token}"
                self.bus.register_object(predicted, API.interfaces[2], self.method, None, None)
                self.pending = invocation
                self.waiting.set()  # Cancel the RPC before it can return any object path.
                return
            if title in ("wait", "deadline"):
                self.bus.register_object(request, API.interfaces[2], self.method, None, None)
                if title == "wait":
                    # The second test covers cancellation after the portal has
                    # redirected us to a non-standard Request object path.
                    GLib.timeout_add(100, self.waiting.set)
            else:
                payload = {"uris": GLib.Variant("as", self.uris)}
                if method == "SaveFile":
                    payload["current_filter"] = GLib.Variant("(sa(us))", options["filters"][1])
                # Early and unrelated replies exercise both the pre-subscription
                # and the returned-object-path filter.
                bus.emit_signal(sender, request + "_other", REQUEST, "Response",
                                GLib.Variant("(ua{sv})", (8, {})))
                bus.emit_signal(sender, request, REQUEST, "Response",
                                GLib.Variant("(ua{sv})", (self.status, payload)))
            invocation.return_value(GLib.Variant("(o)", (request,)))
        except Exception as exc:
            self.problem = exc
            invocation.return_dbus_error("org.freedesktop.DBus.Error.Failed", "fixture failed")


def client(library):
    lib = c.CDLL(str(library))
    ptr, text, num, size = c.c_void_p, c.c_char_p, c.c_int, c.c_size_t

    def bind(name, result, *args):
        fn = getattr(lib, name)
        fn.restype, fn.argtypes = result, args
        return fn

    bind("test_portal_format", None)()
    create = bind("rune_picker_create", ptr)
    free = bind("rune_picker_free", None, ptr)
    labels = bind("rune_picker_labels", num, ptr, text, text)
    add = bind("rune_picker_filter_items", num, ptr, text, text, size)
    count = bind("rune_picker_count", size, ptr)
    path = bind("rune_picker_path", text, ptr, size)
    selected = bind("rune_picker_selected_filter", size, ptr)
    start = bind("rune_portal_picker_create", ptr, text, text)
    finish = bind("rune_portal_picker_free", None, ptr)
    cancel = bind("rune_portal_picker_cancel", None, ptr)
    run = bind("rune_portal_picker_show", num, ptr, ptr, num, num, num, text, text, text)
    reason = bind("rune_portal_picker_error", text, ptr)

    def ask(save=False, folder=False, many=False, *, parent=b"wayland:abc", wait=False, prompt=None):
        job = start(parent, b" test.rune.Picker\n")
        picker = create()
        assert labels(picker, b"Old label", b"Name")
        assert labels(picker, prompt, b"Never sent to the portal")
        for name, pattern in [(b"Text", b"\1*.[tT][xX][tT]\0"), (b"Images", b"\2image/png\0\1*.jpg\0")]:
            assert add(picker, name, pattern, len(pattern)) == 1
        assert not add(picker, b"Bad", b"\3bad\0", 5)
        if wait:
            portal.waiting.clear()
            def stop():
                assert portal.waiting.wait(3)
                cancel(job)

            thread = threading.Thread(target=stop)
            thread.start()
        status = run(job, picker, save, folder, many, wait if wait else b"Choose", b"/tmp/rune", b"preset.png")
        if wait:
            thread.join()
        result = status, [path(picker, i) for i in range(count(picker))], selected(picker), reason(job)
        finish(job)
        free(picker)
        return result

    assert ask()[0] == -2
    portal = Portal()
    loop = GLib.MainLoop.new(None, False)
    thread = threading.Thread(target=loop.run, daemon=True)
    thread.start()
    try:
        assert ask(many=True) == (1, [b"/tmp/test file.txt", b"/tmp/a?b"], 0, None)
        method, parent, options = portal.last
        assert method == "OpenFile" and parent == "wayland:abc" and options["multiple"]
        assert "accept_label" not in options and "name_field_label" not in options
        assert options["filters"] == [("Text", [(0, "*.[tT][xX][tT]")]),
                                      ("Images", [(1, "image/png"), (0, "*.jpg")])]
        assert ask(save=True, many=True, parent=b"x11:ff") == (1, [b"/tmp/test file.txt"], 2, None)
        method, parent, options = portal.last
        assert method == "SaveFile" and parent == "x11:ff" and options["current_name"] == "preset.png"
        assert "multiple" not in options
        assert ask(folder=True, many=True)[0] == 1
        options = portal.last[2]
        assert options["directory"] and "filters" not in options and "multiple" not in options
        for save, folder in ((True, False), (False, False), (False, True)):
            prompt = " Öffnen ✓ "
            assert ask(save=save, folder=folder, parent=None, prompt=prompt.encode())[0] == 1
            options = portal.last[2]
            assert options["accept_label"] == prompt
            assert "name_field_label" not in options and "message" not in options
        # Standalone overlay choosers have no exported xdg_toplevel or XID.
        # The portal requires an empty parent identifier in both cases.
        for owner in (None, b""):
            assert ask(parent=owner) == (1, [b"/tmp/test file.txt"], 0, None)
            assert portal.last[:2] == ("OpenFile", "")
            assert ask(save=True, parent=owner) == (1, [b"/tmp/test file.txt"], 2, None)
            assert portal.last[:2] == ("SaveFile", "")
        portal.uris = ["file:///tmp/ok", "file://foreign.invalid/mount"]
        assert ask()[0] == 1
        assert ask(many=True)[0] == -1
        portal.uris = ["file:///tmp/a%00b"]
        assert ask()[0] == -1
        portal.uris = []
        assert ask()[0] == 0
        for status in (1, 2, 8):
            portal.status = status
            assert ask()[0] == (0 if status <= 2 else -1)
        portal.fail = "org.freedesktop.DBus.Error.UnknownInterface"
        assert ask()[0] == -2
        portal.fail = "org.freedesktop.portal.Error.NotAllowed"
        assert ask()[0] == -1
        portal.fail = None
        assert ask(wait=b"race")[0] == 0
        assert len(portal.closed) == 1 and "/alternative/" not in portal.closed[0]
        assert ask(wait=b"wait")[0] == 0
        assert len(portal.closed) == 2 and "/alternative/" in portal.closed[1]
        assert bind("test_portal_deadline", num)() == 1
        assert len(portal.closed) == 3 and "/alternative/" in portal.closed[2]
        assert ask(wait=b"wait", parent=None)[0] == 0
        assert len(portal.closed) == 4 and "/alternative/" in portal.closed[3]
        print("Portal parents, filters, URI lists, cancellation, deadline, error and fallback checks passed.")
    finally:
        loop.quit()
        thread.join()
        if portal.problem:
            raise portal.problem


def run():
    with tempfile.TemporaryDirectory(prefix="rune-portal-file-") as tmp:
        folder = Path(tmp)
        source = ROOT / "Sources/CRuneDesktopServices"
        library = folder / "libpicker.so"
        flags = shlex.split(subprocess.check_output(["pkg-config", "--cflags", "--libs", "gio-2.0"], text=True))
        subprocess.run([os.environ.get("CC", "cc"), "-std=gnu11", "-fPIC", "-shared", "-pthread",
                        "-Wall", "-Wextra", "-Werror", "-Wl,-z,defs", "-I", str(source / "include"), "-I", str(source),
                        str(source / "storage.c"), str(source / "portal_request.c"), str(source / "portal_picker.c"),
                        str(Path(__file__).with_name("Probe.c")), "-o", str(library), *flags], check=True)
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
