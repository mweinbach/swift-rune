import Foundation
import Testing
@testable import Rune

/// Upstream `d4cf8549d` `crates/rune/src/tooling/headless/open_window_tests.rs`: dynamic
/// `RuneMultiWindow.openWindow` hosting in headless runs (`--window KEY`, `--snap`, `--tree`,
/// `--script`, `--realtime` `onReady`, `WindowHandle.close`, duplicate keys, and `--desktop`).
@Suite("Sync3355 runtime tooling headless open_window", .serialized)
struct Sync3355RuntimeToolingHeadlessOpenWindowTests {
    private static let red = Color(r: 1, g: 0, b: 0, a: 1)
    private static let green = Color(r: 0, g: 1, b: 0, a: 1)
    private static let blue = Color(r: 0, g: 0, b: 1, a: 1)

    private final class Counter: @unchecked Sendable {
        var value = 0
    }

    private final class Flag: @unchecked Sendable {
        var value = false
    }

    private final class HandleSlot: @unchecked Sendable {
        var handle: WindowHandle?
    }

    private func tmpDir(_ tag: String) throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("rune-open-window-\(tag)-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func pixel(_ frame: Frame, _ x: Int, _ y: Int) -> [UInt8] {
        let i = (y * frame.width + x) * 4
        return Array(frame.rgba[i..<(i + 4)])
    }

    private func treeObject(_ url: URL) throws -> [String: Any] {
        try #require(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
    }

    private func elementKeys(_ tree: [String: Any]) -> [String] {
        ((tree["elements"] as? [[String: Any]]) ?? []).compactMap { $0["key"] as? String }
    }

    @Test("script_parser_supports_window_switch_and_per_event_window")
    func scriptParserSupportsWindowSwitchAndPerEventWindow() throws {
        let steps = try HeadlessRunner.parseScript(jsonData: Data("""
        [
            { "t": 0.1, "window": "popout-1" },
            { "t": 0.2, "type": "window", "key": "main" },
            { "t": 0.3, "window": "popout-1", "type": "tap", "key": "btn" }
        ]
        """.utf8))
        #expect(steps[0].action == .selectWindow("popout-1"))
        #expect(HeadlessRunner.headlessEvents(from: [steps[0]]).first?.event == .window("popout-1"))
        #expect(steps[1].action == .selectWindow("main"))
        // A per-event "window" emits a selectWindow immediately before move/down/up.
        #expect(steps[2].action == .selectWindow("popout-1"))
        #expect(abs(steps[2].t - 0.3) < 1e-9)
        #expect(steps[3].action == .move)
        #expect(steps[4].action == .down(.primary, .none))
        if case .up = steps[5].action {} else { Issue.record("expected up, got \(steps[5].action)") }

        #expect(throws: ToolingError.self) {
            _ = try HeadlessRunner.parseScript(jsonData: Data(#"[{"t": 0, "window": ""}]"#.utf8))
        }
        #expect(throws: ToolingError.self) {
            _ = try HeadlessRunner.parseScript(jsonData: Data(#"[{"t": 0, "type": "window"}]"#.utf8))
        }
    }

    private static func popoutSpec() -> AppWindowSpec<Int> {
        AppWindowSpec(key: "popout-1", app: AppSpec(title: "Popout Device", size: Vec2(80, 60), state: 0) { _, _ in
            el().key("device-screen").wFull().hFull().bg(blue)
        })
    }

    private static func sceneMainApp() -> App<Int> {
        var app = App(title: "Main Window", size: Vec2(200, 120), state: 0) { _, _ in
            el().key("main-root").wFull().hFull().bg(red)
        }
        app.scenes["popout"] = { _, _ in
            RuneMultiWindow.openWindow(popoutSpec())
        }
        app.sceneOrder = ["popout"]
        return app
    }

    @Test("scene_open_window_is_hosted_and_captured_by_window_flag")
    func sceneOpenWindowIsHostedAndCapturedByWindowFlag() throws {
        let dir = try tmpDir("scene")
        defer { try? FileManager.default.removeItem(at: dir) }
        let snap = dir.appendingPathComponent("popout.png")
        let tree = dir.appendingPathComponent("popout.json")
        let out = try HeadlessRunner.run(Self.sceneMainApp(), args: ToolingArgs.parse([
            "--force-cpu", "--scene", "popout", "--window", "popout-1", "--scale", "1",
            "--snap", snap.path, "--tree", tree.path,
        ]))
        #expect(FileManager.default.fileExists(atPath: snap.path))
        #expect((out.finalFrame.width, out.finalFrame.height) == (80, 60), "snap uses popout-1's own viewport size")
        let px = pixel(out.finalFrame, 40, 30)
        #expect(px[2] > 245 && px[0] < 10 && px[1] < 10, "snap captured popout-1's blue fill: \(px)")
        let json = try treeObject(tree)
        #expect(json["title"] as? String == "Popout Device")
        let keys = elementKeys(json)
        #expect(keys.contains("device-screen"))
        #expect(!keys.contains("main-root"))
        #expect(out.windowKeys == ["main", "popout-1"])

        // --size overrides popout-1's viewport when --window popout-1 selects it.
        let sized = try HeadlessRunner.run(Self.sceneMainApp(), args: ToolingArgs.parse([
            "--force-cpu", "--scene", "popout", "--window", "popout-1", "--size", "100x50", "--scale", "1",
            "--snap", dir.appendingPathComponent("sized.png").path,
        ]))
        #expect((sized.finalFrame.width, sized.finalFrame.height) == (100, 50))
    }

    private struct MainState {
        var mainClicks: Counter
        var popoutClicks: Counter
        var popoutKeys: Counter
    }

    private struct PopoutState {
        var clicks: Counter
        var keys: Counter
        var activated = false
    }

    @Test("script_opens_window_drives_it_and_switches_windows")
    func scriptOpensWindowDrivesItAndSwitchesWindows() throws {
        let dir = try tmpDir("script")
        defer { try? FileManager.default.removeItem(at: dir) }
        let script = dir.appendingPathComponent("script.json")
        let snap = dir.appendingPathComponent("popout.png")
        let tree = dir.appendingPathComponent("popout.json")
        try Data("""
        [
            { "t": 0.05, "type": "tap", "key": "open-popout" },
            { "t": 0.20, "type": "tap", "key": "popout-inc" },
            { "t": 0.35, "window": "main", "type": "tap", "key": "main-inc" },
            { "t": 0.50, "window": "popout-1", "type": "key", "name": "Enter" }
        ]
        """.utf8).write(to: script)

        let state = MainState(mainClicks: Counter(), popoutClicks: Counter(), popoutKeys: Counter())
        let app = App(title: "Main", size: Vec2(200, 120), state: state) { _, _ in
            col().wFull().hFull().bg(Self.red)
                .child(el().key("open-popout").size(100, 40).onClick { (s: inout MainState) in
                    let popout = PopoutState(clicks: s.popoutClicks, keys: s.popoutKeys)
                    let spec = AppSpec(title: "Popout", size: Vec2(90, 70), state: popout, onKey: { p, ev, _ in
                        guard ev.key == .enter else { return false }
                        p.keys.value += 1
                        return true
                    }) { p, _ in
                        el().key("popout-inc").wFull().hFull().bg(p.activated ? Self.green : Self.blue)
                            .onClick { (p: inout PopoutState) in
                                p.clicks.value += 1
                                p.activated = true
                            }
                    }
                    RuneMultiWindow.openWindow(AppWindowSpec(key: "popout-1", app: spec))
                })
                .child(el().key("main-inc").size(100, 40).onClick { (s: inout MainState) in
                    s.mainClicks.value += 1
                })
        }
        let out = try HeadlessRunner.run(app, args: ToolingArgs.parse([
            "--force-cpu", "--script", script.path, "--window", "popout-1", "--fps", "20", "--scale", "1",
            "--at", "0.65", "--snap", snap.path, "--tree", tree.path,
        ]))
        #expect(state.mainClicks.value == 1, "switched back to main and clicked main-inc")
        #expect(state.popoutClicks.value == 1, "clicked popout-inc in dynamically opened popout-1")
        #expect(state.popoutKeys.value == 1, "Enter routed to popout-1 after the window switch")
        #expect((out.finalFrame.width, out.finalFrame.height) == (90, 70), "snap uses popout-1's size when opened mid-script")
        let px = pixel(out.finalFrame, 45, 35)
        #expect(px[1] > 245 && px[0] < 10 && px[2] < 10, "popout-1 turned green after the click: \(px)")
        #expect(try treeObject(tree)["title"] as? String == "Popout")
    }

    private struct CloseState {
        var slot: HandleSlot
        var v1Closed: Flag
        var dupInitialized: Flag
    }

    @Test("duplicate_key_ignored_until_closed_with_handle_then_reopen_replaces")
    func duplicateKeyIgnoredUntilClosedWithHandleThenReopenReplaces() throws {
        let dir = try tmpDir("close-reopen")
        defer { try? FileManager.default.removeItem(at: dir) }
        let script = dir.appendingPathComponent("script.json")
        let tree = dir.appendingPathComponent("popout.json")
        try Data("""
        [
            { "t": 0.05, "type": "tap", "key": "open-v1-and-dup" },
            { "t": 0.20, "window": "main", "type": "tap", "key": "close-v1" },
            { "t": 0.35, "type": "tap", "key": "open-v3" }
        ]
        """.utf8).write(to: script)

        let state = CloseState(slot: HandleSlot(), v1Closed: Flag(), dupInitialized: Flag())
        let app = App(title: "Main", size: Vec2(120, 100), state: state) { _, _ in
            col().wFull().hFull()
                .child(el().key("open-v1-and-dup").size(100, 30).onClick { (s: inout CloseState) in
                    let closed = s.v1Closed
                    let v1 = App(title: "V1", size: Vec2(60, 40), state: 0) { _, _ in
                        el().key("v1-body").wFull().hFull().bg(Self.red)
                    }.onClose { _, _ in
                        closed.value = true
                        return true
                    }
                    s.slot.handle = RuneMultiWindow.openWindow(AppWindowSpec.fromApp("popout-1", v1))
                    // A duplicate key while v1 is open is ignored (never initialized).
                    let dupFlag = s.dupInitialized
                    let dup = AppSpec(title: "Dup", size: Vec2(60, 40), state: { () -> Int in
                        dupFlag.value = true
                        return 0
                    }()) { _, _ in
                        el().key("dup-body").wFull().hFull().bg(Self.blue)
                    }
                    RuneMultiWindow.openWindow(AppWindowSpec(key: "popout-1", app: dup))
                })
                .child(el().key("close-v1").size(100, 30).onClick { (s: inout CloseState) in
                    s.slot.handle?.close()
                    s.slot.handle = nil
                })
                .child(el().key("open-v3").size(100, 30).onClick { (_: inout CloseState) in
                    let v3 = AppSpec(title: "V3", size: Vec2(70, 50), state: 0) { _, _ in
                        el().key("v3-body").wFull().hFull().bg(Self.green)
                    }
                    RuneMultiWindow.openWindow(AppWindowSpec(key: "popout-1", app: v3))
                })
        }
        let out = try HeadlessRunner.run(app, args: ToolingArgs.parse([
            "--force-cpu", "--script", script.path, "--window", "popout-1", "--fps", "20", "--scale", "1",
            "--at", "0.5", "--snap", dir.appendingPathComponent("popout.png").path, "--tree", tree.path,
        ]))
        #expect(state.v1Closed.value, "WindowHandle.close ran onClose on v1")
        #expect(!state.dupInitialized.value, "a duplicate key while open must not initialize")
        #expect((out.finalFrame.width, out.finalFrame.height) == (70, 50), "reopened v3 replaced the capture target")
        let px = pixel(out.finalFrame, 35, 25)
        #expect(px[1] > 245 && px[0] < 10 && px[2] < 10, "reopened v3 is green: \(px)")
        #expect(try treeObject(tree)["title"] as? String == "V3")
    }

    @Test("on_ready_open_window_under_realtime_is_hosted")
    func onReadyOpenWindowUnderRealtimeIsHosted() throws {
        let dir = try tmpDir("on-ready")
        defer { try? FileManager.default.removeItem(at: dir) }
        let tree = dir.appendingPathComponent("ready-popout.json")
        let app = App(title: "Main", size: Vec2(100, 80), state: 0) { _, _ in
            el().key("main").wFull().hFull()
        }.onReady { _ in
            let pop = AppSpec(title: "From Ready", size: Vec2(64, 48), state: 0) { _, _ in
                el().key("ready-body").wFull().hFull()
            }
            RuneMultiWindow.openWindow(AppWindowSpec(key: "ready-win", app: pop))
        }
        _ = try HeadlessRunner.run(app, args: ToolingArgs.parse([
            "--force-cpu", "--realtime", "--fps", "20", "--at", "0.15", "--window", "ready-win", "--tree", tree.path,
        ]))
        let json = try treeObject(tree)
        #expect(json["title"] as? String == "From Ready")
        #expect(elementKeys(json).contains("ready-body"))
    }

    @Test("missing_window_key_returns_error_for_app_and_run_windows")
    func missingWindowKeyReturnsErrorForAppAndRunWindows() throws {
        let dir = try tmpDir("missing")
        defer { try? FileManager.default.removeItem(at: dir) }
        let tree = dir.appendingPathComponent("missing.json")
        let app = App(title: "Main", size: Vec2(60, 40), state: 0) { _, _ in el() }
        #expect(throws: ToolingError.unknownWindow(name: "nope", available: ["main"])) {
            _ = try HeadlessRunner.run(app, args: ToolingArgs.parse(["--force-cpu", "--window", "nope", "--tree", tree.path]))
        }
        let windows = [AppWindowSpec(key: "main", app: AppSpec(title: "Main", size: Vec2(60, 40), state: 0) { _, _ in el() }).boxed()]
        #expect(throws: MultiWindowError.unknownWindow(key: "nope", available: ["main"])) {
            _ = try HeadlessWindows.routeMultiWindow(windows, args: ToolingArgs.parse(["--force-cpu", "--window", "nope", "--tree", tree.path]))
        }
        #expect(!FileManager.default.fileExists(atPath: tree.path))
    }

    @Test("run_windows_hosts_dynamic_open_window_selected_by_window_flag")
    func runWindowsHostsDynamicOpenWindowSelectedByWindowFlag() throws {
        let dir = try tmpDir("run-windows")
        defer { try? FileManager.default.removeItem(at: dir) }
        let tree = dir.appendingPathComponent("popout.json")
        let main = AppSpec(title: "Main", size: Vec2(160, 100), state: 0, scenes: [
            "popout": { _, _ in
                let pop = AppSpec(title: "Factory Popout", size: Vec2(72, 48), state: 0) { _, _ in
                    el().key("factory-popout").wFull().hFull().bg(Self.green)
                }
                RuneMultiWindow.openWindow(AppWindowSpec(key: "popout-1", app: pop))
            },
        ]) { _, _ in el().wFull().hFull().bg(Self.red) }
        let windows = [AppWindowSpec(key: "main", app: main).boxed()]
        // `RuneMultiWindow.runHeadless` routes here once its hook lands (WindowTypes.swift, S3).
        let out = try #require(try HeadlessWindows.routeMultiWindow(windows, args: ToolingArgs.parse([
            "--force-cpu", "--scene", "popout", "--window", "popout-1", "--scale", "1",
            "--snap", dir.appendingPathComponent("popout.png").path, "--tree", tree.path,
        ])))
        #expect((out.finalFrame.width, out.finalFrame.height) == (72, 48))
        let px = pixel(out.finalFrame, 36, 24)
        #expect(px[1] > 245 && px[0] < 10 && px[2] < 10, "expected green popout: \(px)")
        #expect(try treeObject(tree)["title"] as? String == "Factory Popout")

        // `--list-windows` with `--scene` lists windows the scene opened (`list_windows_with_scene`).
        let listed = try #require(try HeadlessWindows.routeMultiWindow(windows, args: ToolingArgs.parse([
            "--list-windows", "--scene", "popout",
        ])))
        #expect(listed.windowKeys == ["main", "popout-1"])
        // Static targets without window switches keep the single-window runner.
        #expect(try HeadlessWindows.routeMultiWindow(windows, args: ToolingArgs.parse(["--window", "main"])) == nil)
    }

    private struct DesktopState {
        var slot: HandleSlot
    }

    @Test("desktop_hosts_open_window_composites_selects_and_closes_it")
    func desktopHostsOpenWindowCompositesSelectsAndClosesIt() throws {
        let dir = try tmpDir("desktop")
        defer { try? FileManager.default.removeItem(at: dir) }
        let backdrop = dir.appendingPathComponent("backdrop.png")
        var gray = [UInt8](repeating: 128, count: 240 * 160 * 4)
        for i in stride(from: 3, to: gray.count, by: 4) { gray[i] = 255 }
        try Frame(width: 240, height: 160, rgba: gray).writePNG(to: backdrop)
        let script = dir.appendingPathComponent("script.json")
        // 'o' opens popout-1; 'c' (switched back to main) closes it via WindowHandle.close.
        try Data("""
        [
            { "t": 0.1, "type": "key", "name": "o" },
            { "t": 0.3, "window": "main", "type": "key", "name": "c" }
        ]
        """.utf8).write(to: script)

        func runCase(at: String, tag: String) throws -> (HeadlessRunner.Output, [String: Any], HeadlessRun) {
            let tree = dir.appendingPathComponent("\(tag).json")
            let main = App(title: "Main", size: Vec2(50, 30), state: DesktopState(slot: HandleSlot())) { _, _ in
                el().key("desk-main").wFull().hFull().bg(Self.red)
            }.onKey { s, ev, _ in
                switch ev.key {
                case .text("o"):
                    let pop = AppWindowSpec(key: "popout-1", app: AppSpec(title: "Desktop Popout", size: Vec2(30, 30), state: 0) { _, _ in
                        el().key("desk-pop").wFull().hFull().bg(Self.blue)
                    }).options(WindowOptions(position: (160, 40), physicalSize: (60, 60)))
                    s.slot.handle = RuneMultiWindow.openWindow(pop)
                    return true
                case .text("c"):
                    s.slot.handle?.close()
                    s.slot.handle = nil
                    return true
                default:
                    return false
                }
            }
            let windows = [AppWindowSpec.fromApp("main", main)
                .options(WindowOptions(position: (20, 20), physicalSize: (100, 60))).boxed()]
            let out = try RuneMultiWindow.runHeadless(windows, args: ToolingArgs.parse([
                "--force-cpu", "--desktop", backdrop.path, "--script", script.path, "--window", "popout-1",
                "--scale", "2", "--fps", "10", "--at", at,
                "--snap", dir.appendingPathComponent("\(tag).png").path, "--tree", tree.path,
            ]))
            return (out, try treeObject(tree), try #require(HeadlessRun.current))
        }

        let (openOut, openTree, openRun) = try runCase(at: "0.2", tag: "open")
        let pMain = pixel(openOut.finalFrame, 70, 50)
        let pPop = pixel(openOut.finalFrame, 190, 70)
        #expect(pMain[0] > 245 && pMain[2] < 10, "main window is red: \(pMain)")
        #expect(pPop[2] > 245 && pPop[0] < 10, "popout-1 is composited in blue: \(pPop)")
        #expect(openTree["title"] as? String == "Desktop Popout")
        let winKeys = ((openTree["windows"] as? [[String: Any]]) ?? []).compactMap { $0["key"] as? String }
        #expect(winKeys == ["main", "popout-1"])
        let popFrame = try #require(openRun.windowsAt(0.2).first { $0.key == "popout-1" })
        #expect(popFrame.visible && popFrame.focused)

        let (closedOut, _, closedRun) = try runCase(at: "0.4", tag: "closed")
        #expect(pixel(closedOut.finalFrame, 190, 70) == [128, 128, 128, 255], "popout-1 is gone after WindowHandle.close")
        let frames = closedRun.windowsAt(0.4)
        let mainF = try #require(frames.first { $0.key == "main" })
        let popF = try #require(frames.first { $0.key == "popout-1" })
        #expect(mainF.visible && mainF.focused)
        #expect(!popF.visible && !popF.focused)
    }

    @Test("args_help_mentions_open_window")
    func argsHelpMentionsOpenWindow() {
        let args = ToolingArgs.parse(["--window", "popout-1", "--snap", "a.png"])
        #expect(args.windowName == "popout-1")
        #expect(args.isHeadlessRequested)
    }

    @Test("OpenedGuard drains stale openWindow specs on entry and exit")
    func openedGuardDrainsStaleSpecs() {
        RuneMultiWindow.openWindow(Self.popoutSpec())
        do {
            let opened = HeadlessOpenedGuard()
            RuneMultiWindow.openWindow(Self.popoutSpec())
            withExtendedLifetime(opened) {}
        }
        #expect(RuneMultiWindow.takeOpened().isEmpty)
    }

    @Test("the single-window runner rejects a switch to a window it does not host")
    func singleWindowRunnerRejectsUnknownWindowSwitch() throws {
        let spec = AppSpec(title: "Solo", size: Vec2(40, 30), state: 0) { _, _ in el().key("solo") }
        let windows = [AppWindowSpec(key: "main", app: spec).boxed()]
        let args = ToolingArgs.parse(["--force-cpu", "--script", #"[{"t": 0.0, "window": "ghost"}]"#])
        #expect(throws: (any Error).self) {
            _ = try HeadlessWindows.routeMultiWindow(windows, args: args)
        }
        // A switch to the hosted window's own key is a no-op in the static runner.
        _ = try HeadlessRunner.run(spec, args: ToolingArgs.parse(["--force-cpu", "--script", #"[{"t": 0.0, "window": "main"}]"#]))
    }
}
