#!/usr/bin/env python3
"""Exercise the public Rune floating overlay under isolated X11, Sway and Weston sessions.

Build with swift build --package-path Tests/Support/LinuxOverlay. Run as a non-root
user: python3 Tests/Support/LinuxOverlay/run.py {x11,sway,sway-outside,sway-dock,weston,xwayland} /path/to/OverlayProbe
[captures]. Requires Xvfb, xauth, xdotool, xcompmgr, python3-pil, python3-pyatspi, python3-xlib, ImageMagick,
libgtk-layer-shell0, Sway/swaymsg and grim for wlroots, and Weston for the
missing-protocol check.
"""
import argparse
from contextlib import ExitStack
from io import BytesIO
import json
import os
from pathlib import Path
import re
import subprocess
import sys
import tempfile
import time

from PIL import Image


def wait(description, predicate, timeout=12):
    end = time.monotonic() + timeout
    while time.monotonic() < end:
        result = predicate()
        if result:
            return result
        time.sleep(0.06)
    raise RuntimeError(f"Timed out waiting for {description}")


def stop(process):
    if process.poll() is None:
        process.terminate()
        try:
            process.wait(timeout=3)
        except subprocess.TimeoutExpired:
            process.kill()
            process.wait()


def test(args, directory, runtime):
    env = dict(os.environ, XDG_RUNTIME_DIR=str(runtime), RUNE_GPU_INFO="1",
               RUNE_PLAYGROUND="0", SDL_AUDIODRIVER="dummy", GALLIUM_DRIVER="llvmpipe",
               LIBGL_ALWAYS_SOFTWARE="1", XDG_CACHE_HOME=str(runtime))
    env.pop("NO_AT_BRIDGE", None)
    # Set DISPLAY only via this invocation's Xvfb. The native Wayland app receives
    # just the isolated socket, even if the shell running the test uses XWayland.
    for key in ("WAYLAND_DISPLAY", "WAYLAND_SOCKET", "SWAYSOCK", "I3SOCK"):
        env.pop(key, None)

    def run(*args):
        return subprocess.check_output(args, env=env, timeout=4)

    with ExitStack() as children:
        def launch(name, args, child_env=env):
            log = children.enter_context((directory / f"{name}.log").open("wb"))
            proc = subprocess.Popen(args, env=child_env, stdin=subprocess.PIPE, stdout=log, stderr=log)
            children.callback(stop, proc)
            return proc

        if args.backend == "x11":
            env.update(SDL_VIDEODRIVER="x11", GDK_BACKEND="x11", XDG_SESSION_TYPE="x11")
            launch("xcompmgr", ["xcompmgr", "-n"])
        else:
            if args.backend == "sway":
                config = directory / "sway.conf"
                config.write_text("xwayland disable\noutput * mode 800x600\n"
                                  "default_border none\nseat * fallback true\n")
                launch("sway", ["sway", "-c", config],
                       dict(env, WLR_BACKENDS="x11", WLR_RENDERER="pixman",
                            WLR_X11_OUTPUTS="2" if args.multi else "1",
                            WLR_NO_HARDWARE_CURSORS="1", WLR_LIBINPUT_NO_DEVICES="1"))
                env["SWAYSOCK"] = str(wait("private Sway IPC", lambda:
                    next((p for p in runtime.glob("sway-ipc*.sock") if p.is_socket()), None)))
            else:
                launch("weston", ["weston", "-B", "x11", "--renderer=pixman", "--no-config",
                                  "--width=800", "--height=600", "--idle-time=0"])
            socket = wait("private compositor", lambda:
                next((p for p in runtime.glob("wayland-*") if p.is_socket()), None))
            env.update(SDL_VIDEODRIVER="wayland", GDK_BACKEND="wayland",
                       WAYLAND_DISPLAY=socket.name, XDG_SESSION_TYPE="wayland")

        client_env = dict(env)
        if args.backend == "xwayland":
            # This is a private fallback X server. Weston does not provide
            # layer-shell, so SDL stays on Wayland and only the panel uses X.
            from Xlib import Xatom, display
            client_env["GDK_BACKEND"] = "wayland,x11"
            connection = display.Display(env["DISPLAY"])
            try:
                connection.screen().root.change_property(
                    Xatom.RESOURCE_MANAGER, Xatom.STRING, 8, b"Xft.dpi: 120\n")
                connection.sync()
            finally:
                connection.close()
        elif args.backend != "x11":
            client_env.pop("DISPLAY", None)
            client_env["WAYLAND_DEBUG"] = "client"
        if args.backend == "weston":
            client_env["RUNE_OVERLAY_TEST_APP_ID"] = "org.rune.tests.Overlay"
        app = launch("probe", [args.binary], client_env)
        log = directory / "probe.log"

        def lines():
            if app.poll() is not None:
                raise RuntimeError(f"Probe exited {app.returncode}: {log.read_text(errors='replace')}")
            return log.read_text(errors="replace").splitlines()

        def send_command(command):
            previous = lines().count("command " + command)
            app.stdin.write((command + "\n").encode())
            app.stdin.flush()
            wait(command, lambda: lines().count("command " + command) > previous)

        def snapshot():
            if args.backend == "sway":
                data = run("grim", "-s", "1", "-") if args.fractional else run("grim", "-")
            else:
                data = run("import", "-silent", "-window", "root", "png:-")
            return Image.open(BytesIO(data)).convert("RGB")

        def set_input(mode):
            previous = len(lines())
            send_command(mode)
            # A public setter queues native work. Wait for the host's input region
            # before issuing the pointer event from a second client.
            if args.backend == "sway":
                def committed():
                    surface = None
                    for line in lines()[previous:]:
                        if ".set_input_region(" in line and (mode != "all" or "(nil)" in line):
                            surface = line.partition(".set_input_region(")[0].split()[-1]
                        elif surface and surface + ".commit()" in line:
                            return True
                    return False
                wait(mode + " input region commit", committed)
                snapshot()
            else:
                from Xlib import display
                from Xlib.ext import shape
                connection = display.Display(env["DISPLAY"])
                try:
                    xid = int(run("xdotool", "search", "--onlyvisible", "--name", "^Rune overlay probe$").splitlines()[0])
                    window = connection.create_resource_object("window", xid)
                    wait(mode + " X Shape input region", lambda:
                        bool(window.shape_get_rectangles(shape.SK.Input).rectangles) == (mode == "all"))
                finally:
                    connection.close()

        def click(x, y):
            if args.backend == "sway":
                run("swaymsg", "-s", env["SWAYSOCK"], f"seat seat0 cursor set {x} {y}")
                run("swaymsg", "-s", env["SWAYSOCK"], "seat seat0 cursor press button1")
                run("swaymsg", "-s", env["SWAYSOCK"], "seat seat0 cursor release button1")
            else:
                run("xdotool", "mousemove", str(x), str(y), "click", "1")

        def assert_color(label, xy, rgb):
            def match():
                if app.poll() is not None:
                    raise RuntimeError(f"Probe exited {app.returncode} during {label}. See {log}")
                frame = snapshot()
                px = frame.getpixel(xy)
                return frame if max(abs(a - b) for a, b in zip(px, rgb)) < 6 else None
            try:
                result = wait(label, match)
            except RuntimeError:
                snapshot().save(directory / (label + "-failed.png"))
                raise
            result.save(directory / (label + ".png"))
            return result

        if args.multi:
            outputs = json.loads(run("swaymsg", "-t", "get_outputs", "-r"))
            assert len(outputs) == 2 and all(o["rect"]["width"] == 800 for o in outputs)
            outputs.sort(key=lambda o: o["rect"]["x"])

            def events():
                return [line.split()[0] for line in lines()
                        if line.startswith(("outside-click", "panel-click", "underlay-click"))]

            def check_click(x, y, expected=None):
                before = events()
                click(x, y)
                wait(f"click at {x}, {y}", lambda: len(events()) > len(before))
                delivered = events()[len(before):]
                assert len(delivered) == 1 and (expected is None or delivered[0] == expected), (
                    x, y, expected, delivered)
                return delivered[0]

            def surfaces():
                return [line for line in lines() if ".get_layer_surface(" in line
                        and '"rune-test-outside"' in line]

            def region_updates():
                return sum(".set_input_region(" in line for line in lines())

            send_command("outside")
            wait("two output catchers", lambda: len(surfaces()) == 2)
            wait("panel presentation", lambda: any("Rune outside panel" in line
                                                    and ".get_layer_surface(" in line for line in lines()))
            wait("input on both outputs", lambda: region_updates() >= 3)
            # GDK monitor ordering is independent of the compositor's output order.
            panel, other = outputs
            if check_click(panel["rect"]["x"] + 400, 86) != "panel-click":
                panel, other = other, panel
                check_click(panel["rect"]["x"] + 400, 86, "panel-click")
            panel_x, other_x = panel["rect"]["x"], other["rect"]["x"]
            for output in (panel, other):
                # A real underlay lets us assert positive delivery through a
                # hole or band, instead of inferring it from a missing event.
                run("swaymsg", '[title="Rune overlay underlay"] move to output ' + output["name"])
                x = output["rect"]["x"]
                check_click(x + 180, 210, "outside-click")
                for dx, y in [(180, 8), (789, 210), (180, 590), (8, 210)]:
                    check_click(x + dx, y, "underlay-click")
                check_click(x + 350, 184, "underlay-click" if x == panel_x else "outside-click")
            run("swaymsg", '[title="Rune overlay underlay"] move to output ' + panel["name"])
            updates = region_updates()
            send_command("bottom")
            send_command("replace-outside")
            wait("translated catcher hole", lambda: region_updates() > updates)
            check_click(panel_x + 350, 184, "outside-click")
            check_click(panel_x + 350, 421, "underlay-click")
            check_click(other_x + 350, 421, "outside-click")
            assert len(surfaces()) == 2, "moving the panel recreated a catcher"
            send_command("hide")
            check_click(panel_x + 180, 210, "underlay-click")
            send_command("show")
            wait("catchers restored on both outputs", lambda: len(surfaces()) == 4)
            check_click(other_x + 180, 210, "outside-click")
            send_command("clear-outside")
            check_click(panel_x + 180, 210, "underlay-click")
        elif args.dock:
            def has_frame(w, h):
                send_command("status")
                frames = [line.split() for line in lines() if line.startswith("frame ")]
                return frames and frames[-1][1:3] == [str(w), str(h)]

            send_command("dock")
            wait("logical output width after two insets", lambda: has_frame(780, 44))
            send_command("grow")
            wait("live height changed without a width request", lambda: has_frame(780, 66))
            send_command("insets")
            wait("live change to margins", lambda: has_frame(740, 66))
            send_command("unspan")
            wait("stored width restored", lambda: has_frame(160, 66))
            send_command("span")
            wait("compositor controls width again", lambda: has_frame(740, 66))
            assert lines().count("dock-created") == 1
            assert sum(".get_layer_surface(" in line for line in lines()) == 1
        elif args.fractional:
            blue, green, magenta = (0, 0, 255), (0, 255, 0), (255, 0, 255)
            send_command("create")
            assert_color("whole-backdrop", (400 - 14, 86), green)

            def backing(width, height):
                send_command("status")
                frames = [line.split() for line in lines() if line.startswith("frame ")]
                return frames and frames[-1][1:3] == [str(width), str(height)] and int(frames[-1][-1])

            def change_scale(value, color):
                run("swaymsg", "-s", env["SWAYSOCK"], f"output * scale {value}")
                wait(f"fractional backing {value}", lambda: backing(round(180 * value), round(100 * value)))
                centre = int(400 / value)
                image = assert_color(f"panel-{value}", (centre - 14, 86), color)
                assert image.getpixel((centre - 68, 86)) == blue, "opaque padding over the underlay"
                return centre

            x = change_scale(1.25, green)
            click(x - 68, 86)
            wait("scaled negative hit", lambda: "underlay-click 1" in lines())
            click(x + 24, 86)
            wait("scaled positive hit", lambda: "overlay-click 1" in lines())
            x = change_scale(1.5, magenta)
            send_command("hide")
            wait("hidden callback", lambda: "after-hidden nested" in lines())
            assert_color("hidden-backdrop", (x - 14, 86), blue)
            send_command("show")
            wait("renewed fractional role", lambda: backing(270, 150))
            assert_color("restored-panel", (x - 14, 86), magenta)
            click(x - 24, 86)
            wait("restored input", lambda: "overlay-click 2" in lines())
            change_scale(1, green)
            viewports = [line for line in lines() if "wp_viewport#" in line and ".set_destination(180, 100)" in line]
            assert len(viewports) >= 2, "missing viewport after remap"
        elif args.backend == "xwayland":
            send_command("xwayland")
            wait("hidden XWayland prewarm at 125%", lambda:
                 "hidden-pass OpenGL 225x125" in lines())
            send_command("show")
            def submitted(since=0):
                send_command("status")
                frames = [line.split() for line in lines() if line.startswith("frame ")]
                return frames and int(frames[-1][-1]) > since

            wait("visible XWayland panel", submitted)
            assert any(line.startswith("status available XWayland OpenGL") for line in lines())
            frames = [line.split() for line in lines() if line.startswith("frame ")]
            assert frames[-1][1:3] == ["225", "125"] and int(frames[-1][-1]) > 0
            click(400, 108)
            wait("scaled overlay click", lambda: "overlay-click 1" in lines())
            set_input("none")
            set_input("all")
            click(400, 108)
            wait("watch after shape changes", lambda: "overlay-click 2" in lines())
            send_command("hide")
            wait("hidden callbacks", lambda: "after-hidden nested" in lines())
            send_command("status")
            previous = int([line for line in lines() if line.startswith("frame ")][-1].split()[-1])
            send_command("show")
            wait("remapped X window", lambda: submitted(previous))
            click(400, 108)
            wait("remapped overlay press", lambda: "overlay-click 3" in lines())
        elif args.backend == "weston":
            send_command("create")
            def has_capabilities(click):
                send_command("status")
                reports = [line for line in lines() if line.startswith("capabilities ")]
                fields = ["unsupported"] * 9
                fields[2] = click
                return reports and reports[-1].split()[1:] == fields

            def toplevel():
                if not has_capabilities("unsupported"):
                    return False
                frames = [line.split() for line in lines() if line.startswith("frame ")]
                return (any(line.startswith("status available Wayland toplevel OpenGL") for line in lines())
                        and frames and frames[-1][1:3] == ["180", "100"] and int(frames[-1][-1]) > 0)

            wait("transparent fallback toplevel", toplevel)
            assert not any(".get_layer_surface(" in line for line in lines())
            assert any('.set_app_id("org.rune.tests.Overlay")' in line for line in lines())
            for mode in ("none", "all", "regions"):
                send_command(mode)
                wait("toplevel " + mode, lambda: has_capabilities(
                    "unsupported" if mode == "regions" else "supported"))
            before_hide = len(lines())
            send_command("hide")
            wait("hidden toplevel callbacks", lambda: "after-hidden nested" in lines())
            assert any("xdg_toplevel" in line and ".destroy()" in line for line in lines()[before_hide:])
            send_command("show")
            wait("remapped fallback toplevel", toplevel)
            send_command("release")
            before_lock = len(lines())
            send_command("unowned-lock-surface")

            def rejected():
                send_command("status")
                return any(line.startswith("status unavailable ") and "lock" in line.lower()
                           for line in lines()[before_lock:])

            wait("unowned lock role must not fall back", rejected)
            assert not any(".get_toplevel(" in line or ".get_layer_surface(" in line
                           for line in lines()[before_lock:])
        else:
            blue, green, magenta = (0, 0, 255), (0, 255, 0), (255, 0, 255)
            width, height = assert_color("underlay", (400, 86), blue).size
            hit = (width // 2, 36 + 50)
            # A compositor using software cursors can include the cursor in grim's image.
            sample = (hit[0] - 16, hit[1])
            empty = (width // 2 - 72, 36 + 50)
            send_command("prewarm")
            wait("hidden custom GPU pass", lambda: "hidden-pass OpenGL 180x100" in lines())
            assert_color("prewarm-hidden", sample, blue)
            send_command("status")
            assert [line for line in lines() if line.startswith("frame ")][-1].split()[-1] == "0"
            send_command("release")
            click(*hit)
            wait("underlay input", lambda: "underlay-click 1" in lines())
            send_command("create")
            assert_color("regions-off", sample, green)
            wait("visible custom GPU pass", lambda: "shown-pass OpenGL 180x100" in lines())
            send_command("status")
            stats = [line.split() for line in lines() if line.startswith("frame ")][-1]
            assert stats[1:3] == ["180", "100"] and int(stats[3]) > 0
            expected_surface = "Wayland layer-shell" if args.backend == "sway" else "X11"
            assert any(line.startswith(f"status available {expected_surface} OpenGL") for line in lines())
            assert any(line.startswith("created ") for line in lines())
            if args.backend == "sway":
                assert any("zwlr_layer_shell_v1" in line and ".get_layer_surface(" in line for line in lines())
            assert_color("through-transparent", empty, blue)
            click(*empty)
            wait("underlay click in transparent region", lambda: "underlay-click 2" in lines())
            click(*hit)
            wait("overlay click", lambda: "overlay-click 1" in lines())
            assert_color("regions-on", sample, magenta)
            wait("Linux popup result", lambda: "popup-answered true" in lines())
            set_input("none")
            click(*hit)
            wait("passthrough over visible control", lambda: "underlay-click 3" in lines())
            assert_color("noninteractive-visible", sample, magenta)
            set_input("all")
            click(*empty)
            click(*hit)
            wait("positive all-mode hit", lambda: "overlay-click 2" in lines())
            assert "underlay-click 4" not in lines(), "all-mode transparent padding passed a click"
            send_command("bottom")
            bottom = (width // 2, height - 28 - 50)
            bottom_sample = (bottom[0] - 16, bottom[1])
            assert_color("moved", bottom_sample, green)
            assert_color("old-position-clear", sample, blue)
            creation_count = sum(line.startswith("created ") for line in lines())
            send_command("hide")
            assert_color("hidden", bottom_sample, blue)
            wait("post-hide callback queued by another callback", lambda: "after-hidden nested" in lines())
            hidden = lines()
            commands = [line for line in hidden if line == "command hide" or line.startswith("after-hidden ")]
            assert commands == ["command hide", "after-hidden first", "after-hidden second",
                                "after-hidden third", "after-hidden nested"], commands
            assert hidden.index("shown-pass released-gpu") < hidden.index("after-hidden first")
            if args.backend == "sway":
                # A client-side hide alone is insufficient. The display must
                # acknowledge a barrier sent after the layer was destroyed.
                sequence = "\n".join(hidden[hidden.index("command hide"):hidden.index("after-hidden first")])
                assert re.search(r"zwlr_layer_surface_v1#\d+\.destroy\(\).*?"
                                 r"wl_display#\d+\.sync\(new id wl_callback#(\d+)\).*?"
                                 r"wl_callback#\1\.done\(", sequence, re.S), sequence
            click(*bottom)
            wait("hidden input recovery", lambda: "underlay-click 4" in lines())
            send_command("show")
            assert_color("restored", bottom_sample, green)
            restored_count = sum(line.startswith("created ") for line in lines())
            assert restored_count == creation_count + (args.backend == "sway"), "unexpected native host recreation"
            import pyatspi
            from gi.repository import GLib
            desktop = pyatspi.Registry.getDesktop(0)

            def find_control():
                context = GLib.MainContext.default()
                while context.pending():
                    context.iteration(False)
                return pyatspi.findDescendant(desktop, lambda obj:
                    obj.name == "Overlay toggle" and obj.getRole() == pyatspi.ROLE_PUSH_BUTTON)

            toggle = wait("AT-SPI overlay button", find_control)
            # A decoration plugin also creates a GTK accessibility tree on
            # Wayland. Both accessible controls must belong to the Rune root.
            assert pyatspi.findDescendant(desktop, lambda obj:
                obj.name == "Underlay toggle" and obj.getRole() == pyatspi.ROLE_PUSH_BUTTON)
            action = toggle.queryAction()
            assert action.nActions >= 1 and action.doAction(0), "AT-SPI press was rejected"
            wait("AT-SPI dispatch to Rune", lambda: "overlay-click 3" in lines())
            assert_color("assistive-press", bottom_sample, magenta)
            # Feed real pointer motion into the private display. On Sway this
            # goes through its nested X11 input backend and reaches Rune on Wayland.
            run("xdotool", "mousemove", *map(str, bottom), "mousedown", "1")
            wait("drag press", lambda: "drag-press" in lines())
            run("xdotool", "mousemove", str(bottom[0]+20), str(bottom[1]))
            wait("Linux overlay snapshot", lambda: "drag-preview 64x36" in lines())
            # The compositor holds a real drag until the physical button
            # comes up. Drop over the source with no accepting target.
            assert not any(line.startswith("drag-answered ") for line in lines())
            run("xdotool", "mouseup", "1")
            # Wayland receives wl_data_source.cancelled without a negotiated
            # drop. X11 names the no-target case explicitly.
            if args.backend == "sway":
                wait("Wayland cancelled drag", lambda: "drag-answered cancelled" in lines())
                assert any("wl_data_device" in line and ".start_drag(" in line for line in lines())
                assert any("wl_data_source" in line and ".cancelled()" in line for line in lines())
            else:
                wait("X11 rejected drop", lambda: "drag-answered notAccepted" in lines())
            assert sum(line.startswith("drag-answered ") for line in lines()) == 1
            send_command("fade-reopen")
            assert_color("reshown", bottom_sample, magenta)
            assert "after-fade" not in lines(), "a cancelled hide released its callbacks"
            send_command("fade")
            wait("callback after fade", lambda: "after-fade" in lines())
            assert_color("faded", bottom_sample, blue)
            assert lines().count("after-fade") == 1
            send_command("release")
            assert_color("released", bottom_sample, blue)
            wait("AT-SPI overlay removal", lambda: not find_control())
            click(*bottom)
            wait("released input recovery", lambda: "underlay-click 5" in lines())

        app.stdin.write(b"quit\n")
        app.stdin.flush()
        assert app.wait(timeout=5) == 0
        print(f"{args.backend} native overlay passed. Evidence in {directory}")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("backend", choices=["x11", "sway", "sway-outside", "sway-dock", "sway-scale", "weston", "xwayland"])
    parser.add_argument("binary", type=lambda p: str(Path(p).resolve()))
    parser.add_argument("captures", nargs="?", type=Path)
    parser.add_argument("--private-display", action="store_true", help=argparse.SUPPRESS)
    args = parser.parse_args()
    args.multi = args.backend == "sway-outside"
    args.dock = args.backend == "sway-dock"
    args.fractional = args.backend == "sway-scale"
    if args.multi or args.dock or args.fractional:
        args.backend = "sway"
    if not args.private_display:
        if os.geteuid() == 0 and args.backend == "sway":
            parser.error("Run the private Sway session as an unprivileged user.")
        env = {k: v for k, v in os.environ.items() if k not in (
            "DISPLAY", "WAYLAND_DISPLAY", "WAYLAND_SOCKET", "DBUS_SESSION_BUS_ADDRESS", "AT_SPI_BUS_ADDRESS",
            "SWAYSOCK", "I3SOCK")}
        with tempfile.TemporaryDirectory(prefix="rune-overlay-x-") as tmp:
            # The AT-SPI launcher creates its own socket under XDG_RUNTIME_DIR.
            # Keep it off the desktop and separate from concurrent probes.
            env.update(XDG_RUNTIME_DIR=tmp, XDG_CACHE_HOME=tmp, XDG_CONFIG_HOME=tmp)
            authority = Path(tmp) / "Xauthority"
            authority.touch(mode=0o600)
            sys.exit(subprocess.call([
                "dbus-run-session", "--", "xvfb-run", "-a", "-f", authority,
                "-s", "-screen 0 800x600x24 +extension GLX +extension Composite",
                sys.executable, __file__, "--private-display", *sys.argv[1:]
            ], env=env))
    with tempfile.TemporaryDirectory(prefix="rune-overlay-wl-") as runtime:
        if args.captures:
            args.captures.mkdir(parents=True, exist_ok=True)
            test(args, args.captures.resolve(), Path(runtime))
        else:
            with tempfile.TemporaryDirectory() as tmp:
                test(args, Path(tmp), Path(runtime))
