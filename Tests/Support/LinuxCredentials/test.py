#!/usr/bin/env python3
"""Exercise Credentials.systemDirect() against an isolated, activation-free bus.

Run /usr/bin/python3 Tests/Support/LinuxCredentials/test.py <Swift Testing executable>.
No object or service from the desktop session is used.
"""
import os
from pathlib import Path
import subprocess
import sys
import tempfile

from gi.repository import Gio, GLib


NAME = "org.freedesktop.secrets"
ROOT = "/org/freedesktop/secrets"
SERVICE = "org.freedesktop.Secret.Service"
ITEM = "org.freedesktop.Secret.Item"
SESSION = "org.freedesktop.Secret.Session"
PROMPT = "org.freedesktop.Secret.Prompt"
COLLECTION = "org.freedesktop.Secret.Collection"
PROPS = "org.freedesktop.DBus.Properties"
LOGIN = ROOT + "/collection/login"
V = GLib.Variant


def exercise(runner):
    address = os.environ["DBUS_SESSION_BUS_ADDRESS"]
    flags = Gio.DBusConnectionFlags.AUTHENTICATION_CLIENT | Gio.DBusConnectionFlags.MESSAGE_BUS_CONNECTION
    bus = Gio.DBusConnection.new_for_address_sync(address, flags, None, None)
    failures, calls, prompts = [], [], []
    items, pending, sessions = {}, {}, {}
    collection = "/"
    retried = False
    unlocked = False
    cancelled = False
    scope = None

    def register(path, interface, methods):
        xml = f'<node><interface name="{interface}">'
        for method_name, args, results in methods:
            xml += f'<method name="{method_name}">'
            xml += "".join(f'<arg type="{a}" direction="in"/>' for a in args)
            xml += "".join(f'<arg type="{a}" direction="out"/>' for a in results)
            xml += '</method>'
        info = Gio.DBusNodeInfo.new_for_xml(xml + '</interface></node>')
        bus.register_object(path, info.interfaces[0], method, None, None)

    def prompt(sender, result, dismiss=False):
        path = ROOT + "/prompt/p" + str(len(prompts))
        prompts.append(path)
        pending[path] = sender, dismiss, result
        register(path, PROMPT, [("Prompt", ["s"], [])])
        return path

    def method(_bus, sender, path, interface, name, parameters, reply):
        nonlocal collection, retried, unlocked, cancelled, scope
        args = parameters.unpack()
        calls.append(name)
        try:
            if name == "OpenSession":
                assert args == ("plain", "") and sender not in sessions
                session = ROOT + "/session/s" + str(len(calls))
                register(session, SESSION, [("Close", [], [])])
                sessions[sender] = session
                return reply.return_value(V("(vo)", (V("s", ""), session)))
            assert sender in sessions
            if name == "Close":
                assert sessions.pop(sender) == path
                return reply.return_value(None)
            if name == "SearchItems":
                attrs = args[0]
                assert attrs["xdg:schema"] == "dev.rune.Credential"
                assert set(attrs) in ({"service", "xdg:schema"}, {"service", "account", "xdg:schema"})
                scope = scope or attrs["service"]
                assert attrs["service"] == scope and scope.startswith("dev.rune.test.")
                matched = [p for p, it in items.items() if attrs.items() <= it["attrs"].items()]
                return reply.return_value(V("(aoao)", ([p for p in matched if not items[p]["locked"]],
                                                       [p for p in matched if items[p]["locked"]])))
            if name == "ReadAlias":
                assert args == ("default",)
                return reply.return_value(V("(o)", (collection,)))
            if name == "CreateCollection":
                assert args == ({COLLECTION + ".Label": "Login"}, "default") and collection == "/"
                collection = LOGIN
                return reply.return_value(V("(oo)", ("/", prompt(sender, V("o", LOGIN)))))
            if name == "Unlock":
                paths = args[0]
                assert paths
                if paths == [LOGIN] and unlocked:
                    return reply.return_value(V("(aoo)", (paths, "/")))
                unlocked = True
                for item in paths:
                    if item != LOGIN:
                        assert items[item]["locked"]
                        items[item]["locked"] = False
                return reply.return_value(V("(aoo)", ([], prompt(sender, V("ao", paths)))))
            if name == "Prompt":
                expected, dismissed, data = pending.pop(path)
                assert sender == expected and args == ("",)
                # Emit before the method response. The client must subscribe first.
                bus.emit_signal(sender, path, PROMPT, "Completed", V("(bv)", (dismissed, data)))
                return reply.return_value(None)
            if name == "CreateItem":
                props, (session, params, data, mime), replace = args
                attrs = props[ITEM + ".Attributes"]
                account = attrs["account"]
                assert attrs == {"xdg:schema": "dev.rune.Credential", "service": scope, "account": account}
                assert scope and props[ITEM + ".Label"] == f"{account} @ {scope}"
                assert session == sessions[sender] and not params and mime == "application/octet-stream"
                assert path == LOGIN and replace and unlocked
                item = path + "/i" + str(len(calls))
                register(item, ITEM, [("GetSecret", ["o"], ["(oayays)"]), ("Delete", [], ["o"])])
                register(item, PROPS, [("Get", ["s", "s"], ["v"])])
                items[item] = dict(attrs=attrs, bytes=data, modified=len(calls), locked=False)
                if account == "A\u0301":
                    for key in items:
                        if key != item:
                            items[key]["locked"] = True
                    return reply.return_value(V("(oo)", ("/", prompt(sender, V("o", item)))))
                return reply.return_value(V("(oo)", (item, "/")))
            entry = items[path]
            assert not entry["locked"]
            if name == "Get":
                assert args[0] == ITEM
                value = {"Modified": V("t", entry["modified"]), "Attributes": V("a{ss}", entry["attrs"])}
                return reply.return_value(V("(v)", (value[args[1]],)))
            if name == "GetSecret":
                assert args == (sessions[sender],)
                secret = (args[0], [], entry["bytes"], "application/octet-stream")
                return reply.return_value(V("((oayays))", (secret,)))
            assert name == "Delete"
            account = entry["attrs"]["account"]
            if account == "Á" and not cancelled:
                cancelled = True
                return reply.return_value(V("(o)", (prompt(sender, V("s", ""), True),)))
            if account == "still-there" and not retried:
                retried = True
                return reply.return_dbus_error("org.freedesktop.DBus.Error.UnknownMethod", "method unavailable")
            del items[path]
            if account == "gone":
                return reply.return_dbus_error("org.freedesktop.Secret.Error.NoSuchObject", "item vanished")
            if account == "unknown":
                return reply.return_dbus_error("org.freedesktop.DBus.Error.UnknownMethod", "item disappeared")
            result = prompt(sender, V("s", "")) if account == "Á" else "/"
            return reply.return_value(V("(o)", (result,)))
        except Exception as error:
            failures.append((interface, name, repr(error)))
            reply.return_dbus_error("org.freedesktop.DBus.Error.Failed", "unexpected call")

    register(ROOT, SERVICE, [("OpenSession", ["s", "v"], ["v", "o"]),
                             ("SearchItems", ["a{ss}"], ["ao", "ao"]),
                             ("Unlock", ["ao"], ["ao", "o"]),
                             ("ReadAlias", ["s"], ["o"]),
                             ("CreateCollection", ["a{sv}", "s"], ["o", "o"])])
    register(LOGIN, COLLECTION, [("CreateItem", ["a{sv}", "(oayays)", "b"], ["o", "o"])])
    result = bus.call_sync("org.freedesktop.DBus", "/org/freedesktop/DBus", "org.freedesktop.DBus",
                           "RequestName", V("(su)", (NAME, 0)), GLib.VariantType.new("(u)"),
                           Gio.DBusCallFlags.NONE, 3000, None)
    assert result.unpack() == (1,)
    env = {**os.environ, "RUNE_TEST_SECRET_BUS": address, "G_DEBUG": "fatal-criticals"}
    with subprocess.Popen([runner, "--filter", "privateCredentialTransport"], env=env) as tests:
        loop = GLib.MainLoop()

        def poll():
            if tests.poll() is None:
                return True
            loop.quit()
            return False

        GLib.timeout_add(25, poll)
        loop.run()
        assert not failures, failures
        assert tests.wait() == 0
    assert cancelled and retried and not (sessions or items or pending)
    assert len(prompts) == 6 and calls.count("GetSecret") == 6, calls
    assert calls.count("OpenSession") == calls.count("Close") > 0
    print(f"Secret Service transport passed ({len(calls)} calls, {len(prompts)} prompts)")


if __name__ == "__main__":
    if len(sys.argv) == 3 and sys.argv[1] == "--service":
        exercise(sys.argv[2])
    elif len(sys.argv) == 2:
        with tempfile.TemporaryDirectory() as tmp:
            config = Path(tmp) / "bus.conf"
            config.write_text(f"""<busconfig><type>session</type><listen>unix:tmpdir={tmp}</listen>
              <policy context="default"><allow own="*"/><allow send_destination="*"/>
              <allow receive_sender="*"/></policy></busconfig>""")
            subprocess.run(["dbus-run-session", "--config-file", str(config), "--", sys.executable,
                            str(Path(__file__).resolve()), "--service", str(Path(sys.argv[1]).resolve())],
                           timeout=45, check=True)
    else:
        sys.exit("Pass the Swift Testing executable as the only argument")
