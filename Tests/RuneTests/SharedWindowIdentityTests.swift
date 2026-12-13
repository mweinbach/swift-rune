// crates/rune/src/tooling/headless/shared_window_tests.rs
import Foundation
import Testing
@testable import Rune

@Suite("Window identity across shared hosts", .serialized)
struct SharedWindowIdentityTests {
    private final class Log {
        var hits: [String: [String]] = [:]
        var builds = 0
        var clearedKeys: [String?] = []
        var handles: [WindowHandle] = []

        func record(_ event: String, _ tx: Tx) {
            hits[event, default: []].append(tx.windowKey ?? "missing")
        }
    }

    private static func sharedView(_ state: Log, _ cx: inout Cx<Log>) -> El<Log> {
        let key = cx.windowKey ?? "missing"
        return el().key("btn-\(key)").size(100, 40).onPress { state, tx in state.record("press", tx) }
    }

    private static func poll(_ state: inout Log, _ time: Double, _ tx: inout Tx) -> Bool {
        state.record("poll", tx)
        return false
    }

    private func peer(_ key: String) -> SharedWindowSpec<Log> {
        SharedWindowSpec(key, title: key, size: Vec2(200, 120), view: Self.sharedView)
            .poll(Self.poll)
            .onKeyCapture { state, _, tx in state.record("capture", tx); return false }
            .onKey { state, _, tx in state.record("key", tx); return true }
            .onFocus { state, active, tx in state.record("focus-\(active)", tx) }
            .onMods { state, _, tx in state.record("mods", tx) }
            .onVisibility { state, visible, tx in state.record("visible-\(visible)", tx) }
            .onIme { state, _, tx in state.record("ime", tx); return true }
    }

    private func press(_ key: String, in rt: Runtime<Log>) throws {
        #expect(rt.windowKey == key)
        _ = rt.frame(at: 0)
        let point = try #require(rt.find("btn-\(key)"))
        let other = key == "panel-1" ? "panel-2" : "panel-1"
        #expect(rt.find("btn-\(other)") == nil)
        rt.pointerDown(at: point, at: 0.01)
        rt.pointerUp(at: point, at: 0.02)
        _ = rt.frame(at: 0.03)
    }

    @Test func allHooksAndViewsReadTheirOwnKey() throws {
        let log = Log()
        var app = App(title: "Window", size: Vec2(200, 120), state: log, view: Self.sharedView)
            .poll(Self.poll)
        let keys = ["panel-1", "panel-2"]
        for key in keys { app.sharedWindow(peer(key)) }
        let primary = app.headlessRuntime(env: Env(scale: 1))
        try press("main", in: primary)
        for key in keys {
            let seen = try primary.withWindow(key) { rt in
                try press(key, in: rt)
                rt.update { state, tx in
                    state.record("update", tx)
                    tx.requestPoll()
                }
                _ = rt.frame(at: 0.04)
                _ = rt.keyDown(KeyEvent(key: .enter), at: 0.05)
                _ = rt.frame(at: 0.06)
                rt.dispatchFocus(true, at: 0.07)
                rt.dispatchModifiers(Mods(shift: true), at: 0.08)
                _ = rt.frame(at: 0.09)
                _ = rt.dispatchIme(.commit("x"), at: 0.1)
                _ = rt.frame(at: 0.11)
                rt.setLiveVisible(false, at: 0.12)
                return true
            }
            try #require(seen == true)
        }
        #expect(log.hits["press"] == ["main"] + keys)
        #expect(Set(log.hits["poll"] ?? []) == Set(["main"] + keys))
        for name in ["update", "capture", "key", "focus-true", "mods", "ime", "visible-false"] {
            #expect(log.hits[name] == keys, "hook \(name)")
        }
    }

    @Test func rebindingRuntimeInvalidatesMemoAndStagedViewsClearWindowFacts() {
        let log = Log()
        let runtime = Runtime(state: log, viewport: Vec2(120, 60), pixelScale: 1) { log, cx in
            var nested: Cx<Void> = cx.retype()
            nested.envState.isMaximized = true
            nested.envState.isFullScreen = true
            nested.envState.windowBackdrop = .mica
            nested.envState.supportedBackdrops = [.mica]
            nested.clearChrome()
            log.clearedKeys.append(nested.windowKey)
            #expect(!nested.envState.isMaximized && !nested.envState.isFullScreen)
            #expect(nested.envState.windowBackdrop == .none && nested.envState.supportedBackdrops.isEmpty)
            let key = cx.windowKey ?? "unbound"
            let section: El<Log> = memo("memo-owner", 0) {
                log.builds += 1
                return el().child(el().key("memo-\(key)").size(40, 20))
            }
            return col().size(120, 60).children([el().key("root-\(key)").size(40, 20), section])
        }
        #expect(Tx().windowKey == nil && runtime.windowKey == nil)
        _ = runtime.frame(at: 0)
        #expect(runtime.find("root-unbound") != nil && runtime.find("memo-unbound") != nil)
        #expect(log.builds == 1)
        runtime.update { state, tx in state.record("update", tx) }
        runtime.setWindowKey("panel-9")
        _ = runtime.frame(at: 0.1)
        #expect(runtime.find("root-panel-9") != nil && runtime.find("memo-panel-9") != nil)
        #expect(log.builds == 2)
        runtime.updateIf { state, tx in state.record("update", tx); return false }
        #expect(log.hits["update"] == ["missing", "panel-9"])
        let commits = runtime.viewCommitCount
        runtime.setWindowKey("panel-9")
        _ = runtime.frame(at: 0.2)
        #expect(runtime.viewCommitCount == commits && log.builds == 2)
        runtime.setWindowKey(nil)
        _ = runtime.frame(at: 0.3)
        #expect(runtime.windowKey == nil)
        #expect(runtime.find("root-unbound") != nil && runtime.find("memo-unbound") != nil)
        #expect(log.builds == 3)
        #expect(log.clearedKeys.allSatisfy { $0 == nil })
    }

    @Test func standaloneHeadlessDefaultsToMainAndHonorsAnExplicitKey() throws {
        let spec = App(title: "Window", size: Vec2(200, 120), state: Log(), view: Self.sharedView).intoSpec()
        let args = ToolingArgs.parse(["--scale", "1", "--at", "0"])
        for key in ["main", "named"] {
            let output = try HeadlessRunner.run(spec, args: args, windowKey: key, availableWindows: [key])
            let tree = try JSONSerialization.jsonObject(with: output.treeJSON) as? [String: Any]
            let elements = try #require(tree?["elements"] as? [[String: Any]])
            #expect(elements.contains { ($0["key"] as? String) == "btn-\(key)" })
        }
    }

    private static func panel(_ key: String) -> SharedWindowSpec<Log> {
        SharedWindowSpec<Log>(key, title: key, size: Vec2(140, 90)) { _, cx in
            let name = cx.windowKey ?? "missing"
            return col().wFull().hFull().children([
                el().key("act-\(name)").size(100, 40).onPress { state, tx in state.record("press", tx) },
                el().key("layout-\(name)").size(40, 20)
            ])
        }.onCloseRequest { state, tx in state.record("request", tx); return .close }
            .onClose { state, tx in state.record("close", tx) }
    }

    @Test func runtimeOpenedSharedPanelsUseTheirOwnKeysWhenPressedAndClosed() throws {
        let log = Log()
        let app = App(title: "Window", size: Vec2(160, 120), state: log) { _, cx in
            col().wFull().hFull().children([
                el().key("primary-\(cx.windowKey ?? "missing")").size(40, 20),
                el().key("open-panels").size(100, 40).onPress { state, tx in
                    state.record("press", tx)
                    for name in ["panel-a", "panel-b"] {
                        state.handles.append(tx.openSharedWindow(Self.panel(name)))
                    }
                }
            ])
        }
        let script = """
        [
          {"t":0.05,"hold":0.02,"window":"main","type":"tap","key":"open-panels"},
          {"t":0.15,"hold":0.02,"window":"panel-a","type":"tap","key":"act-panel-a"},
          {"t":0.25,"hold":0.02,"window":"panel-b","type":"tap","key":"act-panel-b"},
          {"t":0.35,"window":"panel-a","close_request":true}
        ]
        """
        let output = try HeadlessRunner.run(app, args: .parse([
            "--window", "panel-b", "--script", script, "--at", "0.45", "--scale", "1"
        ]))
        #expect(log.hits["press"] == ["main", "panel-a", "panel-b"])
        #expect(log.hits["request"] == ["panel-a"])
        #expect(log.hits["close"] == ["panel-a"])
        let tree = try JSONSerialization.jsonObject(with: output.treeJSON) as? [String: Any]
        let elements = try #require(tree?["elements"] as? [[String: Any]])
        #expect(elements.contains { ($0["key"] as? String) == "layout-panel-b" })
    }
}
